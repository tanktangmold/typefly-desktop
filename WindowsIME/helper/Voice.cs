using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Typefly;

/// 0.9.0 按住说话（用户 12-15：Win + H 要弹对话框、有时卡、有延迟；说完自动整理口语；说话时要有波浪让人知道在用 Typefly）。
/// 和 Mac 一样：按住右 Alt 超过 0.25 秒、中间没按别的键 → 开始听，光标旁出小条（波浪跟着音量跳）；
/// 松开 → 本机识别（Asr）→ 说完自动整理（有 AI 时，按「通顺」润色）→ 上屏到原来的输入框，算刚上屏的一句（接着按 Alt+数字 就译）。
/// 按住时按了别的键 = Alt 组合键，取消；Esc 取消。短按右 Alt 照旧。右 Alt 是 AltGr 的键盘布局不用它（自检里说，设置里能换键）。
/// 录音只在内存里，不存文件、不上传；日志只写时长、字数、耗时
internal static class Voice
{
    private const int Idle = 0, Pending = 1, Listening = 2, Working = 3;
    private static volatile int state;
    private static volatile int keyVk = 0xA5;   // 右 Alt
    private static volatile bool enabled = true;
    private static long altGrAt;
    private static volatile bool swallowEscUp;
    private static int gen;
    private static System.Threading.Timer? holdTimer, prefsTimer;

    /// 右 Alt 是 AltGr（这台电脑的键盘布局拿它打特殊字母）：自检里提示换键
    public static bool AltGrSeen { get; private set; }

    public static void Start()
    {
        ReadPrefs();
        if (online) OnlineAsr.Preload(ImePrefs.CurrentInputMode);   // 先建好联网识别器（不开麦克风）
        holdTimer = new System.Threading.Timer(_ => HoldElapsed(), null, Timeout.Infinite, Timeout.Infinite);
        prefsTimer = new System.Threading.Timer(_ => ReadPrefs(), null, 2000, 2000);
    }

    private static volatile bool online, modelReady;

    private static void ReadPrefs()
    {
        try { enabled = ImePrefs.VoiceOn; keyVk = ImePrefs.VoiceKey; online = ImePrefs.VoiceOnline; modelReady = Asr.Downloaded; } catch { }
    }

    // MARK: 一按下就开始录（0.9.10）
    // 以前按住满 250 ms 才开麦克风（再加开麦约 230 ms），一按就说的话开头约 0.48 秒没录到，前两三个字丢了。
    // 现在一按下就在后台开麦克风录进内存（联网识别也一按下就开始认）；满 250 ms 确认是按住说话就接着用，
    // 短按、组合键就丢掉。录音只在内存里

    private static readonly object earlyGate = new();
    private static Mic? earlyMic;
    private static OnlineAsr.Session? earlySession;
    private static int earlyGen;
    private static ManualResetEventSlim? earlyReady;
    private static long earlyPressAt;
    /// 测试用：开过几次、丢过几次
    internal static int EarlyStarts, EarlyDrops;

    private static void StartEarly()
    {
        if (!online && !modelReady) return;   // 没准备好：不开麦克风，松开后照旧提示
        ManualResetEventSlim ready;
        int g;
        lock (earlyGate) { g = ++earlyGen; earlyReady = ready = new ManualResetEventSlim(); earlyPressAt = Environment.TickCount64; }
        EarlyStarts++;
        bool withSession = online;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            Mic? m = null;
            OnlineAsr.Session? s = null;
            try { if (withSession) s = new OnlineAsr.Session(ImePrefs.CurrentInputMode); } catch { }
            try { m = Mic.Open(); } catch { }
            lock (earlyGate)
            {
                if (g == earlyGen) { earlyMic = m; earlySession = s; m = null; s = null; }
            }
            s?.Cancel();
            m?.Dispose();
            ready.Set();
        });
    }

    private static void DropEarly()
    {
        Mic? m; OnlineAsr.Session? s;
        lock (earlyGate) { earlyGen++; m = earlyMic; s = earlySession; earlyMic = null; earlySession = null; }
        EarlyDrops++;
        s?.Cancel();
        if (m != null) ThreadPool.QueueUserWorkItem(_ => m.Dispose());
    }

    /// 界面线程开始听时取走一按下就开的麦克风（还在开就等一会儿）；返回按下到开始录音的毫秒数
    private static (Mic? Mic, OnlineAsr.Session? Session, long OpenedMs) TakeEarly()
    {
        ManualResetEventSlim? r;
        lock (earlyGate) r = earlyReady;
        r?.Wait(1500);
        lock (earlyGate)
        {
            var got = (earlyMic, earlySession, earlyMic?.OpenedAt is long t ? t - earlyPressAt : -1);
            earlyMic = null; earlySession = null; earlyGen++;
            return got;
        }
    }

    /// 0.9.5 按住说话的键能自己选（用户 12-15）：只能是按住不影响打字的单个键
    public static string KeyLabel(int vk) => vk switch
    {
        0xA5 => L.T("右 Alt"),
        0xA3 => L.T("右 Ctrl"),
        0x5D => L.T("菜单键"),
        0x91 => "Scroll Lock",
        0x13 => "Pause",
        >= 0x70 and <= 0x87 => "F" + (vk - 0x6F),
        _ => $"0x{vk:X2}",
    };

    /// 能拿来按住说话的键。不行 = 原因
    public static string? Refuse(int vk) => vk switch
    {
        0xA5 or 0xA3 or 0x5D or 0x91 or 0x13 => null,
        >= 0x70 and <= 0x74 => null,                 // F1～F5
        >= 0x7A and <= 0x87 => null,                 // F11～F24
        >= 0x75 and <= 0x79 => L.T("F6～F10 打日文时用来换假名，不能拿来按住说话"),
        0xA0 or 0xA1 or 0x10 => L.T("Shift 用来换输入语言，不能拿来按住说话"),
        0xA2 or 0xA4 or 0x11 or 0x12 => L.T("左边的 Ctrl、Alt 组合键常用，不能拿来按住说话"),
        0x5B or 0x5C => L.T("Windows 键留给系统，不能拿来按住说话"),
        _ => L.T("这个键打字要用，不能拿来按住说话：选右 Alt、右 Ctrl、菜单键或 F1～F5、F11、F12"),
    };

    /// 设置里正在改按住说话的键：下一个真按的键交给它（钩子里按下、松开都拦下）
    /// 0.9.5（用户实测：按着不放时提示每 0.3 秒重弹一次）：开始不了（没准备好、麦克风开不起来）以后，等这次松开再说
    private static volatile bool waitUp;
    private static void WaitForRelease() => waitUp = NativeMethods.GetAsyncKeyState(keyVk) < 0;

    private static volatile Action<int>? capture;
    private static volatile int captureUp;
    public static void Capture(Action<int>? onKey) => capture = onKey;

    // MARK: 钩子里（要快：不碰界面、不读注册表）

    /// 钩子收到用户真按的键。回 true = 拦下（录音时的 Esc）
    public static bool OnKey(uint vk, uint scan, bool down)
    {
        if (captureUp != 0 && !down && vk == captureUp) { captureUp = 0; return true; }
        if (capture is { } cap && down)
        {
            if (vk == 0xA2 && scan == 0x21D) return false;   // AltGr 先送的假左 Ctrl
            capture = null;
            captureUp = (int)vk;
            Post(() => cap((int)vk));
            return true;
        }
        if (!enabled) return false;
        // AltGr 布局：按右 Alt 时 Windows 先送一个假的左 Ctrl（扫描码 0x21D）
        if (vk == 0xA2 && scan == 0x21D) { if (down) altGrAt = Environment.TickCount64; return false; }
        if (vk == keyVk)
        {
            if (down)
            {
                if (state != Idle || waitUp) return false;   // 按着不放的自动重复；没准备好的提示出过了，等松开
                if (vk == 0xA5 && Environment.TickCount64 - altGrAt < 100)
                {
                    if (!AltGrSeen) { AltGrSeen = true; ThreadPool.QueueUserWorkItem(_ => Log.Write("按住说话：右 Alt 是 AltGr（键盘布局要用它），不用它")); }
                    return false;
                }
                state = Pending;
                StartEarly();
                holdTimer?.Change(250, Timeout.Infinite);
                return false;
            }
            waitUp = false;
            if (state == Pending) { state = Idle; DropEarly(); return false; }   // 短按：照旧，一按下开的麦克风丢掉
            if (state == Listening) { state = Working; Post(Finish); }
            return false;
        }
        if (!down)
        {
            if (vk == 0x1B && swallowEscUp) { swallowEscUp = false; return true; }
            return false;
        }
        switch (state)
        {
            case Pending:
                state = Idle;   // Alt 组合键
                DropEarly();
                return false;
            case Listening:
            case Working:
                bool esc = vk == 0x1B;
                if (!esc && state == Working) return false;   // 识别、整理时接着打字不打断（结果出来照样上屏）
                state = Idle;
                Post(() => Cancel(esc ? "Esc" : "按了别的键"));
                if (esc) swallowEscUp = true;
                return esc;
        }
        return false;
    }

    private static void HoldElapsed()
    {
        if (state != Pending) return;
        if (NativeMethods.GetAsyncKeyState(keyVk) >= 0) { state = Idle; DropEarly(); return; }
        state = Listening;
        if (keyVk is 0xA5 or 0xA4) SelectionKeys.MaskAltNow();   // 松开 Alt 时程序不开菜单栏
        Post(Begin);
    }

    private static void Post(Action a) { try { Program.Ui.BeginInvoke(a); } catch { } }

#if BUBBLE_TEST
    /// 测试用：不装钩子、不碰麦克风，把一串按键喂给 OnKey，看状态、拦不拦
    /// 没下载模型时按住说话：返回出来的提示
    public static string? TestNotReady()
    {
        state = Listening;
        VoiceBar.LastMessage = null;
        try { Begin(); } catch (Exception e) { return "threw " + e.GetType().Name; }
        state = Idle;
        return VoiceBar.LastMessage;
    }

    public static void KeysTest(string outFile)
    {
        var log = new System.Text.StringBuilder();
        int fails = 0;
        void Check(string name, bool ok, string got) { log.AppendLine($"{(ok ? "PASS" : "FAIL")} {name}: {got}"); if (!ok) fails++; }
        enabled = true; keyVk = 0xA5;
        // 1. 短按右 Alt：照旧
        state = Idle; OnKey(0xA5, 0x38, true); int s1 = state; OnKey(0xA5, 0x38, false);
        Check("short press: pending then idle", s1 == Pending && state == Idle, $"{s1}->{state}");
        // 0.9.10 一按下就开始录：模型在时一按下就开（后台），短按、组合键都丢掉；没模型、没选联网识别时不开麦克风
        modelReady = true; online = false; EarlyStarts = EarlyDrops = 0;
        state = Idle; OnKey(0xA5, 0x38, true); OnKey(0xA5, 0x38, false);
        state = Idle; OnKey(0xA5, 0x38, true); OnKey(0x09, 0x0F, true); OnKey(0x09, 0x0F, false); OnKey(0xA5, 0x38, false);
        Check("press starts recording at once; short press and combo drop it", EarlyStarts == 2 && EarlyDrops == 2 && earlyMic == null, $"starts={EarlyStarts} drops={EarlyDrops}");
        modelReady = false; EarlyStarts = 0;
        state = Idle; OnKey(0xA5, 0x38, true); OnKey(0xA5, 0x38, false);
        Check("no model, no online: mic not opened on press", EarlyStarts == 0, $"starts={EarlyStarts}");
        Thread.Sleep(300);   // 后台开麦克风的线程收尾（这里开不开得了都行）
        // 2. 按住右 Alt 时按 Tab（Alt+Tab）：不开始听，Tab 不拦
        state = Idle; OnKey(0xA5, 0x38, true); bool tab = OnKey(0x09, 0x0F, true);
        Check("alt+tab: back to idle, tab passes", state == Idle && !tab, $"state={state} swallowed={tab}");
        OnKey(0x09, 0x0F, false); OnKey(0xA5, 0x38, false);
        // 3. 正在听时按 Esc：取消，Esc 按下、松开都拦下
        state = Listening; bool escDown = OnKey(0x1B, 0x01, true); bool escUp = OnKey(0x1B, 0x01, false);
        Check("esc while listening: cancel, swallowed", state == Idle && escDown && escUp, $"state={state} down={escDown} up={escUp}");
        OnKey(0xA5, 0x38, false);
        // 4. 正在听时按别的键（Alt 组合键）：取消，键照常给程序
        state = Listening; bool f = OnKey(0x46, 0x21, true);
        Check("other key while listening: cancel, passes", state == Idle && !f, $"state={state} swallowed={f}");
        // 5. 正在听时松开：开始识别
        state = Listening; OnKey(0xA5, 0x38, false);
        Check("release while listening: working", state == Working, $"state={state}");
        // 6. 识别中接着打字：不打断
        bool typing = OnKey(0x41, 0x1E, true);
        Check("typing while working: keeps working", state == Working && !typing, $"state={state}");
        state = Idle;
        // 7. AltGr 布局：先来假的左 Ctrl（扫描码 0x21D）再来右 Alt：不当按住说话
        AltGrSeen = false;
        OnKey(0xA2, 0x21D, true); OnKey(0xA5, 0x38, true);
        Check("altgr layout: ignored, noted", state == Idle && AltGrSeen, $"state={state} altgr={AltGrSeen}");
        OnKey(0xA5, 0x38, false); OnKey(0xA2, 0x21D, false);
        AltGrSeen = false;
        // 8. 换成右 Ctrl：右 Alt 不再管
        keyVk = 0xA3; OnKey(0xA5, 0x38, true);
        Check("key = right ctrl: right alt ignored", state == Idle, $"state={state}");
        OnKey(0xA5, 0x38, false); OnKey(0xA3, 0x1D, true);
        Check("key = right ctrl: pending", state == Pending, $"state={state}");
        OnKey(0xA3, 0x1D, false); keyVk = 0xA5;
        // 9. 关掉：什么都不管
        enabled = false; OnKey(0xA5, 0x38, true);
        Check("off: ignored", state == Idle, $"state={state}");
        OnKey(0xA5, 0x38, false); enabled = true;
        // 0.9.5 ⓪ 没准备好的提示出过以后按着不放：自动重复的按下不再重来，松开后下一次照常
        keyVk = 0xA5; state = Idle; waitUp = true; altGrAt = 0;   // 上面 AltGr 那条刚记过时间
        OnKey(0xA5, 0x38, true); int r1 = state; OnKey(0xA5, 0x38, true); int r2 = state; OnKey(0xA5, 0x38, false);
        OnKey(0xA5, 0x38, true); int r3 = state; OnKey(0xA5, 0x38, false);
        Check("not ready + held: repeats ignored until release", r1 == Idle && r2 == Idle && r3 == Pending && !waitUp, $"{r1},{r2},{r3}");
        // 0.9.5 ① 右 Alt 和 Alt+数字 不互相误触：按着右 Alt 马上按 1 → 不开始听，1 照常交给翻译键（不拦）
        keyVk = 0xA5; state = Idle;
        OnKey(0xA5, 0x38, true); bool one = OnKey(0x31, 0x02, true);
        Check("right alt + 1 quickly: no voice, 1 passes to translate key", state == Idle && !one, $"state={state} swallowed={one}");
        OnKey(0x31, 0x02, false); OnKey(0xA5, 0x38, false);
        // ② 已经在听时按 1 → 取消录音，1 照常交给翻译键
        state = Listening; one = OnKey(0x31, 0x02, true);
        Check("listening + 1: cancel, 1 passes", state == Idle && !one, $"state={state} swallowed={one}");
        OnKey(0x31, 0x02, false); OnKey(0xA5, 0x38, false);
        // ③ 左 Alt + 1（翻译键）：语音完全不管
        state = Idle; OnKey(0xA4, 0x38, true); one = OnKey(0x31, 0x02, true);
        Check("left alt + 1: voice untouched", state == Idle && !one, $"state={state} swallowed={one}");
        OnKey(0x31, 0x02, false); OnKey(0xA4, 0x38, false);
        // ④ 换成 F5：按住 F5 → 等着开始听；自动重复不重来；短按松开照旧
        keyVk = 0x74; state = Idle;
        OnKey(0x74, 0x3F, true); int f5a = state; OnKey(0x74, 0x3F, true); int f5b = state; OnKey(0x74, 0x3F, false);
        Check("key = F5: pending, repeat ignored, short press idle", f5a == Pending && f5b == Pending && state == Idle, $"{f5a},{f5b}->{state}");
        bool ralt = OnKey(0xA5, 0x38, true); OnKey(0xA5, 0x38, false);
        Check("key = F5: right alt ignored", state == Idle && !ralt, $"state={state}");
        keyVk = 0xA5;
        // ⑤ 设置里改键：下一个真按的键交给设置（按下、松开都拦下），之后照常
        Capture(_ => { });
        bool capDown = OnKey(0xA3, 0x1D, true), capUp = OnKey(0xA3, 0x1D, false), after = OnKey(0xA3, 0x1D, true);
        OnKey(0xA3, 0x1D, false);
        Check("capture: next key swallowed down+up, then normal", capDown && capUp && !after && capture == null, $"{capDown} {capUp} {after}");
        // ⑥ 哪些键能拿来按住说话
        Check("allowed keys", Refuse(0xA5) == null && Refuse(0xA3) == null && Refuse(0x5D) == null && Refuse(0x74) == null && Refuse(0x7B) == null, "");
        Check("refused keys", Refuse(0x77) != null && Refuse(0x41) != null && Refuse(0xA0) != null && Refuse(0xA4) != null && Refuse(0x20) != null && Refuse(0x5B) != null, "");
        Check("key labels", KeyLabel(0x74) == "F5" && KeyLabel(0x7B) == "F12" && KeyLabel(0xA3) == L.T("右 Ctrl"), $"{KeyLabel(0x74)} {KeyLabel(0x7B)}");
        // 10. 静音裁剪：前后各 1 秒静音、中间 1 秒声音 → 留 1.4 秒左右
        var pcm = new float[48000];
        for (int i = 16000; i < 32000; i++) pcm[i] = (float)(0.3 * Math.Sin(i * 0.05));
        var trimmed = Asr.Trim(pcm);
        Check("trim silence", trimmed.Length is > 20000 and < 24000, $"{pcm.Length} -> {trimmed.Length}");
        Check("audio ctx", Asr.AudioCtx(16000 * 6) == 428 && Asr.AudioCtx(16000 * 60) == 1500, $"{Asr.AudioCtx(16000 * 6)} {Asr.AudioCtx(16000 * 60)}");
        log.AppendLine(fails == 0 ? "ALL PASS" : $"{fails} FAIL");
        File.WriteAllText(outFile, log.ToString());
    }
#endif

    // MARK: 界面线程

    private static Mic? mic;
    private static OnlineAsr.Session? session;
    private static bool useOnline;
    private static long startMs = -1;
    private static IntPtr target;
    private static Rectangle caret;
    private static string tag = "hans";
    private static Stopwatch held = new();
    private static CancellationTokenSource? work;

    private static void Begin()
    {
        if (state != Listening) return;
        gen++;
        target = NativeMethods.GetForegroundWindow();
        caret = SelectionKeys.FocusCaret(target);
        if (caret == Rectangle.Empty && Caret.ImeActive) caret = Caret.Last;
        tag = ImePrefs.CurrentInputMode;
        var label = Language.Find(InputLanguages.Code(InputLanguages.All.First(m => m.Tag == tag)))?.Label ?? tag;
        useOnline = ImePrefs.VoiceOnline;
        if (!useOnline && !Asr.Downloaded)
        {
            // 没下载模型：说清楚去哪里下（不拿认不准的识别凑合）
            DropEarly();
            state = Idle;
            WaitForRelease();
            VoiceBar.Message(L.T("语音输入还没准备好"), L.F("先下载语音模型（约 {0} MB，只下一次）：点任务栏的「中」› 设置 › 语音输入 › 下载", Asr.Current.Bytes / 1_000_000), caret, 6);
            Log.Write("按住说话：还没下载语音模型");
            return;
        }
        VoiceWords.Preload();
        if (!useOnline) Asr.Preload();
        // 0.9.10：用一按下就开的麦克风（和联网识别）；没有就现在开
        var (m0, s0, openedMs) = TakeEarly();
        session = s0;
        if (useOnline && session == null) session = new OnlineAsr.Session(tag);
        mic = m0;
        startMs = openedMs;
        try { mic ??= Mic.Open(); }
        catch (Exception e)
        {
            session?.Cancel();
            session = null;
            state = Idle;
            WaitForRelease();
            VoiceBar.Message(L.T("麦克风开不起来"), L.T("看看是不是没插麦克风、被别的程序占着，或在 设置 › 隐私和安全性 › 麦克风 里关了"), caret, 4);
            Log.Write($"按住说话：麦克风开不起来（{e.Message}）");
            return;
        }
        held.Restart();
        VoiceBar.Listen(L.F("正在听 · {0}", label), L.T("松开结束 · Esc 取消"), caret, () => mic?.Level ?? 0);
    }

    private static void Cancel(string why)
    {
        gen++;
        work?.Cancel();
        mic?.Dispose();
        mic = null;
        session?.Cancel();
        session = null;
        VoiceBar.Hide();
        Log.Write($"按住说话：取消（{why}）");
    }

    private static void Finish()
    {
        var m = mic;
        mic = null;
        var sess = session;
        session = null;
        bool viaOnline = useOnline;
        long opened = startMs;
        if (m == null) { sess?.Cancel(); state = Idle; VoiceBar.Hide(); return; }
        var pcm = m.Stop();
        double seconds = pcm.Length / 16000.0;
        double peak = pcm.Length == 0 ? 0 : pcm.Max(x => Math.Abs(x));
        if (seconds < 0.4 || peak < 0.02)
        {
            sess?.Cancel();
            state = Idle;
            VoiceBar.Message(L.T("没听到说话"), "", caret, 1.5);
            Log.Write($"按住说话：没听到（{seconds:0.0} 秒）");
            return;
        }
        int my = gen;
        var cts = work = new CancellationTokenSource();
        var (lang, prompt) = Asr.LanguageFor(tag);
        var styleTag = tag;
        VoiceBar.Working(L.T("正在识别…"));
        _ = Task.Run(async () =>
        {
            var sw = Stopwatch.StartNew();
            string text;
            // 日志里只有时间、状态、字数（0.9.10：按下到开始录音多少毫秒；联网识别每一步的状态）
            string route = (viaOnline ? "联网识别" : "本机模型") + $"，按下到开始录 {opened} ms，音量峰值 {peak:0.00}";
            if (viaOnline)
            {
                if (sess == null) { Post(() => { if (my == gen) { state = Idle; VoiceBar.Hide(); } }); return; }
                text = sess.Finish();
                route += $"，经过：{sess.Trace}，松开后 {sess.ReleaseToDoneMs} ms";
                if (text.Length == 0 && sess.Error is { } err)
                {
                    Post(() => { if (my == gen) { state = Idle; VoiceBar.Message(err, "", caret, 6); } });
                    Log.Write($"按住说话（{route}）：{seconds:0.0} 秒，出错，没有字");
                    return;
                }
            }
            else
            {
                try { text = Asr.Transcribe(pcm, lang, prompt); }
                catch (Exception e)
                {
                    Post(() => { if (my == gen) { state = Idle; VoiceBar.Message(e.Message, "", caret, 3); } });
                    Log.Write($"按住说话：识别出错（{e.GetType().Name}）");
                    return;
                }
            }
            Array.Clear(pcm);
            long asrMs = sw.ElapsedMilliseconds;
            if (text.Length == 0 || cts.IsCancellationRequested)
            {
                Post(() => { if (my == gen) { state = Idle; VoiceBar.Message(L.T("没听到说话"), "", caret, 1.5); } });
                Log.Write($"按住说话（{route}）：{seconds:0.0} 秒，识别 {asrMs} ms，没有字");
                return;
            }
            await Deliver(text, seconds, asrMs, styleTag, my, cts, route);
        });
    }

    /// 认出字以后：按常用词改同音错字 → 说完让 AI 整理（开着、有 AI 时）→ 上屏
    private static async Task Deliver(string text, double seconds, long asrMs, string styleTag, int my, CancellationTokenSource cts, string route)
    {
        var sw = Stopwatch.StartNew();
        // 0.9.1：和用户常用词同音、写错了的几个字换回用户的词（不到 1 毫秒）
        var (fixedText, fixes) = VoiceWords.Fix(text, styleTag);
        text = fixedText;
        string how = fixes > 0 ? $"按常用词改 {fixes} 处，原样" : "原样";
        long polishMs = 0;
        if (ImePrefs.VoicePolish && Translator.Ready)
        {
            Post(() => { if (my == gen) VoiceBar.Working(L.T("正在整理…")); });
            sw.Restart();
            try
            {
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
                limit.CancelAfter(10000);
                var polished = await Translator.PolishAsync(text, WritingStyle.Smooth, null, limit.Token);
                if (polished.Length > 0) { text = polished; how = fixes > 0 ? $"按常用词改 {fixes} 处，整理" : "整理"; }
            }
            catch (Exception e) when (!cts.IsCancellationRequested) { how = $"整理没成（{e.GetType().Name}），原样"; }
            catch { return; }
            polishMs = sw.ElapsedMilliseconds;
        }
        var final = text;
        Post(() =>
        {
            if (my != gen) return;
            state = Idle;
            VoiceBar.Hide();
            string where = Insert(final);
            Log.Write($"按住说话（{route}）：{seconds:0.0} 秒，识别 {asrMs} ms，{final.Length} 字，{how}{(polishMs > 0 ? $" {polishMs} ms" : "")}，{where}（{styleTag}）");
        });
    }

    /// 上屏到原来的输入框：前台没换 → 交给输入法（算刚上屏的一句）；没在用自由输入法 → 直接打进去；换了窗口 → 放进剪贴板
    private static string Insert(string text)
    {
        var fg = NativeMethods.GetForegroundWindow();
        if (fg != target)
        {
            try { Clipboard.SetText(text); } catch { }
            VoiceBar.Message(L.T("已复制，Ctrl+V 粘贴"), L.T("说话时换了窗口，没上屏"), caret, 3);
            return "换了窗口，放进剪贴板";
        }
        var ime = SelectionKeys.ImeWindow(fg);
        if (ime != IntPtr.Zero && SendText(ime, text)) return "输入法上屏";
        SelectionKeys.TypeText(text);
        return "直接打字";
    }

    private const int WM_COPYDATA = 0x004A;
    private const ulong VoiceCopyData = 0x54595643;   // "TYVC"，和输入法 tsf/Helper.h 的 kVoiceCopyData 一样

    [StructLayout(LayoutKind.Sequential)]
    private struct COPYDATASTRUCT { public UIntPtr dwData; public int cbData; public IntPtr lpData; }

    private static bool SendText(IntPtr hwnd, string text)
    {
        var mem = Marshal.StringToHGlobalUni(text);
        try
        {
            var cds = new COPYDATASTRUCT { dwData = (UIntPtr)VoiceCopyData, cbData = text.Length * 2, lpData = mem };
            return SendMessageTimeout(hwnd, WM_COPYDATA, IntPtr.Zero, ref cds, 2 /* SMTO_ABORTIFHUNG */, 500, out var r) != IntPtr.Zero && r == (IntPtr)1;
        }
        finally { Marshal.FreeHGlobal(mem); }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, int msg, IntPtr w, ref COPYDATASTRUCT l, int flags, int timeout, out IntPtr result);
}

/// 麦克风：16 kHz 单声道 16 位（winmm waveIn，Windows 自带，不用别的库）。录到的声音只在内存里
internal sealed class Mic : IDisposable
{
    private const int Rate = 16000, BufferMs = 50, Buffers = 8, MaxSeconds = 120;
    private const uint WAVE_MAPPER = 0xFFFFFFFF, WHDR_DONE = 1;
    private IntPtr handle;
    private readonly IntPtr[] headers = new IntPtr[Buffers];
    private readonly List<short> samples = new(Rate * 10);
    private readonly Thread pump;
    private volatile bool running = true;
    private readonly object gate = new();
    private static readonly int HdrSize = Marshal.SizeOf<WAVEHDR>();

    /// 最近 50 毫秒的音量（0～1，波浪用）
    public float Level { get; private set; }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEHDR { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext, reserved; }

    public static Mic Open() => new();

    /// 开始录音的时间（TickCount64）
    public long OpenedAt { get; private set; }

    private Mic()
    {
        var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = Rate, nAvgBytesPerSec = Rate * 2, nBlockAlign = 2, wBitsPerSample = 16 };
        int r = waveInOpen(out handle, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
        if (r != 0) throw new InvalidOperationException($"waveInOpen {r}");
        int bytes = Rate * 2 * BufferMs / 1000;
        for (int i = 0; i < Buffers; i++)
        {
            var hdr = new WAVEHDR { lpData = Marshal.AllocHGlobal(bytes), dwBufferLength = (uint)bytes };
            headers[i] = Marshal.AllocHGlobal(HdrSize);
            Marshal.StructureToPtr(hdr, headers[i], false);
            waveInPrepareHeader(handle, headers[i], HdrSize);
            waveInAddBuffer(handle, headers[i], HdrSize);
        }
        r = waveInStart(handle);
        if (r != 0) { Close(); throw new InvalidOperationException($"waveInStart {r}"); }
        OpenedAt = Environment.TickCount64;
        pump = new Thread(Pump) { IsBackground = true, Name = "voice-mic" };
        pump.Start();
    }

    private void Pump()
    {
        while (running)
        {
            Collect(true);
            Thread.Sleep(15);
        }
    }

    /// 收下录好的缓冲区；requeue = 再放回去接着录
    private void Collect(bool requeue)
    {
        lock (gate)
        {
            if (handle == IntPtr.Zero) return;
            foreach (var h in headers)
            {
                var hdr = Marshal.PtrToStructure<WAVEHDR>(h);
                if ((hdr.dwFlags & WHDR_DONE) == 0) continue;
                int n = (int)hdr.dwBytesRecorded / 2;
                double sum = 0;
                for (int i = 0; i < n; i++)
                {
                    short s = Marshal.ReadInt16(hdr.lpData, i * 2);
                    if (samples.Count < Rate * MaxSeconds) samples.Add(s);
                    sum += (double)s * s;
                }
                if (n > 0) Level = (float)Math.Min(1, Math.Sqrt(sum / n) / 6000);
                if (!requeue) continue;
                hdr.dwFlags &= ~WHDR_DONE;
                hdr.dwBytesRecorded = 0;
                Marshal.StructureToPtr(hdr, h, false);
                waveInAddBuffer(handle, h, HdrSize);
            }
        }
    }

    /// 停下，回录到的声音（-1～1）
    public float[] Stop()
    {
        running = false;
        lock (gate)
        {
            if (handle != IntPtr.Zero) waveInReset(handle);   // 没录满的缓冲区也标成录好了
        }
        Collect(false);
        Close();
        var pcm = new float[samples.Count];
        for (int i = 0; i < pcm.Length; i++) pcm[i] = samples[i] / 32768f;
        samples.Clear();
        return pcm;
    }

    private void Close()
    {
        lock (gate)
        {
            if (handle == IntPtr.Zero) return;
            waveInReset(handle);
            foreach (var h in headers)
            {
                if (h == IntPtr.Zero) continue;
                waveInUnprepareHeader(handle, h, HdrSize);
                var hdr = Marshal.PtrToStructure<WAVEHDR>(h);
                Marshal.FreeHGlobal(hdr.lpData);
                Marshal.FreeHGlobal(h);
            }
            Array.Clear(headers);
            waveInClose(handle);
            handle = IntPtr.Zero;
        }
    }

    public void Dispose()
    {
        running = false;
        Close();
        samples.Clear();
    }

    [DllImport("winmm.dll")] private static extern int waveInOpen(out IntPtr h, uint device, ref WAVEFORMATEX fmt, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern int waveInPrepareHeader(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInUnprepareHeader(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInAddBuffer(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveInStart(IntPtr h);
    [DllImport("winmm.dll")] private static extern int waveInReset(IntPtr h);
    [DllImport("winmm.dll")] private static extern int waveInClose(IntPtr h);
}
