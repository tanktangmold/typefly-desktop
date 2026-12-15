using System.IO.Pipes;
using System.Text;

namespace Typefly;

/// 输入法 DLL 的请求：一条消息一个请求，字段用 \x1F 分开；回复 "ok\x1F…" 或 "err\x1F出错说明"
///   translate · 目标语言 · 中文          → 译文
///   polish · 风格 · 文字                → 润色后的文字（风格 w:xxx = 说话风格，润色键）
///   sticker · 语言 · 心情 · 光标位置      → 打开表情包
///   stickerkey · 键（1-9 left right enter tab esc close） → open / closed；面板已经关了 → gone
///   （translate、polish 多带一个字段 stream 时，先回几条 "part\x1F到目前为止的译文"，最后才是结果）
///   caret · 光标位置（l,t,r,b 屏幕像素） / active / inactive / settings / help / ping
internal static class PipeServer
{
    public const char Sep = '\x1F';

    public static void Start()
    {
        var t = new Thread(Loop) { IsBackground = true, Name = "pipe" };
        t.Start();
    }

    private static async void Loop()
    {
        bool first = true;
        while (true)
        {
            NamedPipeServerStream? server = null;
            try
            {
                var handle = Native.CreatePipe(first);
                first = false;
                server = new NamedPipeServerStream(PipeDirection.InOut, true, false, handle);
                await server.WaitForConnectionAsync();
                // 句柄是自己用 CreateNamedPipe 建的（为了设权限），.NET 不知道它是按消息读的：要明说，否则 IsMessageComplete 会抛错
                server.ReadMode = PipeTransmissionMode.Message;
                var s = server;
                server = null;
                _ = Task.Run(() => Serve(s));
            }
            catch (Exception e)
            {
                Log.Write($"管道出错：{e.Message}");
                server?.Dispose();
                await Task.Delay(1000);
            }
        }
    }

    private static async Task Serve(NamedPipeServerStream s)
    {
        using (s)
        {
            try
            {
                var request = await ReadMessage(s);
                var reply = await Handle(request.Split(Sep), new Parts(s));
                var bytes = Encoding.UTF8.GetBytes(reply);
                await s.WriteAsync(bytes);
                await s.FlushAsync();
                s.WaitForPipeDrain();
            }
            catch (Exception e) { Log.Write($"处理请求出错：{e.Message}"); }
        }
    }

    private static async Task<string> ReadMessage(NamedPipeServerStream s)
    {
        var ms = new MemoryStream();
        var buf = new byte[8192];
        do
        {
            int n = await s.ReadAsync(buf);
            if (n == 0) break;
            ms.Write(buf, 0, n);
        } while (!s.IsMessageComplete);
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    private static string Ok(string text = "") => "ok" + Sep + text.Replace(Sep, ' ');
    private static string Err(string text) => "err" + Sep + text.Replace(Sep, ' ');

    private static T OnUi<T>(Func<T> f) => (T)Program.Ui.Invoke(f)!;
    private static void OnUiAsync(Action a) => Program.Ui.BeginInvoke(a);

    /// 译文一边生成一边送回去：每条 "part\x1F到目前为止的全文"，最多每 0.1 秒一条；最后才回结果
    private sealed class Parts(NamedPipeServerStream pipe)
    {
        private readonly object gate = new();
        private long lastAt;
        private string last = "";
        private bool broken;

        public void Send(string textSoFar)
        {
            var text = textSoFar.TrimStart();
            if (text.Length == 0) return;
            lock (gate)
            {
                var now = Environment.TickCount64;
                if (broken || text == last || now - lastAt < 100) return;
                lastAt = now;
                last = text;
                try
                {
                    var bytes = Encoding.UTF8.GetBytes("part" + Sep + text.Replace(Sep, ' '));
                    pipe.Write(bytes);
                    pipe.Flush();
                }
                catch (Exception) { broken = true; }   // 输入法那边不等了：照常把整句译完
            }
        }
    }

    private static async Task<string> Handle(string[] f, Parts? parts = null)
    {
        string Arg(int i) => i < f.Length ? f[i] : "";
        try
        {
            switch (f[0])
            {
                case "ping":
                    return Ok();
                case "translate":
                {
                    var target = Language.Find(Arg(1)) ?? Language.All[0];
                    Action<string>? progress = Arg(3) == "stream" && parts != null ? parts.Send : null;
                    // 0.8.12（和 Mac 1.0.66 一样，Tab 翻译删了，回复并进 翻译键）：
                    // 15 分钟内选中 / 拷贝过对方的话 → 不管按的是哪种语言的键，都照对方的话写成回复（语言 = 按的键）；
                    // 再早一些（3 小时内）→ 照常翻译，对方的话当参考
                    if (ClipboardWatcher.FreshPartnerText is { } fresh)
                        return Ok(await Translator.CustomerReplyAsync(Arg(2), target, fresh, default, progress));
                    return Ok(await Translator.TranslateAsync(Arg(2), target, ClipboardWatcher.RecentPartnerText, default, progress));
                }
                case "meaningcard":
                {
                    // 0.8.6 翻译后显示母语意思；0.8.8 起由这里显示（和选中翻译的小框同一张卡片）。
                    // 参数：第几次、光标位置、母语、译文、译文的语言。不等它译完就回（输入法不等）。字不写日志
                    int seq = int.TryParse(Arg(1), out var n) ? n : 0;
                    var at = Caret.Parse(Arg(2)) ?? Caret.Last;
                    var native = Language.Find(Arg(3)) ?? Language.All[0];
                    _ = MeaningCard.RunAsync(seq, at, native, Arg(4), Language.Find(Arg(5)));
                    return Ok();
                }
                case "cardhide":
                    MeaningCard.Hide(int.TryParse(Arg(1), out var hideSeq) ? hideSeq : int.MaxValue);
                    return Ok();
                case "polish":
                {
                    Action<string>? progress = Arg(3) == "stream" && parts != null ? parts.Send : null;
                    // 润色键发「w:风格」= 按说话风格润色（设置里选的）。0.8.2 起只有这一种（⇧Tab 的七种风格选单删了）
                    var id = Arg(1).StartsWith("w:") ? Arg(1)[2..] : Arg(1);
                    var ws = WritingStyle.Find(id) is { } found && (found != WritingStyle.Mine || ImePrefs.MyStyleSamples.Count > 0) ? found : ImePrefs.Writing;
                    return Ok(await Translator.PolishAsync(Arg(2), ws, ClipboardWatcher.RecentPartnerText, default, progress));
                }
                case "sticker":
                {
                    var lang = Language.Find(Arg(1)) ?? Language.All[0];
                    var rect = Caret.Parse(Arg(3)) ?? Caret.Last;
                    OnUiAsync(() => StickerController.Shared.Open(Arg(2), lang, rect));
                    return Ok();
                }
                case "stickerkey":
                    // 面板已经被鼠标点掉了：回 gone，输入法照常处理这个键
                    return Ok(OnUi(() => StickerController.Shared.IsOpen || Arg(1) == "close"
                        ? StickerController.Shared.HandleKey(Arg(1)) : "gone"));
                case "caret":
                    if (Caret.Parse(Arg(1)) is { } r) Caret.Update(r);
                    Translator.Warm(); // 在打字了：先把到 AI 的连接连上
                    return Ok();
                case "dctrlclaim":
                    // 选中了字时双击 Ctrl：输入法接手翻译，告诉向导别打开（输入法自己在商店程序里设的向导看不到）
                    try
                    {
                        using var ev = new EventWaitHandle(false, EventResetMode.ManualReset, @"Local\Typefly.DoubleCtrl.Claimed");
                        ev.Set();
                    }
                    catch (Exception e) { Log.Write($"双击 Ctrl 接手的信号设不了：{e.Message}"); }
                    return Ok();
                case "active":
                    Caret.SetActive(true);
                    Translator.Warm();
                    if (Arg(1) is { Length: > 0 } imeVersion) Health.ImeKey(imeVersion);   // 0.8.15：打字时报的，带输入法版本
                    return Ok();
                case "selin":
                    // 输入框里选中了字（自己正在打的）：选中回复不把它当成对方的话
                    SelectionWatcher.SelectedInField();
                    return Ok();
                case "inactive":
                    // 换了别的输入法（DLL 只在 Deactivate 时发，切窗口不发）。和别的程序的 active 可能前后颠倒：刚 active 过就不算
                    if (DateTime.Now - Caret.ActiveAt > TimeSpan.FromMilliseconds(500)) Caret.SetActive(false);
                    return Ok();
                case "settings":
                {
                    // settings · 鼠标位置（x,y，点任务栏图标时带上）· toggle（再点一下图标就收起）
                    var p = Arg(1).Split(',');
                    Point? at = p.Length == 2 && int.TryParse(p[0], out var x) && int.TryParse(p[1], out var y) ? new Point(x, y) : null;
                    long clickAt = long.TryParse(Arg(3), out var c) ? c : 0;   // 0.7.6：输入法收到点击的时间，量慢在哪
                    if (Arg(2) == "toggle") OnUiAsync(() => SettingsPanel.ToggleAt(at, clickAt));
                    else OnUiAsync(() => SettingsPanel.ShowAt(at, clickAt));
                }
                    return Ok();
                case "menu":
                {
                    // 0.9.6 右键任务栏「中」的菜单：截图 / 语音输入… / iPhone 版
                    var p = Arg(2).Split(',');
                    Point? at = p.Length == 2 && int.TryParse(p[0], out var x) && int.TryParse(p[1], out var y) ? new Point(x, y) : null;
                    switch (Arg(1))
                    {
                        case "shot": OnUiAsync(async () => { Log.Write("截图：右键菜单"); await Task.Delay(250); Screenshot.Start(); }); break;
                        case "voice": OnUiAsync(() => SettingsPanel.ShowPageAt(at, "voice")); break;
                        case "iphone": OnUiAsync(() => PhoneApp.Open("右键菜单")); break;
                    }
                }
                    return Ok();
                case "langmenu":
                {
                    // 0.8.3：点任务栏的「中 / 英」：弹出输入语言菜单（换语言、设置…），和 Mac 菜单栏一样
                    var p = Arg(1).Split(',');
                    Point? at = p.Length == 2 && int.TryParse(p[0], out var x) && int.TryParse(p[1], out var y) ? new Point(x, y) : null;
                    OnUiAsync(() => LanguageMenu.ToggleAt(at));
                }
                    return Ok();
                case "panelshot":
                    OnUiAsync(() => SettingsPanel.Snapshot(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "typefly-panel.png")));
                    return Ok();
                case "help":
                    OnUiAsync(Help.Show);
                    return Ok();
                case "look":
                    // 扩展（屏幕向导）借输入法的 AI 服务：带截图问一次
                    return Ok(await Extensions.LookAsync(Arg(1)));
                case "guide":
                    OnUiAsync(Extensions.OpenGuide);
                    return Ok();
                default:
                    return Err("unknown request");
            }
        }
        catch (TranslateException e) { return Err(e.Message); }
        catch (OperationCanceledException) { return Err(L.T("已取消")); }
        catch (Exception e)
        {
            Log.Write($"出错：{e}");
            return Err(L.F("出错了：{0}", e.Message));
        }
    }
}

/// 输入法最近报来的光标位置，和输入法是不是正在用
internal static class Caret
{
    public static Rectangle Last { get; private set; } = Rectangle.Empty;
    private static bool active;
    private static DateTime activeAt = DateTime.MinValue;
    public static DateTime ActiveAt => activeAt;

    /// 输入法正在用（拷贝外文时才显示意思）
    public static bool ImeActive => active && DateTime.Now - activeAt < TimeSpan.FromHours(8);

    public static void Update(Rectangle r)
    {
        Last = r;
        SetActive(true);
    }

    public static void SetActive(bool on)
    {
        active = on;
        if (on) activeAt = DateTime.Now;
    }

    public static Rectangle? Parse(string s)
    {
        var p = s.Split(',');
        if (p.Length != 4 || !p.All(x => int.TryParse(x, out _))) return null;
        int l = int.Parse(p[0]), t = int.Parse(p[1]), r = int.Parse(p[2]), b = int.Parse(p[3]);
        if (l == 0 && t == 0 && r == 0 && b == 0) return null;
        return Rectangle.FromLTRB(l, t, Math.Max(r, l + 1), Math.Max(b, t + 1));
    }

    /// 没有光标位置时：鼠标那里
    public static Rectangle OrMouse(Rectangle r) =>
        r.IsEmpty ? new Rectangle(Cursor.Position, new Size(1, 20)) : r;
}
