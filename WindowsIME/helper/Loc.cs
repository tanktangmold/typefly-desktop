using System.Globalization;
using System.Reflection;
using System.Text.Json;

namespace Typefly;

/// 界面文字：源文是简体中文，按界面语言（简体、繁体、英文、日文）查表。
/// 表 strings.json 在编译时由 tools/make_strings.py 从 Mac 版的 Localizable.xcstrings 和 Windows 自己的补充表生成。
internal static class L
{
    private static Dictionary<string, Dictionary<string, string>>? table;

    /// 界面语言：zh-Hans / zh-Hant / en / ja。设置里选「跟随系统」时按 Windows 的显示语言
    public static string Language
    {
        get
        {
            var chosen = ImePrefs.UiLanguage;
            if (chosen is "zh-Hans" or "zh-Hant" or "en" or "ja") return chosen;
            return SystemLanguage;
        }
    }

    public static string SystemLanguage
    {
        get
        {
            var name = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
            if (name.StartsWith("zh-tw") || name.StartsWith("zh-hk") || name.StartsWith("zh-mo") || name.StartsWith("zh-hant")) return "zh-Hant";
            if (name.StartsWith("zh")) return "zh-Hans";
            if (name.StartsWith("ja")) return "ja";
            return "en";
        }
    }

    public static string T(string zh)
    {
        var lang = Language;
        if (lang == "zh-Hans") return zh;
        table ??= Load();
        return table.TryGetValue(zh, out var row) && row.TryGetValue(lang, out var s) && s.Length > 0 ? s : zh;
    }

    /// 带参数的：源文里写 {0} {1}
    public static string F(string zh, params object[] args) => string.Format(T(zh), args);

    private static Dictionary<string, Dictionary<string, string>> Load()
    {
        try
        {
            using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("strings.json");
            if (s != null) return JsonSerializer.Deserialize<Dictionary<string, Dictionary<string, string>>>(s) ?? new();
        }
        catch (Exception e) { Log.Write($"读界面文字表失败：{e.Message}"); }
        return new();
    }
}
