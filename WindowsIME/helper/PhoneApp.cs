using System.Diagnostics;

namespace Typefly;

/// 0.9.4（和 Mac 1.0.80 一样）：电脑版免费，付费在 iPhone 版（用户 12-15）。设置顶上的小卡片、菜单「iPhone 版（App Store）…」都从这里打开 App Store。
/// 只是入口：不弹窗、不提醒，用户自己点才打开
internal static class PhoneApp
{
    /// ct=win-ime：App Store Connect 里能看到有多少人是从 Windows 版点过去的
    public const string Url = "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=win-ime&mt=8";

    public static void Open(string from)
    {
        Log.Write($"打开 iPhone 版 App Store 页（{from}）");
        try { Process.Start(new ProcessStartInfo(Url) { UseShellExecute = true }); } catch (Exception e) { Log.Write($"打不开浏览器（{e.GetType().Name}）"); }
    }

    private static QrCode? code;
    public static QrCode Code => code ??= QrCode.Encode(Url);
}

/// 0.9.5 设置面板左栏最下面的小卡片（原来在设置最上面占一整张卡）：二维码（iPhone 相机扫了就打开 App Store）、
/// 「手机上也能这样聊」、点「在 App Store 打开」。鼠标停在上面能看到完整说明
internal sealed class PhoneCard : Control
{
    private readonly Font title = Ui.Bold(9.5f), link = Ui.Small();
    private static readonly ToolTip tips = new() { InitialDelay = 300, ShowAlways = true };
    private Bitmap? qr;
    private Rectangle linkRect;

    public PhoneCard()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = Ui.Card;
        Cursor = Cursors.Hand;
        tips.SetToolTip(this, L.T("iPhone 版自由输入法 Typefly：在微信、WhatsApp、LINE 里用母语打字，直接发外文。"));
        Click += (_, _) => PhoneApp.Open("设置");
    }

    /// 二维码每格整数个像素（不糊）：96 dpi 下约 104 像素宽
    private Bitmap Qr()
    {
        int module = Math.Max(2, (int)Math.Round(this.Px(104) / (double)(PhoneApp.Code.Size + 8)));
        if (qr == null || qr.Width != (PhoneApp.Code.Size + 8) * module)
        {
            qr?.Dispose();
            qr = PhoneApp.Code.ToBitmap(module);
        }
        return qr;
    }

    public int Want(int width)
    {
        using var g = CreateGraphics();
        int th = TextRenderer.MeasureText(g, L.T("手机上也能这样聊"), title, new Size(width - this.Px(16), 0), TextFormatFlags.WordBreak).Height;
        return this.Px(10) + Qr().Height + this.Px(8) + th + this.Px(4) + link.Height + this.Px(12);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using (var page = new SolidBrush(Parent?.BackColor ?? Ui.Page)) g.FillRectangle(page, ClientRectangle);
        using (var path = Ui.Round(new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), this.Px(10)))
        using (var card = new SolidBrush(Ui.Card))
        using (var pen = new Pen(Ui.Separator))
        {
            g.FillPath(card, path);
            g.DrawPath(pen, path);
        }
        var img = Qr();
        int y = this.Px(10);
        g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor;
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.None;
        g.DrawImageUnscaled(img, (Width - img.Width) / 2, y);
        y += img.Height + this.Px(8);
        var tt = L.T("手机上也能这样聊");
        int th = TextRenderer.MeasureText(g, tt, title, new Size(Width - this.Px(16), 0), TextFormatFlags.WordBreak).Height;
        TextRenderer.DrawText(g, tt, title, new Rectangle(this.Px(8), y, Width - this.Px(16), th), Ui.Text,
                              TextFormatFlags.WordBreak | TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
        y += th + this.Px(4);
        linkRect = new Rectangle(0, y, Width, link.Height);
        TextRenderer.DrawText(g, L.T("在 App Store 打开"), link, linkRect, Ui.Accent, TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { qr?.Dispose(); title.Dispose(); link.Dispose(); }
        base.Dispose(disposing);
    }
}

#if BUBBLE_TEST
/// --qr-test <目录>：把 App Store 链接（自动挑掩码 + 8 种掩码各一张）和不同长度的字（版本 1～15）画成 PNG，
/// 期望内容写进 expected.tsv，回到 Mac 上解码对照
internal static class QrTest
{
    public static void Run(string dir)
    {
        Directory.CreateDirectory(dir);
        var rows = new List<string>();
        void Save(string name, string text, int mask = -1)
        {
            var q = QrCode.Encode(text, mask);
            using var b = q.ToBitmap(6);
            b.Save(Path.Combine(dir, name + ".png"), System.Drawing.Imaging.ImageFormat.Png);
            rows.Add($"{name}\tv{q.Version}\tm{q.Mask}\t{text}");
        }
        Save("url", PhoneApp.Url);
        for (int m = 0; m < 8; m++) Save($"url-mask{m}", PhoneApp.Url, m);
        var rnd = new Random(7);
        foreach (int len in new[] { 5, 20, 40, 70, 120, 200, 300, 420 })
        {
            var t = new string(Enumerable.Range(0, len).Select(_ => "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./?=&"[rnd.Next(68)]).ToArray());
            Save($"len{len}", t);
        }
        Save("chinese", "自由输入法 Typefly：用你的母语和外国人交流无障碍");
        File.WriteAllLines(Path.Combine(dir, "expected.tsv"), rows);
    }
}
#endif
