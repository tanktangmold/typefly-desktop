#if BUBBLE_TEST
// 12-15 查「Windows 自带识别」为什么错得多：0.9.8 的 SysAsr.cs 原样搬来，只在测试版里（正式版 0.9.9 已经删掉）
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Typefly;

/// 语音输入的第二种识别方式「Windows 自带识别」（用户 12-15：不想下载模型、在中国大陆下不了模型的用这个，提醒「可能没那么准」）。
/// 0.9.7 换成 Windows 本机的离线识别引擎（SAPI 桌面引擎「Microsoft Speech Recognizer 8.0」，装了语音包就有）：
/// 0.9.5/0.9.6 用的 Windows.Media.SpeechRecognition 听写要联网发给微软，在关了 UAC 的电脑上（用户的 PC）一直等、麦克风都没打开，
/// 在中国大陆也常连不上。现在和本机模型一样：按住时我们自己录音（只在内存里），松开后把这段声音交给 Windows 的引擎认，不联网。
/// 直接按 COM 接口表调用（接口顺序照 sapi.h），不下载 SDK、不加第三方。日志只写时长、字数、错误码，不写认出的字
internal static unsafe partial class SysAsrProbe
{
    private static readonly Guid CLSID_SpInprocRecognizer = new("41b89b6b-9399-11d2-9623-00c04f8ee628");
    private static readonly Guid IID_ISpRecognizer = new("c2b5f241-daa0-4507-9e16-5a1eaa2b7a5c");
    private static readonly Guid CLSID_SpObjectToken = new("ef411752-3736-4cb4-9c8c-8ef4ccb58efe");
    private static readonly Guid IID_ISpObjectToken = new("14056589-e16c-11d2-bb90-00c04f8ee6c0");
    private static readonly Guid CLSID_SpStream = new("715d9c59-4442-11d2-9605-00c04f8ee628");
    private static readonly Guid IID_ISpStream = new("12e3cca9-7518-44c5-a5e7-ba5a79cb929e");
    private static readonly Guid SPDFID_WaveFormatEx = new("c31adbae-527f-4ff5-a230-f62bb61ff70c");

    private const string TokensKey = @"SOFTWARE\Microsoft\Speech\Recognizers\Tokens";
    private const int SPEI_END_SR_STREAM = 34, SPEI_RECOGNITION = 38, SPEI_FALSE_RECOGNITION = 43;

    [DllImport("ole32.dll")] private static extern int CoInitializeEx(IntPtr reserved, int coinit);
    [DllImport("ole32.dll")] private static extern int CoCreateInstance(ref Guid clsid, IntPtr outer, int ctx, ref Guid iid, out IntPtr obj);
    [DllImport("ole32.dll")] private static extern void CoTaskMemFree(IntPtr p);
    [DllImport("shlwapi.dll")] private static extern IntPtr SHCreateMemStream(byte* data, uint size);

    private static void** V(IntPtr p) => *(void***)p;
    private static void Release(IntPtr p) { if (p != IntPtr.Zero) Marshal.Release(p); }

    internal sealed class SpeechException(string message, int hr = 0) : Exception(message) { public int Code = hr; }

    private static void Check(int hr, string what) { if (hr < 0) throw new SpeechException(string.Format("Windows 自带识别出错（{0}）：可以改用本机语音模型", $"{what} 0x{(uint)hr:X8}"), hr); }

    [StructLayout(LayoutKind.Sequential)]
    private struct SPEVENT { public ushort eEventId, elParamType; public uint ulStreamNum; public ulong ullAudioStreamOffset; public IntPtr wParam, lParam; }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }

    private static ulong Interest(params int[] ids) { ulong m = (1UL << 30) | (1UL << 33); foreach (var i in ids) m |= 1UL << i; return m; }

    // MARK: 语言（装了哪种语言的识别引擎）

    private static string[] Lcids(string mode) => mode switch
    {
        "hans" => new[] { "804" },
        "hant" => new[] { "404", "c04", "1404" },
        "ja" => new[] { "411" },
        "en" => new[] { "409", "809", "c09", "1009" },
        "ko" => new[] { "412" },
        "fr" => new[] { "40c" },
        "de" => new[] { "407" },
        "es" => new[] { "c0a", "40a", "80a" },
        _ => Array.Empty<string>(),
    };

    /// 这台电脑上能听写的引擎：键名 → 语言号（十六进制，比如 804）
    public static Dictionary<string, string> Engines()
    {
        var list = new Dictionary<string, string>();
        try
        {
            using var tokens = Registry.LocalMachine.OpenSubKey(TokensKey);
            if (tokens == null) return list;
            foreach (var name in tokens.GetSubKeyNames())
            {
                using var attrs = tokens.OpenSubKey(name + @"\Attributes");
                if (attrs?.GetValue("Dictation") == null || attrs.GetValue("Language") is not string lang) continue;
                list[name] = lang.Split(';')[0].Trim().ToLowerInvariant();
            }
        }
        catch { }
        return list;
    }

    /// 输入语言 → 用哪个引擎（没装就 null）
    public static string? EngineFor(string mode)
    {
        var all = Engines();
        foreach (var want in Lcids(mode))
            foreach (var (name, lang) in all)
                if (lang == want) return name;
        return null;
    }

    private static string NoEngine => ("Windows 自带识别没有这种语言：在 Windows 设置 › 时间和语言 › 语言和区域 里给这种语言装「语音识别」，或改用本机语音模型");

    // MARK: 识别器（每种语言建一次，留着用）

    private sealed class Engine { public IntPtr Recognizer, Context, Grammar; public bool Spaced; }
    private static readonly Dictionary<string, Engine> engines = new();
    private static readonly object gate = new();

    private static Engine Open(string mode)
    {
        if (engines.TryGetValue(mode, out var e)) return e;
        var name = EngineFor(mode) ?? throw new SpeechException(NoEngine);
        CoInitializeEx(IntPtr.Zero, 0);   // 多线程
        IntPtr rec = IntPtr.Zero, token = IntPtr.Zero, ctx = IntPtr.Zero, grammar = IntPtr.Zero;
        try
        {
            var clsid = CLSID_SpInprocRecognizer; var iid = IID_ISpRecognizer;
            Check(CoCreateInstance(ref clsid, IntPtr.Zero, 1, ref iid, out rec), "SpInprocRecognizer");
            clsid = CLSID_SpObjectToken; iid = IID_ISpObjectToken;
            Check(CoCreateInstance(ref clsid, IntPtr.Zero, 1, ref iid, out token), "SpObjectToken");
            var id = Marshal.StringToCoTaskMemUni(@"HKEY_LOCAL_MACHINE\" + TokensKey + @"\" + name);
            try { Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr, int, int>)V(token)[15])(token, IntPtr.Zero, id, 0), "SetId"); }
            finally { Marshal.FreeCoTaskMem(id); }
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, int>)V(rec)[7])(rec, token), "SetRecognizer");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(rec)[12])(rec, &ctx), "CreateRecoContext");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, int>)V(ctx)[7])(ctx, IntPtr.Zero), "SetNotifyWin32Event");
            ulong want = Interest(SPEI_RECOGNITION, SPEI_FALSE_RECOGNITION, SPEI_END_SR_STREAM);
            Check(((delegate* unmanaged[Stdcall]<IntPtr, ulong, ulong, int>)V(ctx)[10])(ctx, want, want), "SetInterest");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, ulong, IntPtr*, int>)V(ctx)[14])(ctx, 0, &grammar), "CreateGrammar");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, int, int>)V(grammar)[20])(grammar, IntPtr.Zero, 0), "LoadDictation");
            e = new Engine { Recognizer = rec, Context = ctx, Grammar = grammar, Spaced = mode is not ("hans" or "hant" or "ja") };
            engines[mode] = e;
            rec = ctx = grammar = IntPtr.Zero;
            return e;
        }
        finally { Release(grammar); Release(ctx); Release(token); Release(rec); }
    }

    /// 设置里选「Windows 自带识别」时查一下能不能用（建一次引擎，不开麦克风）。能用 = null，不能用 = 原因
    public static string? Check(string mode)
    {
        try { lock (gate) Open(mode); return null; }
        catch (SpeechException e) { Log.Write($"Windows 自带识别：查不过（0x{e.Code:X8}）"); return e.Message; }
        catch (Exception e) { Log.Write($"Windows 自带识别：查不过（{e.GetType().Name}）"); return string.Format("Windows 自带识别出错（{0}）：可以改用本机语音模型", e.GetType().Name); }
    }

    /// 提前建好引擎（按住说话时不用等）
    public static void Preload(string mode) => ThreadPool.QueueUserWorkItem(_ => { try { Check(mode); } catch { } });

    // MARK: 认一段录音（16 kHz 单声道，只在内存里）

    public static string Recognize(float[] pcm, string mode, CancellationToken cancel = default)
    {
        lock (gate)
        {
            cancel.ThrowIfCancellationRequested();
            var e = Open(mode);
            var bytes = new byte[pcm.Length * 2 + 16000];   // 后面补半秒静音，最后一句好收尾
            for (int i = 0; i < pcm.Length; i++)
            {
                var s = (short)Math.Clamp((int)(pcm[i] * 32767f), short.MinValue, short.MaxValue);
                bytes[i * 2] = (byte)s; bytes[i * 2 + 1] = (byte)(s >> 8);
            }
            IntPtr mem = IntPtr.Zero, stream = IntPtr.Zero;
            var text = new System.Text.StringBuilder();
            try
            {
                fixed (byte* b = bytes) mem = SHCreateMemStream(b, (uint)bytes.Length);
                if (mem == IntPtr.Zero) throw new SpeechException(string.Format("Windows 自带识别出错（{0}）：可以改用本机语音模型", "memstream"));
                var clsid = CLSID_SpStream; var iid = IID_ISpStream;
                Check(CoCreateInstance(ref clsid, IntPtr.Zero, 1, ref iid, out stream), "SpStream");
                var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = 16000, nAvgBytesPerSec = 32000, nBlockAlign = 2, wBitsPerSample = 16 };
                var g = SPDFID_WaveFormatEx;
                Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, Guid*, WAVEFORMATEX*, int>)V(stream)[15])(stream, mem, &g, &fmt), "SetBaseStream");
                Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, int, int>)V(e.Recognizer)[9])(e.Recognizer, stream, 1), "SetInput");
                Check(((delegate* unmanaged[Stdcall]<IntPtr, int, int>)V(e.Recognizer)[17])(e.Recognizer, 1), "SetRecoState");
                Check(((delegate* unmanaged[Stdcall]<IntPtr, int, int>)V(e.Grammar)[22])(e.Grammar, 1), "SetDictationState");
                var until = Environment.TickCount64 + Math.Max(15000, pcm.Length / 16 * 3);   // 最多等录音长度的 3 倍
                bool ended = false;
                while (!ended)
                {
                    cancel.ThrowIfCancellationRequested();
                    if (Environment.TickCount64 > until) throw new SpeechException(("Windows 自带识别太久没认完：再说一次，或改用本机语音模型"));
                    ((delegate* unmanaged[Stdcall]<IntPtr, uint, int>)V(e.Context)[8])(e.Context, 200);
                    while (true)
                    {
                        SPEVENT ev; uint got = 0;
                        if (((delegate* unmanaged[Stdcall]<IntPtr, uint, SPEVENT*, uint*, int>)V(e.Context)[11])(e.Context, 1, &ev, &got) < 0 || got == 0) break;
                        try
                        {
                            if (ev.eEventId == SPEI_END_SR_STREAM) ended = true;
                            else if (ev.eEventId == SPEI_RECOGNITION && ev.lParam != IntPtr.Zero)
                            {
                                IntPtr t = IntPtr.Zero;
                                // GetText(整句, 整句, 不做数字替换（「三点」不变成 3:00PM）, out 文字, null)
                                if (((delegate* unmanaged[Stdcall]<IntPtr, uint, uint, int, IntPtr*, IntPtr, int>)V(ev.lParam)[5])(ev.lParam, 0xFFFFFFFF, 0xFFFFFFFF, 0, &t, IntPtr.Zero) >= 0 && t != IntPtr.Zero)
                                {
                                    var piece = Tidy(Marshal.PtrToStringUni(t) ?? "", e.Spaced);
                                    CoTaskMemFree(t);
                                    if (piece.Length > 0) { if (text.Length > 0 && e.Spaced) text.Append(' '); text.Append(piece); }
                                }
                            }
                        }
                        finally { Clear(ev); }
                    }
                }
            }
            finally
            {
                try { ((delegate* unmanaged[Stdcall]<IntPtr, int, int>)V(e.Grammar)[22])(e.Grammar, 0); } catch { }
                try { ((delegate* unmanaged[Stdcall]<IntPtr, int, int>)V(e.Recognizer)[17])(e.Recognizer, 0); } catch { }
                Release(stream);
                Release(mem);
                Array.Clear(bytes);
            }
            return text.ToString().Trim();
        }
    }

    /// 事件带的对象/内存要放掉（SpClearEvent）
    private static void Clear(SPEVENT ev)
    {
        if (ev.lParam == IntPtr.Zero) return;
        if (ev.elParamType is 1 or 2) Release(ev.lParam);             // token / object
        else if (ev.elParamType is 3 or 4) CoTaskMemFree(ev.lParam);  // pointer / string
    }

    /// 中文、日文：引擎按词隔开的空格去掉；英文等留着
    internal static string Tidy(string s, bool spaced)
    {
        s = s.Trim();
        if (spaced) return System.Text.RegularExpressions.Regex.Replace(s.Replace("┼", ""), @"\s+", " ");
        var sb = new System.Text.StringBuilder();
        for (int i = 0; i < s.Length; i++)
        {
            if (s[i] is >= '\u2500' and <= '\u25FF') continue;   // 引擎偶尔吐出的制表符号（「┼十五」）
            if (char.IsWhiteSpace(s[i]))
            {
                // 两边都是英文字母/数字才留一个空格（比如「iPhone 15」）
                char a = sb.Length > 0 ? sb[^1] : ' ', b = i + 1 < s.Length ? s[i + 1] : ' ';
                if (a < 0x2E80 && b < 0x2E80 && char.IsLetterOrDigit(a) && char.IsLetterOrDigit(b)) sb.Append(' ');
                continue;
            }
            sb.Append(s[i]);
        }
        return sb.ToString();
    }

#if BUBBLE_TEST
    /// --sysasr-test <wav 文件夹> <结果文件>：后台把几段录好的话（16 kHz 单声道 wav，同名 .txt 是原话）交给 Windows 自带识别，
    /// 再按 0.9.2 的「同音换回常用词」改一遍，写原话 / 认出 / 改后。测试用的是 TTS 合成的话，不是用户的声音
    public static void SelfTest(string dir, string outFile)
    {
        var log = new System.Text.StringBuilder();
        int pass = 0, fail = 0;
        void Ok(string what, bool ok, string detail = "") { if (ok) pass++; else fail++; log.AppendLine($"{(ok ? "PASS" : "FAIL")} {what}{(detail.Length > 0 ? "  · " + detail : "")}"); }
        log.AppendLine("engines: " + string.Join(", ", Engines().Select(x => $"{x.Key}={x.Value}")));
        var wordsFile = Path.Combine(dir, "words.txt");   // 0.9.2 那套测试用的常用词（不读用户的 learned.tsv）
        VoiceWords.TestWords = File.Exists(wordsFile) ? File.ReadAllText(wordsFile).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Where(w => !w.StartsWith("ja:")).ToArray() : Array.Empty<string>();
        int before = 0, after = 0;
        Ok("dictionary found (installed layout)", File.Exists(VoiceWords.DictPath), VoiceWords.DictPath);
        Ok("zh engine found", EngineFor("hans") != null, EngineFor("hans") ?? "none");
        Ok("unknown language → readable reason", EngineFor("th") == null && Check("th") is { Length: > 0 });
        var sw = System.Diagnostics.Stopwatch.StartNew();
        Ok("check hans = usable", Check("hans") == null, $"{sw.ElapsedMilliseconds} ms");
        Ok("tidy zh", Tidy("今天 下午 三 点 iPhone 15", false) == "今天下午三点iPhone 15", Tidy("今天 下午 三 点 iPhone 15", false));
        foreach (var wav in Directory.GetFiles(dir, "*.wav").OrderBy(x => x))
        {
            var name = Path.GetFileNameWithoutExtension(wav);
            var mode = name.StartsWith('j') ? "ja" : name.StartsWith('e') ? "en" : "hans";
            var txt = Path.ChangeExtension(wav, ".txt");
            var said = File.Exists(txt) ? File.ReadAllText(txt).Trim() : "";
            var pcm = ReadWav(wav);
            sw.Restart();
            string got;
            try { got = Recognize(pcm, mode); }
            catch (Exception e) { got = "ERR " + e.Message; }
            long ms = sw.ElapsedMilliseconds;
            var (fixedText, fixes) = VoiceWords.Fix(got, mode);
            int e0 = VoiceWords.Errors(said, got), e1 = VoiceWords.Errors(said, fixedText);
            if (mode == "hans") { before += e0; after += e1; }
            log.AppendLine($"  {name} [{mode}] {pcm.Length / 16000.0:0.0}s {ms} ms 错字 {e0}->{e1}\n    原话 {said}\n    认出 {got}\n    改后 {fixedText}（{fixes} 处）");
            Ok($"{name}: got text", got.Length > 0 && !got.StartsWith("ERR"), $"{ms} ms");
            Ok($"{name}: within 2x audio", ms < Math.Max(3000, pcm.Length / 16 * 2), $"{ms} ms");
        }
        log.AppendLine($"中文错字合计：认出 {before} → 按常用词改后 {after}");
        Ok("homophone fix never makes it worse", after <= before, $"{before}->{after}");
        sw.Restart();
        var silent = Recognize(new float[16000], "hans");
        Ok("silence → empty, no hang", silent.Length == 0, $"{sw.ElapsedMilliseconds} ms '{silent}'");
        using (var cts = new CancellationTokenSource())
        {
            cts.Cancel();
            bool threw = false;
            try { Recognize(new float[16000 * 3], "hans", cts.Token); } catch (OperationCanceledException) { threw = true; }
            Ok("cancel stops", threw);
        }
        log.AppendLine(fail == 0 ? "ALL PASS" : $"{fail} FAIL");
        File.WriteAllText(outFile, log.ToString());
    }

    /// --mic-test <原话> <结果文件>：用户点了「接受」后在用户自己的会话里跑：开真的麦克风录 8 秒（旁边的脚本这时用 TTS 念原话），
    /// 交给 Windows 自带识别。只写录到多长、多响、认出几个字、错几个字，不写认出的字（屋里有人说话也不留）
    public static void MicTest(string said, string outFile)
    {
        var log = new System.Text.StringBuilder();
        try
        {
            var sw = System.Diagnostics.Stopwatch.StartNew();
            using var mic = Mic.Open();
            log.AppendLine($"mic open {sw.ElapsedMilliseconds} ms");
            float top = 0;
            while (sw.ElapsedMilliseconds < 8000) { Thread.Sleep(50); top = Math.Max(top, mic.Level); }
            var pcm = mic.Stop();
            double peak = pcm.Length == 0 ? 0 : pcm.Max(x => Math.Abs(x));
            log.AppendLine($"recorded {pcm.Length / 16000.0:0.0} s, peak {peak:0.000}, level max {top:0.00}");
            sw.Restart();
            var got = Recognize(pcm, "hans");
            log.AppendLine($"recognized {sw.ElapsedMilliseconds} ms, {got.Length} chars, errors vs script {VoiceWords.Errors(said, got)} / {said.Length}");
            log.AppendLine(got.Length > 0 ? "PASS mic → text" : "FAIL no text");
        }
        catch (Exception e) { log.AppendLine($"FAIL {e.GetType().Name}: {e.Message}"); }
        File.WriteAllText(outFile, log.ToString());
    }

    internal static float[] ReadWav(string path)
    {
        var b = File.ReadAllBytes(path);
        int i = 12;
        while (i + 8 <= b.Length)
        {
            var id = System.Text.Encoding.ASCII.GetString(b, i, 4);
            int size = BitConverter.ToInt32(b, i + 4);
            if (id == "data")
            {
                int n = Math.Min(size, b.Length - i - 8) / 2;
                var pcm = new float[n];
                for (int k = 0; k < n; k++) pcm[k] = BitConverter.ToInt16(b, i + 8 + k * 2) / 32768f;
                return pcm;
            }
            i += 8 + size;
        }
        return Array.Empty<float>();
    }
#endif
}

#endif
