#if BUBBLE_TEST
namespace Typefly;

/// 只在测试版里：不占用户屏幕的自测（在 SSH 的后台会话里跑，窗口不会出现在用户桌面上）
internal static class DevTests
{
    /// 0.8.15：升级清理清单、一键修复（改键那部分，不重启）在测试用的注册表键上跑；再列出自检的结果。不碰用户的设置
    public static void Upgrade(string outFile)
    {
        var log = new System.Text.StringBuilder();
        int fails = 0;
        void Check(string name, bool ok, string got) { log.AppendLine($"{(ok ? "PASS" : "FAIL")} {name}: {got}"); if (!ok) fails++; }
        const string testKey = @"Software\TypeflyTest0815";
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        ImePrefs.UseKeyForTest(testKey);
        using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(testKey))
        {
            // 从 0.7.x 升上来的样子：旧值都在
            k.SetValue("Targets", "ja,en");
            k.SetValue("InputModes", "hans,ja,en");
            k.SetValue("LangKeys", "hans=2:49,ja=2:50,en=2:112");
            k.SetValue("HotkeyKeys", "2:49,2:50,2:51,2:52,2:53,2:54,2:55,2:56,2:57,2:48");
            k.SetValue("PolishStyle", "polite");
            k.SetValue("TranslateAsYouPick", 1, Microsoft.Win32.RegistryValueKind.DWord);
            k.SetValue("HotkeyHint", 1, Microsoft.Win32.RegistryValueKind.DWord);
            k.SetValue("HotkeyHintShown", 2, Microsoft.Win32.RegistryValueKind.DWord);
            k.SetValue("BubblePlace", "DISPLAY1|0,0,1920,1080|10,10");
            k.SetValue("ChinesePunctuation", 0, Microsoft.Win32.RegistryValueKind.DWord);
            k.SetValue("VoiceEngine", "system");   // 0.9.5–0.9.8 选过「Windows 自带识别」
            k.SetValue("VoicePolishSystem", 0, Microsoft.Win32.RegistryValueKind.DWord);
        }
        object? V(string n) { using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(testKey); return k?.GetValue(n); }
        int first = Upgrades.RunAll("测试");
        Check("first pass changed rows", first == Upgrades.All.Length, $"{first} of {Upgrades.All.Length}");
        Check("old values gone", V("PolishStyle") == null && V("TranslateAsYouPick") == null && V("HotkeyHint") == null && V("HotkeyHintShown") == null && V("VoiceEngine") == null && V("VoicePolishSystem") == null, "PolishStyle/TranslateAsYouPick/HotkeyHint*/VoiceEngine/VoicePolishSystem");
        Check("Ctrl+digit -> Alt, F1 kept", V("LangKeys") as string == "hans=4:49,ja=4:50,en=2:112", V("LangKeys") as string ?? "");
        Check("old Ctrl+0 polish -> Alt+`", (V("HotkeyKeys") as string ?? "").EndsWith(",4:192"), V("HotkeyKeys") as string ?? "");
        Check("user settings kept", V("ChinesePunctuation") is int cp && cp == 0 && V("InputModes") as string == "hans,ja,en" && V("BubblePlace") != null, "ChinesePunctuation/InputModes/BubblePlace");
        int second = Upgrades.RunAll("测试");
        Check("second pass changes nothing (idempotent)", second == 0, second.ToString());
        // 一键修复的改键部分（不重启）
        ImePrefs.ResetKeys();
        ImePrefs.BubblePlace = null;
        Check("repair: keys back to Alt defaults", V("LangKeys") as string == "hans=4:49,ja=4:50,en=4:51" && V("HotkeyKeys") == null && ImePrefs.PolishKeyText == "Alt+`", $"{V("LangKeys")} | polish {ImePrefs.PolishKeyText}");
        Check("repair: card place forgotten, other settings kept", V("BubblePlace") == null && V("ChinesePunctuation") is int cp2 && cp2 == 0 && V("InputModes") as string == "hans,ja,en", "BubblePlace/ChinesePunctuation/InputModes");
        Check("repair text says what stays", Upgrades.RepairText.Contains("不会动") || Upgrades.RepairText.Contains("Key"), Upgrades.RepairText.Replace("\n", " / "));
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        // 自检：这个测试程序没装钩子、版本和装好的不一样，假装刚有旧版输入法在打字
        Health.FakeImeForTest("0.8.13");
        foreach (var p in Health.Check()) log.AppendLine($"health {p.Code} fixable={p.Fixable}: {p.Text}");
        log.AppendLine(fails == 0 ? "ALL PASS" : $"{fails} FAIL");
        File.WriteAllText(outFile, log.ToString());
    }

    /// 0.8.14：翻译键换成 Alt 的规则、说明文字、哪些程序拦（不碰键盘、不改注册表）
    public static void Keys(string outFile)
    {
        var log = new System.Text.StringBuilder();
        int fails = 0;
        void Check(string name, bool ok, string got) { log.AppendLine($"{(ok ? "PASS" : "FAIL")} {name}: {got}"); if (!ok) fails++; }
        string old10 = "2:49,2:50,2:51,2:52,2:53,2:54,2:55,2:56,2:57,2:192";
        var a = ImePrefs.AltKeys("hans=2:49,ja=2:50,en=2:51", old10);
        Check("old defaults -> Alt", a.LangKeys == "hans=4:49,ja=4:50,en=4:51" && a.HotkeyKeys!.EndsWith(",4:192") && a.Moved == 4, $"{a.LangKeys} | {a.HotkeyKeys} | {a.Moved}");
        var b = ImePrefs.AltKeys("hans=4:49,ja=4:50,en=4:51", old10);
        Check("user already on Alt: only polish moves", b.LangKeys == null && b.HotkeyKeys!.EndsWith(",4:192") && b.Moved == 1, $"{b.LangKeys} | {b.HotkeyKeys} | {b.Moved}");
        var c = ImePrefs.AltKeys("hans=2:112,ja=6:50,en=0:0,ko=2:48,ru=1:49", "2:49,2:50,2:51,2:52,2:53,2:54,2:55,2:56,2:57,2:80");
        Check("custom keys stay (F1, Ctrl+Alt+2, off, Ctrl+0, Shift+1, Ctrl+P polish)", c.LangKeys == null && c.HotkeyKeys == null && c.Moved == 0, $"{c.LangKeys} | {c.HotkeyKeys} | {c.Moved}");
        var e = ImePrefs.AltKeys("hans=2:49,ja=2:112", "2:49,2:50,2:51,2:52,2:53,2:54,2:55,2:56,2:57,2:48");
        Check("mixed: Ctrl+1 moves, F1 stays; old Ctrl+0 polish -> Alt+`", e.LangKeys == "hans=4:49,ja=2:112" && e.HotkeyKeys!.EndsWith(",4:192") && e.Moved == 2, $"{e.LangKeys} | {e.HotkeyKeys} | {e.Moved}");
        var f = ImePrefs.AltKeys(null, null);
        Check("fresh install: nothing to move", f.LangKeys == null && f.HotkeyKeys == null && f.Moved == 0, $"{f.Moved}");
        string s1 = ImePrefs.KeysSummary(new[] { (4, (int)'1'), (4, (int)'2'), (0, 0) });
        Check("summary Alt digits", s1 == "Alt+" + L.T("数字"), s1);
        string s2 = ImePrefs.KeysSummary(new[] { (4, (int)'1'), (2, (int)'2') });
        Check("summary mixed keys", s2 == L.T("语言键"), s2);
        Check("polish key text", ImePrefs.HotkeyText((4, 192)) == "Alt+`", ImePrefs.HotkeyText((4, 192)));
        // 哪些程序拦：这台电脑关了 UAC 时，Chrome、微信、资源管理器也要拦
        foreach (var name in new[] { "chrome", "msedge", "explorer", "Weixin", "WeChat", "notepad", "Code", "Typefly" })
            foreach (var proc in System.Diagnostics.Process.GetProcessesByName(name).Take(1))
                log.AppendLine("skip? " + SelectionKeys.DescribeSkip((uint)proc.Id));
        log.AppendLine(fails == 0 ? "ALL PASS" : $"{fails} FAIL");
        File.WriteAllText(outFile, log.ToString());
    }

    /// UI 自动化读选区、判断能不能改：自己建几个控件（能改的输入框、只读输入框、只读富文本、没字的按钮），
    /// 选中一段字，用选中翻译同一条路（UiaSelection.ReadInfo）去读，记下读到几个字、能不能改、走粘贴还是弹框
    public static void Uia(string dir)
    {
        ApplicationConfiguration.Initialize();
        var log = new System.Text.StringBuilder();
        var form = new Form { StartPosition = FormStartPosition.Manual, Location = new Point(-32000, -32000), Size = new Size(600, 400), ShowInTaskbar = false };
        var edit = new TextBox { Text = "Hello world, this box can be edited.", Bounds = new Rectangle(10, 10, 500, 24) };
        var ro = new TextBox { Text = "Read only text, like a web page paragraph.", ReadOnly = true, Bounds = new Rectangle(10, 50, 500, 24) };
        var rich = new RichTextBox { Text = "Chat history: see you tomorrow at three.", ReadOnly = true, Bounds = new Rectangle(10, 90, 500, 60) };
        var zh = new TextBox { Text = "明天下午三点开会，别迟到。", ReadOnly = true, Bounds = new Rectangle(10, 160, 500, 24) };
        var btn = new Button { Text = "OK", Bounds = new Rectangle(10, 200, 80, 30) };
        var emptyEdit = new TextBox { Text = "", Bounds = new Rectangle(10, 240, 500, 24) };
        var roNone = new RichTextBox { Text = "Chat bubble that does not report its selection.", ReadOnly = true, Bounds = new Rectangle(10, 270, 500, 60) };
        form.Controls.AddRange(new Control[] { edit, ro, rich, zh, btn, emptyEdit, roNone });
        var cases = new (string Name, Control C, int Start, int Len)[]
        {
            ("editable TextBox", edit, 0, 11), ("read-only TextBox", ro, 0, 14), ("read-only RichTextBox", rich, 14, 12),
            ("read-only Chinese", zh, 0, 6), ("button (no text)", btn, 0, 0),
            ("empty input box, nothing selected", emptyEdit, 0, 0), ("read-only text, nothing selected (like WeChat)", roNone, 0, 0),
        };
        form.Shown += async (_, _) =>
        {
            foreach (var (name, c, start, len) in cases)
            {
                c.Focus();
                if (c is TextBoxBase t) t.Select(start, len);
                await Task.Delay(250);
                var hwnd = c.Handle;
                var info = await Task.Run(() => UiaSelection.ReadInfoFromHandle(hwnd));
                string route = SelectionKeys.NeedsCopy(info) ? "press Ctrl+C to read (empty copy = key goes back to the app)"
                             : info!.Text.Trim().Length == 0 ? "input box, nothing selected: key goes back to the app"
                             : info.Editable == true ? "editable: replace with translation"
                             : "read-only or unknown: card beside the selection";
                string lang = info == null || info.Text.Length == 0 ? "-" : Language.Detect(info.Text) ?? "?";
                log.AppendLine($"{name}: inputField={info?.InputField.ToString() ?? "-"} read={(info == null ? "null" : info.Text.Length + " chars")} editable={info?.Editable?.ToString() ?? "unknown"} rect={(info?.Rect is { } r ? $"{r.Width}x{r.Height}" : "none")} lang={lang} -> {route}");
            }
            log.AppendLine($"sticky keys: 5 x Shift prompt is {(StickyKeys.HotkeyOn ? "ON" : "off")} on this PC");
            File.WriteAllText(Path.Combine(dir, "uia.txt"), log.ToString());
            form.Close();
        };
        Application.Run(form);
    }
}
#endif
