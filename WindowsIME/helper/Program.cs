using System.IO.Pipes;
using System.Text;

namespace Typefly;

internal static class Program
{
    /// 界面线程：别的线程要动窗口时用 Ui.BeginInvoke / Ui.Invoke
    public static Control Ui { get; private set; } = null!;

    [STAThread]
    private static void Main(string[] args)
    {
#if BUBBLE_TEST
        if (args.Length == 2 && args[0].StartsWith("--"))
        {
            var dir = Directory.Exists(args[1]) ? args[1] : Path.GetDirectoryName(Path.GetFullPath(args[1]));
            Log.UseFileForTest(Path.Combine(dir ?? ".", "test-log.txt"));
        }
        // 只在测试版里：把提示卡片画成图片（核对 ✕ 的位置、反复更新时大小不变）
        if (args.Length == 2 && args[0] == "--render-bubble") { Bubble.RenderTest(args[1]); return; }
        if (args.Length == 2 && args[0] == "--uia-test") { DevTests.Uia(args[1]); return; }
        if (args.Length == 2 && args[0] == "--keys-test") { DevTests.Keys(args[1]); return; }
        if (args.Length == 2 && args[0] == "--online-check") { OnlineAsr.CheckTest(args[1]); return; }
        if (args.Length == 4 && args[0] == "--sapi-probe") { SysAsrProbe.Probe(args[1], args[2], args[3]); return; }
        if (args.Length == 4 && args[0] == "--mic-compare") { SysAsrProbe.MicCompare(args[1], args[2], args[3]); return; }
        if (args.Length == 2 && args[0] == "--upgrade-test") { DevTests.Upgrade(args[1]); return; }
        // 0.9.0：本机识别测速（录好的 wav，不用麦克风）：--asr-test 模型 结果文件 zh=a.wav ja=b.wav …
        if (args.Length >= 4 && args[0] == "--asr-test") { Asr.Test(args[1], args[2], args[3..]); return; }
        if (args.Length == 5 && args[0] == "--voice-words-test") { VoiceWords.Test(args[1], args[2], args[3], args[4]); return; }
        if (args.Length == 2 && args[0] == "--voice-keys-test") { Voice.KeysTest(args[1]); return; }
        if (args.Length == 2 && args[0] == "--render-voice") { ApplicationConfiguration.Initialize(); VoiceBar.Snapshot(args[1]); return; }
        if (args.Length == 2 && args[0] == "--settings-flicker-test") { ApplicationConfiguration.Initialize(); SettingsPanel.FlickerTest(args[1]); return; }
        if (args.Length == 2 && args[0] == "--render-settings-clean") { ApplicationConfiguration.Initialize(); SettingsPanel.NoAlertsForTest = true; SettingsPanel.Snapshot(args[1]); return; }
        if (args.Length == 2 && args[0] == "--capture-test") { ApplicationConfiguration.Initialize(); ScreenshotTest.CaptureOnce(args[1]); return; }
        if (args.Length == 2 && args[0] == "--download-test") { Asr.DownloadTest(args[1]); return; }
        if (args.Length == 2 && args[0] == "--voice-settings-test") { ApplicationConfiguration.Initialize(); SettingsPanel.VoiceTest(args[1]); return; }
        if (args.Length == 2 && args[0] == "--qr-test") { QrTest.Run(args[1]); return; }
        if (args.Length == 2 && args[0] == "--screenshot-selftest") { ApplicationConfiguration.Initialize(); ScreenshotTest.Run(args[1]); return; }
        if (args.Length == 2 && args[0] == "--render-settings") { ApplicationConfiguration.Initialize(); SettingsPanel.Snapshot(args[1]); return; }
#endif
        // 开发时的能力检查：用设置里接好的 ChatGPT 订阅试一次网页搜索，结果（状态、搜索次数、用量）写进文件就退出。不碰正在跑的后台程序
        if (args.Length == 2 && args[0] == "--probe-websearch") { Probe.WebSearch(args[1]); return; }
        // 开发用：0.8.6 回译（翻译后显示母语意思）用设置里的 AI 试 5 次，用时、用量写进文件就退出。不碰正在跑的后台程序
        if (args.Length == 2 && args[0] == "--probe-meaning") { Probe.Meaning(args[1]); return; }
        // 只有 --background（开机自动运行、输入法叫起来）时不出窗口；双击、开始菜单打开时显示设置
        bool settings = args.Contains("--settings") || !args.Contains("--background");
        // 0.8.15 一键修复重启：等旧的后台程序退出（它放开单实例的锁）再起来
        int waitAt = Array.IndexOf(args, "--wait-pid");
        if (waitAt >= 0 && waitAt + 1 < args.Length && int.TryParse(args[waitAt + 1], out var oldPid))
            try { System.Diagnostics.Process.GetProcessById(oldPid).WaitForExit(8000); } catch { }
        using var mutex = new Mutex(true, @"Local\Typefly.Helper", out bool first);
        if (!first)
        {
            // 已经在后台跑着：叫它打开设置
            if (settings) PipeClient.Send("settings");
            return;
        }
        ApplicationConfiguration.Initialize();
        Application.ThreadException += (_, e) => Log.Write($"界面出错：{e.Exception}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write($"出错：{e.ExceptionObject}");
        var host = new HostWindow();
        Ui = host;
        ClipboardWatcher.Start(host);
        SelectionWatcher.Start();
        Upgrades.RunAll("启动");   // 0.8.15 升级清理清单：钩子读键之前过一遍（老默认的 Ctrl+数字 换成 Alt+数字 等）
        Voice.Start();
        Screenshot.Register();   // 0.9.3 截图键（默认 Ctrl+Shift+A）
        SelectionKeys.Start();
        PipeServer.Start();
        Log.Write(waitAt >= 0 ? $"后台程序启动 {Tray.Version}（一键修复后重启）" : $"后台程序启动 {Tray.Version}");
        Health.Start();
        if (settings) host.BeginInvoke(() => SettingsPanel.ShowAt(null));
        else
        {
            // 开机自己起来的：过几秒（别拖慢开机）先把设置面板在屏幕外建好，点图标时马上出来
            var warm = new System.Windows.Forms.Timer { Interval = 5000 };
            warm.Tick += (_, _) => { warm.Stop(); warm.Dispose(); SettingsPanel.Prewarm(); };
            warm.Start();
        }
        Application.Run();
    }
}

/// 不显示的窗口：接剪贴板变化，给别的线程切回界面线程
internal sealed class HostWindow : Control
{
    public HostWindow() { CreateHandle(); }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == Native.WM_CLIPBOARDUPDATE) ClipboardWatcher.OnChanged();
        if (m.Msg == 0x0312) Screenshot.OnHotkey((int)m.WParam);   // WM_HOTKEY：截图键
        base.WndProc(ref m);
    }
}

/// 第二次启动时找已经在跑的那个
internal static class PipeClient
{
    public static string? Send(string message)
    {
        try
        {
            using var c = new NamedPipeClientStream(".", Native.PipeName, PipeDirection.InOut);
            c.Connect(2000);
            c.ReadMode = PipeTransmissionMode.Message;
            var bytes = Encoding.UTF8.GetBytes(message);
            c.Write(bytes, 0, bytes.Length);
            var buf = new byte[65536];
            int n = c.Read(buf, 0, buf.Length);
            return Encoding.UTF8.GetString(buf, 0, n);
        }
        catch { return null; }
    }
}
