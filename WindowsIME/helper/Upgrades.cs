using System.Diagnostics;

namespace Typefly;

/// 0.8.15 升级清理清单（用户：「升级时能不能强制删除可能有冲突、导致没办法用新版本的旧东西」）。
/// 以后删一个功能、换一个设置的存法，只在 All 里加一行：哪个版本、做什么、为什么。
/// 后台程序每次启动（钩子读键之前）按表从上到下过一遍；每行自己判断做过没有（做过就什么也不改），改了才写一行日志。
/// 「一键修复」也再过一遍。
///
/// 文件、注册给 Windows 的东西由安装脚本 install.ps1 每次安装时清（这里不重复）：
/// - 上次换下来还被占着的 *.old 文件；正在跑的旧后台程序（关掉再换）
/// - 0.5.2 及以前直接放在安装文件夹里的词库（*.txt、*.bin）；没有程序在用的旧版本文件夹（0.5.3 起每版一个）
/// - 0.1.x 独立托盘版写在当前用户启动项里的 Typefly（不是装好的这份才删）
/// - 开始菜单里旧名字的设置快捷方式（自由输入法设置、Typefly-settings 等）
/// - 0.4.4 以前单独加到键盘列表里的「日文 / 英文 / 繁体」自由输入法
/// AI 设置文件：0.2.0–0.2.3 存在 settings.json，读设置时搬到 ime-settings.json（AppSettings.Load，旧文件是旧托盘程序的，不删）
internal static class Upgrades
{
    /// Run：做了改动回 true（只写日志用）；没东西可改回 false。必须能重复跑
    internal sealed record Step(string Version, string What, string Why, Func<bool> Run);

    public static readonly Step[] All =
    {
        new("0.7.7", "以前「译成」里勾的语言打开为输入语言，记下每种语言的翻译键", "翻译键跟着语言走，「译成」设置删了", ImePrefs.MigrateLangKeys),
        new("0.8.1", "翻译语气换成说话风格", "两套口气设置合成一套", ImePrefs.MigrateWritingStyle),
        Remove("0.8.2", "⇧Tab 的七种润色风格选单删了（润色按说话风格）", "PolishStyle"),
        Remove("0.8.12", "Tab 翻译和「提前翻译」删了（翻译只用翻译键）", "TranslateAsYouPick"),
        new("0.8.14", "还是老默认的 Ctrl+数字、Ctrl+`（更早的 Ctrl+0）换成 Alt", "浏览器拿 Ctrl+数字 换标签页，Ctrl+0 是恢复缩放", ImePrefs.MigrateAltKeys),
        Remove("0.8.14", "「快捷键小提示」删了（用户：不需要弹窗说明使用方式）", "HotkeyHint", "HotkeyHintShown", "HotkeyHintAt"),
        Remove("0.9.9", "语音「Windows 自带识别」删了（中文认得太差：12 句错 41 字，真人说话几乎全错），只留本机语音模型", "VoiceEngine", "VoicePolishSystem"),
    };

    /// 删掉旧功能留下的注册表值（输入法 DLL 和后台程序都不再读）
    private static Step Remove(string version, string why, params string[] names) =>
        new(version, "删掉注册表 " + string.Join("、", names), why, () => ImePrefs.DeleteValues(names));

    /// 按表过一遍，回改了几行
    public static int RunAll(string when)
    {
        int changed = 0;
        foreach (var s in All)
        {
            try
            {
                if (!s.Run()) continue;
                changed++;
                Log.Write($"升级清理（{when}）{s.Version}：{s.What}");
            }
            catch (Exception e) { Log.Write($"升级清理 {s.Version} 出错：{e.GetType().Name}"); }
        }
        return changed;
    }

    // MARK: 一键修复

    /// 改什么、不动什么（确认框里照这个写）
    public static string RepairText => L.T("会做这些：\n· 翻译键、润色键回到默认（Alt+1、Alt+2…、Alt+`）\n· 删掉旧版本留下的设置\n· 卡片位置回到默认\n· 重启后台程序（几秒钟）\n\n不会动：常用词、AI 服务设置和 Key、输入语言开关、说话风格、用量记录。\n\n现在修复吗？");

    /// 快捷键回到默认、过一遍清单、忘掉卡片位置，然后重启后台程序（重启后打开设置面板，看自检结果）
    public static void Repair()
    {
        ImePrefs.ResetKeys();
        int n = RunAll("一键修复");
        ImePrefs.BubblePlace = null;
        Log.Write($"一键修复：快捷键回到默认（{ImePrefs.TranslateKeysText}、{ImePrefs.PolishKeyLabel}），清单改了 {n} 行，卡片位置回到默认，重启后台程序");
        Restart();
    }

    /// 装好的那份（C:\Program Files\Typefly\Typefly.exe）；没装（开发时）就是自己
    public static string InstallDir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Typefly");

    private static void Restart()
    {
        try
        {
            var installed = Path.Combine(InstallDir, "Typefly.exe");
            var exe = File.Exists(installed) ? installed : Environment.ProcessPath!;
            Process.Start(new ProcessStartInfo(exe, $"--settings --wait-pid {Environment.ProcessId}") { UseShellExecute = false });
        }
        catch (Exception e)
        {
            Log.Write($"一键修复：重启后台程序没成功（{e.GetType().Name}）");
            return;
        }
        Environment.Exit(0);
    }
}
