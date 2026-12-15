using System.Runtime.InteropServices;

namespace Typefly;

/// 0.9.10「Windows 联网识别（试用）」：Windows.Media.SpeechRecognition 的听写，和 Win+H 同一类，声音由 Windows 发给微软识别（要打开
/// Windows 设置 › 隐私和安全性 › 语音 › 联机语音识别）。0.9.5/0.9.6 接过：松开后只等 2.5 秒，在用户的 PC 上 4 次都没出字，
/// 没查清是慢还是接不上；这次一按下就开始认、松开后最多等 15 秒，并把识别器每一步的状态和时间记进日志（不记认出的字）。
/// 和截图认字一样直接按 WinRT 接口表调用，不下载 SDK、不加第三方。Typefly 自己不存、不上传声音
internal static unsafe class OnlineAsr
{
    private static readonly Guid IID_IRecognizerFactory = new("60c488dd-7fb8-4033-ac70-d046f64818e1");
    private static readonly Guid IID_IRecognizerStatics = new("87a35eac-a7dc-4b0b-bcc9-24f47c0b7ebf");
    private static readonly Guid IID_IRecognizer2 = new("63c9baf1-91e3-4ea4-86a1-7c3867d084a6");
    private static readonly Guid IID_ILanguageFactory = new("9b0252ac-0c27-44f8-b792-9793fb66c63e");
    private static readonly Guid IID_IAsyncInfo = new("00000036-0000-0000-c000-000000000046");
    private static readonly Guid IID_IClosable = new("30d5a829-7fa4-4026-83bb-d75bae4ea99e");

    [DllImport("combase.dll")] private static extern int RoInitialize(int type);
    [DllImport("combase.dll")] private static extern int RoGetActivationFactory(IntPtr classId, ref Guid iid, out IntPtr factory);
    [DllImport("combase.dll", CharSet = CharSet.Unicode)] private static extern int WindowsCreateString(string s, int length, out IntPtr h);
    [DllImport("combase.dll")] private static extern int WindowsDeleteString(IntPtr h);
    [DllImport("combase.dll")] private static extern char* WindowsGetStringRawBuffer(IntPtr h, out uint length);

    private static void** V(IntPtr p) => *(void***)p;
    private static void Release(IntPtr p) { if (p != IntPtr.Zero) Marshal.Release(p); }

    internal sealed class SpeechException(string message, int hr = 0) : Exception(message) { public int Code = hr; }

    private static void Check(int hr, string what) { if (hr < 0) throw new SpeechException(Describe(hr, what), hr); }

    private static IntPtr Factory(string cls, Guid iid)
    {
        Check(WindowsCreateString(cls, cls.Length, out var h), cls);
        try { Check(RoGetActivationFactory(h, ref iid, out var f), cls); return f; }
        finally { WindowsDeleteString(h); }
    }

    private static string Str(IntPtr h)
    {
        if (h == IntPtr.Zero) return "";
        var p = WindowsGetStringRawBuffer(h, out var n);
        var s = new string(p, 0, (int)n);
        WindowsDeleteString(h);
        return s;
    }

    /// 错误码 → 用户看得懂的一句（照着做就行）
    public static string Describe(int hr, string what = "")
    {
        return (uint)hr switch
        {
            0x80045509 => L.T("Windows 的「联机语音识别」没打开：在 Windows 设置 › 隐私和安全性 › 语音 里打开"),
            0x80070005 => L.T("Windows 不让这个程序用语音识别（拒绝访问）：看看 Windows 设置 › 隐私和安全性 › 麦克风 里是否允许桌面应用"),
            0x8004503A => L.T("Windows 联网识别不支持这种语言，请用本机语音模型"),
            _ => L.F("Windows 联网识别出错（{0}）", $"0x{(uint)hr:X8}"),
        };
    }

    private static string DescribeStatus(int status) => status switch
    {
        1 => L.T("Windows 联网识别不支持这种语言，请用本机语音模型"),
        9 => L.T("Windows 联网识别连不上微软的服务（网络不通），请用本机语音模型"),
        10 => L.T("麦克风用不了：看看是不是没插麦克风、被别的程序占着"),
        4 => L.T("声音太小或太吵，没认出来"),
        _ => "",
    };

    // MARK: 语言

    /// Windows 联网识别能认哪些语言
    public static List<string> Languages()
    {
        RoInitialize(1);
        var list = new List<string>();
        var statics = Factory("Windows.Media.SpeechRecognition.SpeechRecognizer", IID_IRecognizerStatics);
        try
        {
            IntPtr view;
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(statics)[7])(statics, &view), "languages");
            uint n;
            ((delegate* unmanaged[Stdcall]<IntPtr, uint*, int>)V(view)[7])(view, &n);
            for (uint i = 0; i < n; i++)
            {
                IntPtr lang;
                if (((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)V(view)[6])(view, i, &lang) < 0) continue;
                IntPtr h;
                ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(lang)[6])(lang, &h);
                list.Add(Str(h));
                Release(lang);
            }
            Release(view);
        }
        finally { Release(statics); }
        return list;
    }

    /// 输入语言 → Windows 识别用的语言名（没装就 null）
    public static string? TagFor(string mode, IList<string> available)
    {
        string[] want = mode switch
        {
            "hans" => new[] { "zh-Hans-CN", "zh-CN", "zh-Hans" },
            "hant" => new[] { "zh-Hant-TW", "zh-TW", "zh-Hant", "zh-HK", "zh-Hant-HK" },
            "ja" => new[] { "ja", "ja-JP" },
            "en" => new[] { "en-US", "en-GB", "en" },
            "ko" => new[] { "ko", "ko-KR" },
            _ => new[] { mode },
        };
        foreach (var w in want)
            foreach (var a in available)
                if (a.Equals(w, StringComparison.OrdinalIgnoreCase)) return a;
        string prefix = mode is "hans" or "hant" ? "zh-" : mode + "-";
        if (mode is not ("hans" or "hant")) foreach (var a in available) if (a.Equals(mode, StringComparison.OrdinalIgnoreCase)) return a;
        foreach (var a in available)
            if (a.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) && !(mode == "hans" && a.Contains("Hant")) && !(mode == "hant" && (a.Contains("Hans") || a.EndsWith("-CN"))))
                return a;
        return null;
    }

    // MARK: 识别器（每种语言建一次，编译好留着）

    private static readonly Dictionary<string, IntPtr> recognizers = new();
    private static readonly object gate = new();

    private static IntPtr Recognizer(string tag)
    {
        lock (gate)
        {
            if (recognizers.TryGetValue(tag, out var r)) return r;
            var langFactory = Factory("Windows.Globalization.Language", IID_ILanguageFactory);
            var factory = Factory("Windows.Media.SpeechRecognition.SpeechRecognizer", IID_IRecognizerFactory);
            IntPtr lang = IntPtr.Zero, rec = IntPtr.Zero, timeouts = IntPtr.Zero;
            try
            {
                Check(WindowsCreateString(tag, tag.Length, out var h), tag);
                try { Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)V(langFactory)[6])(langFactory, h, &lang), "language"); }
                finally { WindowsDeleteString(h); }
                Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)V(factory)[6])(factory, lang, &rec), "SpeechRecognizer");
                // 停顿多久算一段说完：0.8 秒（默认太短，一句话会被切碎）；开头 8 秒不说话才算超时
                if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(rec)[8])(rec, &timeouts) >= 0 && timeouts != IntPtr.Zero)
                {
                    ((delegate* unmanaged[Stdcall]<IntPtr, long, int>)V(timeouts)[7])(timeouts, 80_000_000);
                    ((delegate* unmanaged[Stdcall]<IntPtr, long, int>)V(timeouts)[9])(timeouts, 8_000_000);
                }
                IntPtr op;
                Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(rec)[10])(rec, &op), "CompileConstraintsAsync");
                var result = Await(op, 15000, () => false);
                try
                {
                    int status;
                    ((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(result)[6])(result, &status);
                    if (status != 0) throw new SpeechException(DescribeStatus(status) is { Length: > 0 } d ? d : L.F("Windows 联网识别出错（{0}）", status));
                }
                finally { Release(result); }
                recognizers[tag] = rec;
                rec = IntPtr.Zero;
                return recognizers[tag];
            }
            finally { Release(timeouts); Release(rec); Release(lang); Release(factory); Release(langFactory); }
        }
    }

    /// 等一个 IAsyncOperation 做完，取结果（失败按错误码抛出）。stop() 返回 true 就取消
    private static IntPtr Await(IntPtr op, int timeoutMs, Func<bool> stop)
    {
        IntPtr info = IntPtr.Zero;
        try
        {
            var iid = IID_IAsyncInfo;
            Check(Marshal.QueryInterface(op, ref iid, out info), "IAsyncInfo");
            int status = 0;
            var until = Environment.TickCount64 + timeoutMs;
            while (true)
            {
                ((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(info)[7])(info, &status);
                if (status != 0) break;
                if (Environment.TickCount64 > until || stop()) { ((delegate* unmanaged[Stdcall]<IntPtr, int>)V(info)[9])(info); throw new OperationCanceledException(); }
                Thread.Sleep(15);
            }
            if (status == 3)
            {
                int hr;
                ((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(info)[8])(info, &hr);
                throw new SpeechException(Describe(hr), hr);
            }
            if (status != 1) throw new OperationCanceledException();
            IntPtr result;
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(op)[8])(op, &result), "GetResults");
            return result;
        }
        finally { Release(info); Release(op); }
    }

    /// 设置里选「Windows 联网识别」时查一下能不能用（建识别器、编译，不开麦克风）。能用 = null，不能用 = 原因
    public static string? Check(string mode)
    {
        try
        {
            RoInitialize(1);
            var tag = TagFor(mode, Languages());
            if (tag == null) return DescribeStatus(1);
            Recognizer(tag);
            return null;
        }
        catch (SpeechException e) { Log.Write($"Windows 联网识别：查不过（0x{e.Code:X8}）"); return e.Message; }
        catch (Exception e) { Log.Write($"Windows 联网识别：查不过（{e.GetType().Name}）"); return L.F("Windows 联网识别出错（{0}）", e.GetType().Name); }
    }

    /// 提前建好识别器（按住说话时不用等）
    public static void Preload(string mode) => ThreadPool.QueueUserWorkItem(_ => { try { Check(mode); } catch { } });

    // MARK: 一次按住说话（一按下就开始，短按、组合键就取消）

    private static readonly string[] StateNames = { "Idle", "Capturing", "Processing", "SoundStarted", "SoundEnded", "SpeechDetected", "Paused" };
    public const int WaitAfterRelease = 15000;

    internal sealed class Session
    {
        private volatile bool released, cancelled;
        private long releasedAt;
        private readonly ManualResetEventSlim done = new();
        private readonly System.Text.StringBuilder text = new();
        private readonly System.Text.StringBuilder trace = new();
        private readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
        private readonly string mode;
        public string? Error { get; private set; }
        public int Pieces { get; private set; }
        /// 这次的经过（给日志）：识别器几毫秒准备好、每个状态在第几毫秒、松开在第几毫秒、每段结果的状态和字数。不含认出的字
        public string Trace { get { lock (trace) return trace.ToString().Trim(); } }
        public long ReleaseToDoneMs { get; private set; } = -1;

        public Session(string mode)
        {
            this.mode = mode;
            new Thread(Run) { IsBackground = true, Name = "online-asr" }.Start();
        }

        private void Note(string s) { lock (trace) trace.Append(s).Append(' '); }

        /// 松开：等最后一段认完（最多 15 秒），返回认出的字
        public string Finish()
        {
            Interlocked.Exchange(ref releasedAt, clock.ElapsedMilliseconds);
            released = true;
            Note($"松开@{clock.ElapsedMilliseconds}");
            done.Wait(WaitAfterRelease + 3000);
            lock (text) return text.ToString().Trim();
        }

        public void Cancel() { cancelled = true; released = true; }

        private void Run()
        {
            IntPtr r2 = IntPtr.Zero;
            try
            {
                RoInitialize(1);
                var tag = TagFor(mode, Languages());
                if (tag == null) { Error = DescribeStatus(1); Note("没有这种语言"); return; }
                var rec = Recognizer(tag);
                Note($"识别器@{clock.ElapsedMilliseconds}");
                var iid2 = IID_IRecognizer2;
                if (Marshal.QueryInterface(rec, ref iid2, out r2) < 0) r2 = IntPtr.Zero;
                int lastState = -1;
                void Poll()
                {
                    if (r2 == IntPtr.Zero) return;
                    int st;
                    if (((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(r2)[7])(r2, &st) < 0 || st == lastState) return;
                    lastState = st;
                    Note($"{(st >= 0 && st < StateNames.Length ? StateNames[st] : st.ToString())}@{clock.ElapsedMilliseconds}");
                }
                bool spaced = !(tag.StartsWith("zh", StringComparison.OrdinalIgnoreCase) || tag.StartsWith("ja", StringComparison.OrdinalIgnoreCase));
                while (!cancelled)
                {
                    IntPtr op;
                    Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(rec)[11])(rec, &op), "RecognizeAsync");
                    IntPtr result;
                    try
                    {
                        result = Await(op, 180_000, () =>
                        {
                            Poll();
                            if (cancelled) return true;
                            if (!released) return false;
                            if (clock.ElapsedMilliseconds - Interlocked.Read(ref releasedAt) < WaitAfterRelease) return false;
                            Note($"等满{WaitAfterRelease / 1000}秒没结果@{clock.ElapsedMilliseconds}");
                            StopNow(rec);
                            return true;
                        });
                    }
                    catch (OperationCanceledException) { break; }
                    try
                    {
                        int status;
                        ((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(result)[6])(result, &status);
                        string piece = "";
                        if (status == 0)
                        {
                            IntPtr h;
                            ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(result)[7])(result, &h);
                            piece = Str(h).Trim();
                            if (piece.Length > 0)
                                lock (text) { if (text.Length > 0 && spaced) text.Append(' '); text.Append(piece); Pieces++; }
                        }
                        Note($"结果(status={status},{piece.Length}字)@{clock.ElapsedMilliseconds}");
                        if (status != 0 && status != 4 && status != 7 && DescribeStatus(status) is { Length: > 0 } d) { Error = d; break; }
                    }
                    finally { Release(result); }
                    if (released) break;
                }
            }
            catch (SpeechException e) { Error = e.Message; Note($"出错0x{e.Code:X8}@{clock.ElapsedMilliseconds}"); }
            catch (Exception e) { Error = L.F("Windows 联网识别出错（{0}）", e.GetType().Name); Note($"出错{e.GetType().Name}@{clock.ElapsedMilliseconds}"); }
            finally
            {
                Release(r2);
                if (released && !cancelled) ReleaseToDoneMs = clock.ElapsedMilliseconds - Interlocked.Read(ref releasedAt);
                done.Set();
            }
        }

        private static void StopNow(IntPtr rec)
        {
            var iid = IID_IRecognizer2;
            if (Marshal.QueryInterface(rec, ref iid, out var r2) < 0) return;
            try
            {
                IntPtr action;
                if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(r2)[8])(r2, &action) >= 0) Release(action);
            }
            finally { Release(r2); }
        }
    }

    /// 测试版：--online-check 结果文件：不开麦克风，只看这台电脑能不能建识别器、编译听写（后台 SSH 和用户会话都能跑）
#if BUBBLE_TEST
    public static void CheckTest(string outFile)
    {
        var log = new System.Text.StringBuilder();
        try
        {
            RoInitialize(1);
            var langs = Languages();
            log.AppendLine("topic languages: " + string.Join(", ", langs));
            log.AppendLine("hans -> " + (TagFor("hans", langs) ?? "none"));
            var sw = System.Diagnostics.Stopwatch.StartNew();
            var problem = Check("hans");
            log.AppendLine($"check hans: {(problem ?? "ok")} · {sw.ElapsedMilliseconds} ms");
            using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy");
            log.AppendLine($"OnlineSpeechPrivacy HasAccepted = {k?.GetValue("HasAccepted") ?? "(none)"}");
            log.AppendLine($"elevated = {new System.Security.Principal.WindowsPrincipal(System.Security.Principal.WindowsIdentity.GetCurrent()).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator)}");
        }
        catch (Exception e) { log.AppendLine($"FAIL {e.GetType().Name}: {e.Message}"); }
        File.WriteAllText(outFile, log.ToString());
    }
#endif
}
