namespace Typefly;

/// 表情包（和 MacIME/Sources/StickerController.swift 一致）：打一句心情，按 ` 键 → 光标旁出一排表情包（4 张静态 + 6 张动图），
/// 按数字或点一下就拷贝，按 Ctrl+V 发出去。字和 emoji 由 AI 出（Translator.StickerIdeasAsync），图在本机画（StickerRenderer）。
/// Tab 换一批；「AI 画一张」：有 OpenAI Key 用画图接口，没有就让文字模型写 SVG 在本机画。
/// 全部在界面线程上调用；画图在后台线程排队。
internal sealed class StickerController
{
    public static StickerController Shared { get; } = new();

    private sealed class Item
    {
        public required Bitmap[] Frames { get; init; }
        public required int[] DelaysMs { get; init; }
        public byte[]? Png { get; init; }          // 静态表情；动图时是第一帧
        public byte[]? Gif { get; init; }
        public bool ByAI { get; init; }
        public void Dispose() { foreach (var f in Frames) f.Dispose(); }
    }

    private StickerPanel? panel;
    public bool IsOpen { get; private set; }
    private readonly List<Item> items = new();
    private int highlight;
    private string mood = "";
    private Language target = Language.All[0];
    private StickerSet? set;
    private int round;
    private int sketches;
    private Rectangle caret;
    private CancellationTokenSource? work, motionWork, drawWork;
    private string? status;
    private bool isError;
    private bool drawing;
    private int session;      // 每次打开、关闭 +1：关掉以后回来的结果不要
    private int generation;   // 每换一批 +1

    // MARK: 打开、关闭

    public void Open(string mood, Language target, Rectangle caret)
    {
        if (IsOpen) Close();
        this.mood = mood;
        this.target = target;
        this.caret = caret;
        session++;
        IsOpen = true;
        _ = MakeAsync();
    }

    public void Close()
    {
        work?.Cancel();
        motionWork?.Cancel();
        drawWork?.Cancel();
        drawing = false;
        session++;
        generation++;
        IsOpen = false;
        panel?.HideNow();
        ClearItems();
        set = null;
    }

    private void ClearItems()
    {
        foreach (var it in items) it.Dispose();
        items.Clear();
    }

    /// 换一批（第一次也走这里）：先出 4 张静态，后台再一张张画 6 张动图
    private async Task MakeAsync()
    {
        work?.Cancel();
        motionWork?.Cancel();
        ClearItems();
        highlight = 0;
        status = L.F("正在做{0}表情包：「{1}」…", target.Label, mood);
        isError = false;
        Refresh();
        var gen = ++generation;
        var cts = work = new CancellationTokenSource();
        var lang = target.Code;
        try
        {
            var s = await Translator.StickerIdeasAsync(mood, target, cts.Token);
            if (gen != generation || !IsOpen) return;
            set = s;
            round++;
            int shift = round;
            var made = await Task.Run(() => RenderTemplates(s, shift, lang), cts.Token);
            if (gen != generation || !IsOpen)
            {
                foreach (var m in made) m.Dispose();
                return;
            }
            items.AddRange(made);
            status = null;
            Refresh();
            _ = RenderMotionsAsync(s, gen, lang);
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested) { }
        catch (Exception e)
        {
            if (gen != generation || !IsOpen) return;
            status = Message(e);
            isError = true;
            Refresh();
        }
    }

    private static List<Item> RenderTemplates(StickerSet s, int shift, string lang)
    {
        var styles = Translator.StickerStyles;
        var outp = new List<Item>();
        for (int i = 0; i < s.Ideas.Count; i++)
        {
            var idea = s.Ideas[i];
            var made = StickerRenderer.Render(idea, idea.Style ?? styles[(i + shift) % styles.Length], idea.Color ?? (i + shift), lang);
            outp.Add(new Item { Frames = new[] { made.Preview }, DelaysMs = new[] { 0 }, Png = made.Png });
        }
        return outp;
    }

    /// 静态的出来以后，后台一张张画 6 张动图，画好一张加一张
    private async Task RenderMotionsAsync(StickerSet s, int gen, string lang)
    {
        var ideas = s.Ideas;
        if (ideas.Count == 0) return;
        var cts = motionWork = new CancellationTokenSource();
        int r = round;
        try
        {
            for (int i = 0; i < StickerRenderer.Motions.Length; i++)
            {
                var idea = ideas[(i + r) % ideas.Count];
                int color = (idea.Color ?? 0) + i + 1;
                int motion = i;
                var made = await Task.Run(() => StickerRenderer.RenderAnimated(idea, motion, color, lang), cts.Token);
                if (gen != generation || !IsOpen || !ReferenceEquals(set, s))
                {
                    made?.Dispose();
                    return;
                }
                if (made == null) continue;
                items.Add(new Item { Frames = made.Frames, DelaysMs = made.DelaysMs, Png = made.FirstPng, Gif = made.Gif });
                Refresh();
            }
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested) { }
        catch (Exception e) { Log.Write($"表情包动图出错：{e.GetType().Name}"); }
    }

    /// AI 画一张：有 OpenAI Key 用画图接口，没有就让文字模型写 SVG 代码在本机画
    private async void DrawWithAI()
    {
        if (set == null || drawing || !IsOpen) return;
        if (!AppSettings.Shared.AIConfigured && !StickerAI.CanDraw)
        {
            status = L.T("AI 画图要先接上 AI 服务：右键任务栏的「中」› 设置");
            isError = true;
            Refresh();
            return;
        }
        drawing = true;
        status = L.T("AI 正在画…");
        isError = false;
        Refresh();
        var s = set;
        var idea = s.Ideas.Count == 0 ? null : s.Ideas[sketches % s.Ideas.Count];
        int pick = sketches;
        sketches++;
        var m = mood;
        var lang = target.Code;
        int sess = session;
        var cts = drawWork = new CancellationTokenSource();
        try
        {
            StickerRenderer.Static made;
            if (StickerAI.CanDraw)
            {
                var png = await StickerAI.DrawAsync(s.Scene, idea?.Caption ?? m, cts.Token);
                made = await Task.Run(() => StickerRenderer.FromImage(png), cts.Token);
            }
            else
            {
                var svg = await Translator.StickerSvgAsync(s.Scene, m, cts.Token);
                made = await Task.Run(() =>
                {
                    var sketch = SvgDrawing.Parse(svg) ?? throw new TranslateException(L.T("接口返回内容无法解析"));
                    return StickerRenderer.RenderSketch(sketch, idea?.Caption ?? "", idea?.Color ?? pick, lang);
                }, cts.Token);
            }
            if (sess != session || !IsOpen)
            {
                made.Preview.Dispose();
                return;
            }
            items.Insert(0, new Item { Frames = new[] { made.Preview }, DelaysMs = new[] { 0 }, Png = made.Png, ByAI = true });
            highlight = 0;
            status = null;
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested) { if (sess != session) return; status = null; }
        catch (Exception e)
        {
            if (sess != session) return;
            status = Message(e);
            isError = true;
        }
        drawing = false;
        Refresh();
    }

    // MARK: 按键（表情包开着时，输入法把键转给这里）

    /// key：1–9（还认 0）、left、right、up、down、enter、space、tab、shift+tab、esc、close。
    /// 返回 open / closed；别的键：关掉表情包，返回 closed
    public string HandleKey(string key)
    {
        if (!IsOpen) return "closed";
        switch (key.Trim().ToLowerInvariant())
        {
            case "esc":
            case "close":
                Close();
                return "closed";
            case "left": Move(-1); break;
            case "right": Move(1); break;
            case "up": Move(-5); break;
            case "down": Move(5); break;
            case "enter":
            case "space":
                Copy(highlight);
                break;
            case "tab":
                _ = MakeAsync();   // 换一批
                break;
            case "shift+tab":
            case "shifttab":
            case "backtab":
                DrawWithAI();
                break;
            case var k when k.Length == 1 && k[0] >= '0' && k[0] <= '9':
                int d = k[0] - '0';
                Copy(d == 0 ? 9 : d - 1);
                break;
            default:
                Close();
                return "closed";
        }
        return IsOpen ? "open" : "closed";
    }

    private void Move(int step)
    {
        if (items.Count == 0) return;
        highlight = Math.Clamp(highlight + step, 0, items.Count - 1);
        Refresh();
    }

    private void Copy(int index)
    {
        if (!IsOpen || index < 0 || index >= items.Count) return;
        var item = items[index];
        bool ok;
        try
        {
            // 动图：文件（GIF）优先；静态：PNG + 位图 + 文件
            ok = item.Gif != null && item.Png != null ? StickerClipboard.CopyAnimated(item.Gif, item.Png)
                : item.Png != null && StickerClipboard.CopyStatic(item.Png);
        }
        catch (Exception e)
        {
            Log.Write($"表情包拷贝出错：{e.GetType().Name}");
            ok = false;
        }
        if (!ok)
        {
            status = L.T("拷贝失败：剪贴板被别的程序占用，请再试一次");
            isError = true;
            Refresh();
            return;
        }
        ClipboardWatcher.IgnoreCurrentChange();
        var at = caret;
        Close();
        Bubble.Show(L.T("表情已拷贝"), L.T("按 Ctrl + V 粘贴，再按回车发出去"), at, 3);
    }

    private void Refresh()
    {
        if (!IsOpen) return;
        var hint = items.Count == 0 ? L.T("Esc 关闭") : L.T("1–9 或点一下拷贝 · ←→ 选 · Tab 换一批 · Esc 关闭");
        panel ??= new StickerPanel();
        panel.Present(items.Select(i => new StickerPanel.Cell(i.Frames, i.DelaysMs)).ToList(), highlight,
            L.F("「{0}」→ {1}表情包", mood, target.Label), status, isError, hint,
            canDraw: set != null && !drawing, caret, Copy, DrawWithAI);
    }

    /// 出错时在面板里显示的话（不记用户的字）
    private static string Message(Exception e) => e switch
    {
        TranslateException t => t.Message,
        HttpRequestException => L.T("连不上 AI 服务，请检查网络"),
        TaskCanceledException => L.T("连接超时，请检查网络"),
        _ => LogAndGeneric(e),
    };

    private static string LogAndGeneric(Exception e)
    {
        Log.Write($"表情包出错：{e.GetType().Name}");
        return L.F("出错了：{0}", e.Message);
    }
}
