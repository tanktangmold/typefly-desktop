#if BUBBLE_TEST
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;

namespace Typefly;

/// 0.9.3 截图的后台自测（--screenshot-selftest）：用一张假的「屏幕」（画好的窗口和中英日文字），
/// 模拟鼠标、每个工具、撤销、合成、马赛克、认字、保存、钉住、工具条位置。不截真屏幕、不显示窗口、不调 AI
internal static class ScreenshotTest
{
    /// --capture-test <结果文件>：用户点了「接受」后在用户自己的会话里拍一次屏（和按快捷键同一个函数），
    /// 只写大小、用时、亮的像素占多少，不存图、不显示、不认字
    public static void CaptureOnce(string outFile)
    {
        var vs = SystemInformation.VirtualScreen;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        string line;
        try
        {
            using var bmp = Screenshot.Capture(vs);
            long ms = sw.ElapsedMilliseconds;
            int lit = 0, n = 0;
            for (int y = 0; y < bmp.Height; y += 37) for (int x = 0; x < bmp.Width; x += 37) { var c = bmp.GetPixel(x, y); n++; if (c.R + c.G + c.B > 30) lit++; }
            line = $"{(lit * 10 > n ? "PASS" : "FAIL")} capture {bmp.Width}x{bmp.Height} (screen {vs}) {ms} ms, non-black {lit * 100 / Math.Max(1, n)}%";
        }
        catch (Exception e) { line = $"FAIL {e.GetType().Name}: {Screenshot.CaptureError(e)}"; }
        File.WriteAllText(outFile, line + Environment.NewLine);
    }

    public static void Run(string outDir)
    {
        Directory.CreateDirectory(outDir);
        var log = new System.Text.StringBuilder();
        int pass = 0, fail = 0;
        void Check(string name, bool ok, string detail = "")
        {
            if (ok) pass++; else fail++;
            log.AppendLine($"{(ok ? "PASS" : "FAIL")} {name}{(detail.Length > 0 ? "  · " + detail : "")}");
        }
        const string testKey = @"Software\TypeflyTestShot";
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        ImePrefs.UseKeyForTest(testKey);
        using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(testKey))
            k.SetValue("InputModes", "hans,ja,en");

        // 1. 截图键：默认、和翻译键 / 润色键互相查重
        // 0.9.8：按快捷键时用的就是这个拍屏函数（以前测试只用假屏幕，没测到它每次都报参数无效）。
        // 后台会话里没有桌面，拍不了是对的，但必须是「拍不了」的系统错误、能说清原因，不能是参数错
        {
            string how;
            try { using var real = Screenshot.Capture(SystemInformation.VirtualScreen); how = $"ok {real.Width}x{real.Height}"; }
            catch (Exception e) { how = $"{e.GetType().Name}: {Screenshot.CaptureError(e)}"; }
            Check("真拍屏函数：拍到了，或是系统说拍不了（不是参数错）", how.StartsWith("ok") || how.StartsWith("Win32Exception"), how);
        }
        Check("默认截图键 Ctrl+Shift+A", ImePrefs.ScreenshotKey == (3, 'A'), ImePrefs.HotkeyText(ImePrefs.ScreenshotKey));
        var ja = ImePrefs.LangKeyList().FirstOrDefault(x => x.Tag == "ja");
        ImePrefs.SetLangKey("ja", (3, 'A'));
        Check("翻译键改成 Ctrl+Shift+A → 截图键让出来", ImePrefs.ScreenshotKey.Vk == 0 && ImePrefs.LangKeyList().Any(x => x.Tag == "ja" && x.Key == (3, 'A')));
        ImePrefs.SetScreenshotKey((3, 'A'));
        Check("截图键改回 Ctrl+Shift+A → 那个翻译键让出来", ImePrefs.ScreenshotKey == (3, 'A') && !ImePrefs.LangKeyList().Any(x => x.Key == (3, 'A')));
        var polish = ImePrefs.Hotkeys[9];
        if (polish.Vk != 0)
        {
            ImePrefs.SetScreenshotKey(polish);
            Check("截图键设成润色键 → 润色键让出来", ImePrefs.ScreenshotKey == polish && ImePrefs.Hotkeys[9].Vk == 0, ImePrefs.HotkeyText(polish));
        }
        ImePrefs.SetScreenshotKey((0, 0));
        Check("截图键可以不用（0:0）", ImePrefs.ScreenshotKey.Vk == 0);
        ImePrefs.ResetKeys();
        Check("恢复默认键 → 截图键回到 Ctrl+Shift+A", ImePrefs.ScreenshotKey == (3, 'A'));

        // 2. 假屏幕：1600×900，三个「窗口」，里面写中、英、日文
        var screen = new Rectangle(0, 0, 1600, 900);
        var winA = new Rectangle(60, 60, 620, 300);     // 中文
        var winB = new Rectangle(760, 80, 700, 260);    // English
        var winC = new Rectangle(200, 460, 760, 300);   // 日本語
        Bitmap Fake()
        {
            var b = new Bitmap(screen.Width, screen.Height, PixelFormat.Format32bppPArgb);
            using var g = Graphics.FromImage(b);
            using (var bg = new LinearGradientBrush(screen, Color.FromArgb(40, 90, 140), Color.FromArgb(120, 160, 200), 45f)) g.FillRectangle(bg, screen);
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            void Win(Rectangle r, string font, string text)
            {
                g.FillRectangle(Brushes.White, r);
                g.FillRectangle(new SolidBrush(Color.FromArgb(235, 235, 235)), r.X, r.Y, r.Width, 34);
                using var f = new Font(font, 30, GraphicsUnit.Pixel);
                g.DrawString(text, f, Brushes.Black, new RectangleF(r.X + 24, r.Y + 60, r.Width - 48, r.Height - 70));
            }
            Win(winA, "Microsoft YaHei", "今天下午三点开会\n请准时参加");
            Win(winB, "Segoe UI", "The meeting starts at three\nPlease be on time");
            Win(winC, "Yu Gothic UI", "明日の会議は十時からです\nよろしくお願いします");
            return b;
        }
        using (var f0 = Fake()) f0.Save(Path.Combine(outDir, "00-fake-screen.png"), ImageFormat.Png);
        var windows = new List<Rectangle> { winA, winB, winC, screen };

        ScreenshotForm NewForm()
        {
            var f = new ScreenshotForm(Fake(), screen, windows, IntPtr.Zero) { TestScreen = screen };
            f.SetScaleForTest(1);
            return f;
        }
        void Render(ScreenshotForm f, string name)
        {
            using var b = new Bitmap(screen.Width, screen.Height);
            using (var g = Graphics.FromImage(b)) f.RenderForTest(g);
            b.Save(Path.Combine(outDir, name), ImageFormat.Png);
        }
        void Click(ScreenshotForm f, Point p) { f.Down(p, MouseButtons.Left); f.Up(p); }
        void DragOn(ScreenshotForm f, Point a, Point b, int steps = 8)
        {
            f.Down(a, MouseButtons.Left);
            for (int i = 1; i <= steps; i++) f.MoveTo(new Point(a.X + (b.X - a.X) * i / steps, a.Y + (b.Y - a.Y) * i / steps), true);
            f.Up(b);
        }

        // 3. 鼠标：停在窗口上框出它，点一下选它；右键（没画东西）重选；拖一块
        var form = NewForm();
        form.MoveTo(new Point(300, 200), false);
        Check("鼠标停在窗口上框出这个窗口", form.Hover == winA, form.Hover.ToString());
        Render(form, "01-hover.png");
        form.MoveTo(new Point(1500, 850), false);
        Check("停在桌面上框出整块屏幕", form.Hover == screen);
        form.MoveTo(new Point(300, 200), false);
        Click(form, new Point(300, 200));
        Check("点一下选中这个窗口", !form.Choosing && form.Selection == winA, form.Selection.ToString());
        form.Down(new Point(300, 200), MouseButtons.Right);
        Check("没画东西时右键 = 重新选", form.Choosing && form.Selection.IsEmpty);
        DragOn(form, new Point(700, 60), new Point(1500, 380));
        Check("拖出一块", !form.Choosing && form.Selection == Rectangle.FromLTRB(700, 60, 1501, 381), form.Selection.ToString());
        // 拉右下角拉手
        var sel0 = form.Selection;
        DragOn(form, new Point(sel0.Right, sel0.Bottom), new Point(sel0.Right - 100, sel0.Bottom - 40));
        Check("拉右下角调小", form.Selection.Width == sel0.Width - 100 && form.Selection.Height == sel0.Height - 40, form.Selection.ToString());
        // 中间拖动 = 移动
        var sel1 = form.Selection;
        DragOn(form, new Point(sel1.X + 50, sel1.Y + 50), new Point(sel1.X + 20, sel1.Y + 70));
        Check("拖中间移动选区", form.Selection.Size == sel1.Size && form.Selection.X == sel1.X - 30 && form.Selection.Y == sel1.Y + 20, form.Selection.ToString());
        form.Dispose();

        // 4. 每个工具画一笔，存一张图
        form = NewForm();
        Click(form, new Point(300, 200));   // 选中文窗口
        var s = form.Selection;
        int marks = 0;
        void Tool(ScreenshotForm.Item it, string name, Action draw)
        {
            form.Perform(it);
            draw();
            bool added = form.MarkCount == marks + 1;
            marks = form.MarkCount;
            Check($"工具：{name}", added, $"{form.MarkCount} 处标注");
            using var img = form.Compose();
            img.Save(Path.Combine(outDir, $"tool-{(int)it}-{name}.png"), ImageFormat.Png);
        }
        Tool(ScreenshotForm.Item.Rect, "矩形", () => DragOn(form, new Point(s.X + 20, s.Y + 50), new Point(s.X + 300, s.Y + 120)));
        Tool(ScreenshotForm.Item.Oval, "椭圆", () => DragOn(form, new Point(s.X + 320, s.Y + 50), new Point(s.X + 580, s.Y + 140)));
        Tool(ScreenshotForm.Item.Arrow, "箭头", () => DragOn(form, new Point(s.X + 500, s.Y + 260), new Point(s.X + 330, s.Y + 160)));
        Tool(ScreenshotForm.Item.Pen, "画笔", () => DragOn(form, new Point(s.X + 40, s.Y + 250), new Point(s.X + 260, s.Y + 280), 20));
        Tool(ScreenshotForm.Item.Text, "文字", () =>
        {
            form.Down(new Point(s.X + 60, s.Y + 200), MouseButtons.Left);
            form.TextInput!.Text = "看这里 Look";
            form.EndText(true);
        });
        // 文字框 Esc 丢掉
        form.Down(new Point(s.X + 300, s.Y + 220), MouseButtons.Left);
        form.TextInput!.Text = "不要";
        form.EndText(false);
        Check("文字 Esc = 不留", form.MarkCount == marks);
        Tool(ScreenshotForm.Item.Mosaic, "马赛克", () => DragOn(form, new Point(s.X + 30, s.Y + 140), new Point(s.X + 560, s.Y + 140), 20));
        Check("工具再点一下 = 收起", ((Func<bool>)(() => { form.Perform(ScreenshotForm.Item.Mosaic); return form.CurrentTool == ShotTool.None; }))());
        Render(form, "02-all-tools-overlay.png");
        using (var all = form.Compose())
        {
            Check("合成图 = 选区原分辨率", all.Size == s.Size, $"{all.Width}×{all.Height}");
            all.Save(Path.Combine(outDir, "03-all-tools.png"), ImageFormat.Png);
        }
        // 撤销
        form.Undo();
        Check("撤销去掉最后一笔", form.MarkCount == marks - 1);
        form.Key(Keys.Control | Keys.Z);
        Check("Ctrl+Z 也能撤销", form.MarkCount == marks - 2);
        form.Dispose();

        // 5. 认字（Windows 自带）：中、英、日；马赛克盖住的字认不出
        try
        {
            var avail = Ocr.Available();
            log.AppendLine("这台电脑能认的语言：" + string.Join(", ", avail));
            using var fake = Fake();
            string Read(Rectangle r, params string[] modes)
            {
                using var part = fake.Clone(r, PixelFormat.Format32bppArgb);
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var t = Ocr.Recognize(part, modes);
                log.AppendLine($"  认字 {r.Width}×{r.Height} [{string.Join(",", modes)}] {sw.ElapsedMilliseconds} ms：{t.Replace("\n", " / ")}");
                return t;
            }
            var zh = Read(winA, "hans", "ja", "en");
            Check("认中文", zh.Contains("下午三点开会") && zh.Contains("准时"), zh.Replace("\n", " / "));
            var en = Read(winB, "hans", "ja", "en");
            Check("认英文", en.Contains("meeting starts at three", StringComparison.OrdinalIgnoreCase), en.Replace("\n", " / "));
            var jp = Read(winC, "hans", "ja", "en");
            Check("认日文（有假名）", jp.Contains("会議") && (jp.Contains("お願い") || jp.Contains("からです")), jp.Replace("\n", " / "));
            Check("中日文字之间没有多余空格", !zh.Contains("下 午") && !jp.Contains("会 議"));
            // 马赛克
            form = NewForm();
            Click(form, new Point(300, 200));
            s = form.Selection;
            form.Perform(ScreenshotForm.Item.Mosaic);
            form.Down(new Point(s.X + 20, s.Y + 80), MouseButtons.Left);
            for (int y = s.Y + 80; y < s.Bottom - 10; y += 15)
                for (int x = s.X + 20; x < s.Right - 20; x += 40) form.MoveTo(new Point(x, y), true);
            form.Up(new Point(s.Right - 20, s.Bottom - 10));
            using (var mosaic = form.Compose())
            {
                mosaic.Save(Path.Combine(outDir, "04-mosaic-text.png"), ImageFormat.Png);
                var t = Ocr.Recognize(mosaic, new[] { "hans" });
                Check("马赛克盖住的字认不出来", !t.Contains("开会") && !t.Contains("准时"), t.Replace("\n", " / "));
            }
            // 认字面板（不调 AI）
            var task = form.ExtractText(false);
            var until = Environment.TickCount64 + 20000;
            while (!task.IsCompleted && Environment.TickCount64 < until) { Application.DoEvents(); Thread.Sleep(10); }
            Check("提取文字面板出来了", form.Panel != null && form.Panel.Title == L.T("提取文字"), form.Panel?.Title + " · " + form.Panel?.Body.Replace("\n", " / "));
            form.Dispose();
            // 没选马赛克的整窗：面板里是认出的字
            form = NewForm();
            Click(form, new Point(1000, 200));
            task = form.ExtractText(false);
            until = Environment.TickCount64 + 20000;
            while (!task.IsCompleted && Environment.TickCount64 < until) { Application.DoEvents(); Thread.Sleep(10); }
            Check("面板里是认出的英文", form.Panel?.Body.Contains("meeting", StringComparison.OrdinalIgnoreCase) == true, form.Panel?.Body.Replace("\n", " / ") ?? "");
            Check("面板放在选区旁边、不出屏幕", form.Panel != null && screen.Contains(form.Panel.Bounds) && !form.Panel.Bounds.IntersectsWith(form.Selection), form.Panel?.Bounds.ToString() ?? "");
            Render(form, "05-ocr-panel-overlay.png");
            using (var panelPic = new Bitmap(form.Panel!.Width, form.Panel.Height)) { form.Panel.DrawToBitmap(panelPic, new Rectangle(Point.Empty, panelPic.Size)); panelPic.Save(Path.Combine(outDir, "06-ocr-panel.png"), ImageFormat.Png); }
            form.Dispose();
        }
        catch (Exception e) { Check("认字", false, e.GetType().Name + " " + e.Message); }

        // 6. 工具条位置：下面靠右；贴底放上面；整屏放里面
        form = NewForm();
        DragOn(form, new Point(400, 200), new Point(900, 500));
        var bar = form.BarRect();
        Check("工具条在选区下面、右边对齐", bar.Top > form.Selection.Bottom && bar.Right == form.Selection.Right, bar.ToString());
        form.Down(new Point(100, 100), MouseButtons.Right);   // 重选
        DragOn(form, new Point(400, 500), new Point(900, 880));
        bar = form.BarRect();
        Check("贴着屏幕底：工具条放上面", bar.Bottom < form.Selection.Top, bar.ToString());
        form.Down(new Point(100, 100), MouseButtons.Right);
        Click(form, new Point(1550, 880));   // 整块屏
        bar = form.BarRect();
        Check("整块屏幕：工具条放在里面", screen.Contains(bar), bar.ToString() + " sel " + form.Selection);
        Render(form, "07-fullscreen-bar.png");
        form.Down(new Point(100, 100), MouseButtons.Right);
        DragOn(form, new Point(1300, 300), new Point(1590, 500));   // 很窄、靠右
        bar = form.BarRect();
        Check("靠右的小选区：工具条不出屏幕", screen.Contains(bar), bar.ToString());
        // 子工具条（颜色、粗细）也在屏幕里
        form.Perform(ScreenshotForm.Item.Pen);
        Render(form, "08-subbar.png");
        form.Dispose();

        // 7. 保存：文件名、同一秒不覆盖
        var dir = Path.Combine(outDir, "saved");
        if (Directory.Exists(dir)) Directory.Delete(dir, true);
        Directory.CreateDirectory(dir);
        ImePrefs.ScreenshotFolder = dir;
        using (var img = new Bitmap(120, 80))
        {
            var at = new DateTime(2026, 12, 15, 10, 20, 30);
            var p1 = Screenshot.Save(img, at);
            var p2 = Screenshot.Save(img, at);
            Check("保存：截图 日期 时间.png", Path.GetFileName(p1) == L.T("截图") + " 2026-12-15 10.20.30.png", Path.GetFileName(p1));
            Check("同一秒再存不覆盖（加 2）", Path.GetFileName(p2) == L.T("截图") + " 2026-12-15 10.20.30 2.png" && File.Exists(p1) && File.Exists(p2), Path.GetFileName(p2));
        }
        // 截图窗口里 Ctrl+S
        form = NewForm();
        Click(form, new Point(300, 200));
        form.Key(Keys.Control | Keys.S);
        var files = Directory.GetFiles(dir, "*.png");
        Check("Ctrl+S 存成文件", files.Length == 3, string.Join(", ", files.Select(Path.GetFileName)));
        if (files.Length == 3)
        {
            var newest = files.OrderBy(File.GetLastWriteTimeUtc).Last();
            using var saved = new Bitmap(newest);
            Check("存的图 = 选区大小", saved.Size == winA.Size, $"{saved.Width}×{saved.Height}");
        }

        // 8. 拷贝：PNG + 位图
        try
        {
            using var img = new Bitmap(200, 100);
            using (var g = Graphics.FromImage(img)) g.Clear(Color.Orange);
            Screenshot.Copy(img);
            var d = Clipboard.GetDataObject();
            bool png = d?.GetDataPresent("PNG") == true, bmp = d?.GetDataPresent(DataFormats.Bitmap) == true;
            Check("拷贝：剪贴板里有 PNG 和位图", png && bmp, $"PNG {png} · Bitmap {bmp}");
        }
        catch (Exception e) { Check("拷贝", false, e.GetType().Name + "（后台会话可能没有剪贴板）"); }

        // 9. 钉住：缩放 0.2～5 倍
        using (var pinImg = new Bitmap(400, 200))
        {
            var pin = new PinForm((Bitmap)pinImg.Clone(), new Point(100, 100));
            for (int i = 0; i < 60; i++) pin.Zoom(1.1, new Point(300, 200));
            Check("钉住：最大 5 倍", Math.Abs(pin.Scale - 5) < 1e-6, pin.Scale.ToString("0.00"));
            for (int i = 0; i < 80; i++) pin.Zoom(1 / 1.1, new Point(300, 200));
            Check("钉住：最小 0.2 倍", Math.Abs(pin.Scale - 0.2) < 1e-6, pin.Scale.ToString("0.00") + " " + pin.Size);
            pin.Dispose();
        }

        // 10. 箭头、ESC
        using (var path = ScreenshotForm.ArrowPath(new PointF(0, 0), new PointF(100, 0), 4))
            Check("箭头尖在终点", path.GetBounds().Right >= 99.9f && path.GetBounds().Left <= 0.1f);
        form = NewForm();
        Click(form, new Point(300, 200));
        Check("Esc 处理了", form.Key(Keys.Escape));

        log.AppendLine($"{pass} 过 / {fail} 没过");
        log.AppendLine(fail == 0 ? "ALL PASS" : "SOME FAILED");
        File.WriteAllText(Path.Combine(outDir, "result.txt"), log.ToString());
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
    }
}
#endif
