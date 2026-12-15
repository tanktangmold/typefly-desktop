namespace Typefly;

/// 词库的来源和许可（照抄 Shared/Credits.swift，只列 Windows 版实际带的词库：没有五笔）。
/// 设置面板最下面「词库来源」显示：来源名和许可都能点开。换词库时和 Credits.swift、*_LICENSE.txt 一起改
internal static class Credits
{
    internal sealed record Source(string Name, string Url, string License, string LicenseUrl);
    internal sealed record Group(string Title, Source[] Sources, string? Note = null);

    private const string Apache = "https://www.apache.org/licenses/LICENSE-2.0";
    private const string Mit = "https://opensource.org/license/mit";
    private const string Bsd3 = "https://opensource.org/license/bsd-3-clause";
    private const string BySA = "https://creativecommons.org/licenses/by-sa/4.0/";
    private const string ByFR = "https://creativecommons.org/licenses/by/2.0/fr/";
    private const string Cc0 = "https://creativecommons.org/publicdomain/zero/1.0/";
    private const string Ipadic = "https://github.com/google/mozc/blob/master/src/data/dictionary_oss/README.txt";

    public static Group[] Groups => new[]
    {
        new Group(L.T("拼音词库"), new[]
        {
            new Source("AOSP PinyinIME", "https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/", "Apache 2.0", Apache),
            new Source("jieba", "https://github.com/fxsjy/jieba", "MIT", Mit),
            new Source("pinyin-data", "https://github.com/mozillazg/pinyin-data", "MIT", Mit),
            new Source("phrase-pinyin-data", "https://github.com/mozillazg/phrase-pinyin-data", "MIT", Mit),
            new Source("THUOCL", "https://github.com/thunlp/THUOCL", "MIT", Mit),
            new Source("CC-CEDICT", "https://cc-cedict.org/wiki/", "CC BY-SA 4.0", BySA),
            new Source(L.T("中文维基百科条目名（维基百科贡献者）"), "https://github.com/felixonmars/fcitx5-pinyin-zhwiki", "CC BY-SA 4.0", BySA),
            new Source(L.T("Tatoeba 例句统计"), "https://tatoeba.org", "CC BY 2.0 FR", ByFR),
        }, L.T("我们合并修改后的拼音词库按 CC BY-SA 4.0 提供。")),
        new Group(L.T("日文词库"), new[]
        {
            new Source("Mozc", "https://github.com/google/mozc", "BSD 3-Clause", Bsd3),
            new Source("IPAdic", Ipadic, "NAIST/ICOT", Ipadic),
            new Source("SudachiDict", "https://github.com/WorksApplications/SudachiDict", "Apache 2.0", Apache),
        }),
        new Group(L.T("俄文、韩文、越南文、西班牙文、法文、德文、葡萄牙文词表"), new[]
        {
            new Source("FrequencyWords (Hermit Dave, OpenSubtitles 2018)", "https://github.com/hermitdave/FrequencyWords", "CC BY-SA 4.0", BySA),
        }, L.T("我们筛选后的词表同样按 CC BY-SA 4.0 提供。")),
        new Group(L.T("泰文词表"), new[]
        {
            new Source("PyThaiNLP TNC", "https://github.com/PyThaiNLP/pythainlp", "CC0", Cc0),
        }),
    };

    /// 一类一段：「分类名：来源 (许可) · 来源 (许可) 说明」，来源和许可是链接
    public static List<(string Text, string? Url)> Parts(Group g)
    {
        var parts = new List<(string, string?)> { (g.Title + "：", null) };
        for (int i = 0; i < g.Sources.Length; i++)
        {
            var s = g.Sources[i];
            if (i > 0) parts.Add((" · ", null));
            parts.Add((s.Name, s.Url));
            parts.Add((" (", null));
            parts.Add((s.License, s.LicenseUrl));
            parts.Add((")", null));
        }
        if (g.Note != null) parts.Add((" " + g.Note, null));
        return parts;
    }
}
