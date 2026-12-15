#if BUBBLE_TEST
using Microsoft.Win32;

namespace Typefly;

/// 12-15 对照实验：同一段合成语音，换着条件交给 Windows 桌面识别引擎和本机模型，看错字出在声音还是引擎
internal static partial class SysAsrProbe
{
    static int Err(string said, string got) => VoiceWords.Errors(said, got);
    static int Chars(string s) => s.Count(c => !char.IsPunctuation(c) && !char.IsWhiteSpace(c));

    /// --sapi-probe <wav 文件夹> <ggml-small.bin> <结果文件>：z*.wav = 别处合成的 12 句，hh*.wav = 这台电脑上微软自己的 Huihui 念的同 12 句
    public static void Probe(string dir, string model, string outFile)
    {
        var log = new System.Text.StringBuilder();
        void W(string s) { log.AppendLine(s); File.WriteAllText(outFile, log.ToString()); }
        // 引擎和用户档案
        using (var toks = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Speech\Recognizers\Tokens"))
            foreach (var n in toks?.GetSubKeyNames() ?? Array.Empty<string>())
            {
                using var k = toks!.OpenSubKey(n); using var a = k?.OpenSubKey("Attributes");
                W($"engine {n}: {k?.GetValue("")} | vendor={a?.GetValue("Vendor")} version={a?.GetValue("Version")} lang={a?.GetValue("Language")} dictation={(a?.GetValue("Dictation") != null)}");
            }
        using (var prof = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Speech\RecoProfiles\Tokens"))
        {
            var names = prof?.GetSubKeyNames() ?? Array.Empty<string>();
            W($"reco profiles (HKCU): {names.Length}");
            foreach (var n in names)
            {
                using var k = prof!.OpenSubKey(n);
                W($"  profile {n}: {k?.GetValue("")} subkeys={string.Join(",", k?.GetSubKeyNames() ?? Array.Empty<string>())}");
                foreach (var sk in k?.GetSubKeyNames() ?? Array.Empty<string>())
                {
                    using var e = k!.OpenSubKey(sk);
                    W($"    {sk}: values={string.Join(",", e?.GetValueNames() ?? Array.Empty<string>())}");
                }
            }
        }
        using (var d = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Speech\RecoProfiles"))
            W($"default profile: {d?.GetValue("DefaultTokenId")}");
        W($"engine used for hans: {EngineFor("hans")}");
        Asr.UseModelForTest(model);
        var (lang, prompt) = Asr.LanguageFor("hans");
        float[] Head(float[] p, double sec) => p.Skip((int)(sec * 16000)).ToArray();
        float[] Gain(float[] p, float g) => p.Select(x => Math.Clamp(x * g, -1f, 1f)).ToArray();
        float[] Norm(float[] p) { var m = p.Max(x => Math.Abs(x)); return m <= 0 ? p : Gain(p, 0.95f / m); }
        var variants = new (string Name, Func<float[], float[]> F, bool Sapi, bool Whisper)[]
        {
            ("原样", p => p, true, true),
            ("开头少 0.48 秒（按键后 250 ms + 开麦 ~230 ms 才开始录）", p => Head(p, 0.48), true, true),
            ("开头少 0.23 秒（0.9.10：一按下就开麦，只差开麦的 ~230 ms）", p => Head(p, 0.23), false, true),
            ("音量 ×0.25", p => Gain(p, 0.25f), true, false),
            ("音量拉满（峰值 0.95）", Norm, true, false),
        };
        foreach (var set in (Environment.GetEnvironmentVariable("PROBE_SETS") ?? "z,hh").Split(','))
        {
            var wavs = Directory.GetFiles(dir, set + "*.wav").Where(f => char.IsDigit(Path.GetFileName(f)[set.Length])).OrderBy(x => x).ToArray();
            if (wavs.Length == 0) continue;
            W($"\n== {set}: {wavs.Length} 句");
            var totals = new Dictionary<string, int>(); int chars = 0;
            foreach (var wav in wavs)
            {
                var said = File.ReadAllText(Path.ChangeExtension(wav, ".txt")).Trim();
                chars += Chars(said);
                var pcm = ReadWav(wav);
                double peak = pcm.Max(x => Math.Abs(x)); double rms = Math.Sqrt(pcm.Average(x => (double)x * x));
                W($"{Path.GetFileName(wav)} {pcm.Length / 16000.0:0.0}s peak={peak:0.00} rms={rms:0.000} 原话 {said}");
                foreach (var v in variants)
                {
                    var p = v.F(pcm);
                    if (v.Sapi && Environment.GetEnvironmentVariable("PROBE_NO_SAPI") != "1")
                    {
                        var sw = System.Diagnostics.Stopwatch.StartNew();
                        string got; try { got = Recognize(p, "hans"); } catch (Exception e) { got = "(" + e.Message + ")"; }
                        int e1 = Err(said, got); totals["桌面引擎 · " + v.Name] = totals.GetValueOrDefault("桌面引擎 · " + v.Name) + e1;
                        W($"   桌面引擎 · {v.Name}: 错 {e1} · {sw.ElapsedMilliseconds} ms · {got}");
                    }
                    if (v.Whisper)
                    {
                        var sw = System.Diagnostics.Stopwatch.StartNew();
                        string got; try { got = Asr.Transcribe(p, lang, prompt); } catch (Exception e) { got = "(" + e.Message + ")"; }
                        int e1 = Err(said, got); totals["本机模型 · " + v.Name] = totals.GetValueOrDefault("本机模型 · " + v.Name) + e1;
                        W($"   本机模型 · {v.Name}: 错 {e1} · {sw.ElapsedMilliseconds} ms · {got}");
                    }
                }
            }
            W($"-- {set} 合计（共 {chars} 字）");
            foreach (var kv in totals) W($"   {kv.Key}: 错 {kv.Value}（{kv.Value * 100.0 / chars:0.0}%）");
        }
        W("done");
    }

    /// --mic-compare <原话> <ggml-small.bin> <结果文件>：用户同意后，开麦克风录 8 秒（旁边脚本用喇叭念原话），
    /// 同一段录音分别交给桌面引擎和本机模型。只写长度、音量、两边错几个字，不写认出的字，录音不存
    public static void MicCompare(string said, string model, string outFile)
    {
        var log = new System.Text.StringBuilder();
        try
        {
            Asr.UseModelForTest(model);
            var sw = System.Diagnostics.Stopwatch.StartNew();
            float[] pcm;
            using (var mic = Mic.Open())
            {
                log.AppendLine($"mic open {sw.ElapsedMilliseconds} ms");
                while (sw.ElapsedMilliseconds < 8000) Thread.Sleep(50);
                pcm = mic.Stop();
            }
            double peak = pcm.Length == 0 ? 0 : pcm.Max(x => Math.Abs(x)); double rms = Math.Sqrt(pcm.Average(x => (double)x * x));
            log.AppendLine($"recorded {pcm.Length / 16000.0:0.0} s, peak {peak:0.000}, rms {rms:0.0000}");
            sw.Restart();
            string a; try { a = Recognize(pcm, "hans"); } catch (Exception e) { a = ""; log.AppendLine("desk error " + e.GetType().Name); }
            log.AppendLine($"桌面引擎: {sw.ElapsedMilliseconds} ms, {Chars(a)} 字, 错 {Err(said, a)} / {Chars(said)}");
            var (lang, prompt) = Asr.LanguageFor("hans");
            sw.Restart();
            string b; try { b = Asr.Transcribe(pcm, lang, prompt); } catch (Exception e) { b = ""; log.AppendLine("whisper error " + e.GetType().Name); }
            log.AppendLine($"本机模型: {sw.ElapsedMilliseconds} ms, {Chars(b)} 字, 错 {Err(said, b)} / {Chars(said)}");
            Array.Clear(pcm);
        }
        catch (Exception e) { log.AppendLine($"FAIL {e.GetType().Name}: {e.Message}"); }
        File.WriteAllText(outFile, log.ToString());
    }
}
#endif
