using System.Globalization;

namespace Typefly;

/// 语言列表（和 Shared/Settings.swift 的 TargetLanguage 一致）
internal sealed record Language(string Code, string ZhLabel, string PromptName)
{
    public static readonly Language[] All =
    {
        new("en", "英文", "English"),
        new("ja", "日文", "Japanese"),
        new("ko", "韩文", "Korean"),
        new("zh", "中文", "Simplified Chinese"),
        new("zh-Hant", "繁体", "Traditional Chinese"),
        new("fr", "法文", "French"),
        new("de", "德文", "German"),
        new("es", "西班牙文", "Spanish"),
        new("ru", "俄文", "Russian"),
        new("th", "泰文", "Thai"),
        new("vi", "越南文", "Vietnamese"),
        new("pt", "葡萄牙文", "Portuguese"),
    };

    /// 按界面语言显示的短名
    public string Label => L.T(ZhLabel);

    public static Language? Find(string? code) => All.FirstOrDefault(l => l.Code == code);

    public override string ToString() => Label;

    /// 用户的母语：按 Windows 的显示语言。Windows 版的打字是拼音，默认中文
    public static string Native
    {
        get
        {
            var name = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
            if (name.StartsWith("zh-tw") || name.StartsWith("zh-hk") || name.StartsWith("zh-mo") || name.StartsWith("zh-hant")) return "zh-Hant";
            return "zh";
        }
    }

    public static bool SameLanguage(string? a, string? b) =>
        a != null && b != null && (a == b || (a.StartsWith("zh") && b.StartsWith("zh")));

    /// 粗略判断语言（和 iPhone 版 detectLanguage 一致）：假名 = 日文，韩文字母 = 韩文，拉丁字母为主 = 英文；判断不了返回 null
    public static string? Detect(string s)
    {
        int kana = 0, hangul = 0, han = 0, latin = 0, cyrillic = 0, thai = 0;
        foreach (var r in s.EnumerateRunes())
        {
            int v = r.Value;
            if (v is >= 0x3040 and <= 0x30FF or >= 0x31F0 and <= 0x31FF or >= 0xFF66 and <= 0xFF9F) kana++;
            else if (v is >= 0xAC00 and <= 0xD7AF or >= 0x1100 and <= 0x11FF or >= 0x3130 and <= 0x318F) hangul++;
            else if (v is >= 0x4E00 and <= 0x9FFF or >= 0x3400 and <= 0x4DBF) han++;
            else if (v is >= 0x41 and <= 0x5A or >= 0x61 and <= 0x7A or >= 0xC0 and <= 0x24F) latin++;
            else if (v is >= 0x400 and <= 0x4FF) cyrillic++;
            else if (v is >= 0xE00 and <= 0xE7F) thai++;
        }
        if (kana >= 1 && kana * 10 >= han) return "ja";
        if (hangul >= 2) return "ko";
        if (cyrillic > latin && cyrillic >= 3) return "ru";
        if (thai >= 3) return "th";
        if (han > latin) return "zh";
        if (latin >= 3) return LatinLanguage(s);
        return null;
    }

    /// 拉丁字母的文字：按特有字母和常用词粗分英、法、德、西、葡、越
    private static string LatinLanguage(string s)
    {
        var lower = s.ToLowerInvariant();
        if (lower.IndexOfAny("ơưăđảẩẫậắằẳẵặẻẽẹềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ".ToCharArray()) >= 0) return "vi";
        var words = lower.Split(new[] { ' ', ',', '.', '!', '?', ';', ':', '\n', '\r', '\t', '"', '(', ')' },
            StringSplitOptions.RemoveEmptyEntries);
        int Score(string[] common) => words.Count(w => common.Contains(w));
        var scores = new Dictionary<string, int>
        {
            ["en"] = Score(new[] { "the", "and", "is", "are", "you", "i", "to", "of", "it", "that", "this", "for", "with", "have", "what", "we" }),
            ["fr"] = Score(new[] { "le", "la", "les", "est", "et", "je", "tu", "vous", "nous", "une", "des", "pas", "que", "pour", "avec", "c'est", "bonjour", "merci" }),
            ["de"] = Score(new[] { "der", "die", "das", "und", "ist", "ich", "du", "sie", "wir", "nicht", "ein", "eine", "mit", "für", "danke", "hallo" }),
            ["es"] = Score(new[] { "el", "los", "las", "es", "y", "yo", "tú", "usted", "que", "una", "por", "para", "con", "gracias", "hola", "está" }),
            ["pt"] = Score(new[] { "o", "os", "é", "não", "você", "eu", "um", "uma", "obrigado", "obrigada", "olá", "está", "para", "isso", "muito", "também" }),
        };
        if (lower.IndexOfAny("äöüß".ToCharArray()) >= 0) scores["de"] += 2;
        if (lower.IndexOfAny("ñ¿¡".ToCharArray()) >= 0) scores["es"] += 2;
        if (lower.IndexOfAny("ãõ".ToCharArray()) >= 0) scores["pt"] += 2;   // ç ê à 法文也有，ã õ 只有葡萄牙文
        if (lower.IndexOfAny("çœèêàù".ToCharArray()) >= 0) scores["fr"] += 2;
        var best = scores.OrderByDescending(kv => kv.Value).First();
        return best.Value > scores["en"] ? best.Key : "en";
    }
}
