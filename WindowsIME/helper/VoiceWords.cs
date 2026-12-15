using System.Text;

namespace Typefly;

/// 0.9.1 用词库纠正语音识别的错字（用户 12-15：「可行就接上；不能带来帮助就忽略」，要「快、好用、精准」）。
/// 只做一件事：识别出的中文里，和用户自己打过的词（learned.tsv）同音（不看声调）、写法不同的那几个字，换成用户的词；
/// 那几个字本身是常见词（和用户词同音的常用写法）就不换。
/// 后台实测（12 句合成语音）：错字 22 → 13，355 句本来对的句子一处没改，每句多花不到 1 毫秒。
/// 试过、没留下的：把用户词放进识别提示（错字 22 → 15，但每句慢 0.15～0.9 秒）；不看用户词、按词库常见写法换（355 句改错 179 句）。
/// 用户词只在这台电脑上用，不写日志（只写换了几处）
internal static class VoiceWords
{
    private sealed record Word(string Text, HashSet<string>[] Sounds);

    private static readonly object gate = new();
    private static Dictionary<char, HashSet<string>>? charSounds;
    private static List<Word> words = new();
    private static HashSet<string> commonHomophones = new();
    private static DateTime learnedTime;
    private static long learnedSize = -1;
    private static long loadedAt;

    /// 词库在哪：解压出来的包里是 core\pinyin_dict.txt；装好以后在安装文件夹里 current.txt 写的那个版本文件夹（0.9.7 修：以前只找 core\，装好后一直「读不了」）
    internal static string DictPath
    {
        get
        {
            var inPackage = Path.Combine(AppContext.BaseDirectory, "core", "pinyin_dict.txt");
            if (File.Exists(inPackage)) return inPackage;
            foreach (var root in new[] { AppContext.BaseDirectory, Upgrades.InstallDir })
            {
                try
                {
                    var cur = Path.Combine(root, "current.txt");
                    if (!File.Exists(cur)) continue;
                    var p = Path.Combine(root, File.ReadAllText(cur).Trim(), "pinyin_dict.txt");
                    if (File.Exists(p)) return p;
                }
                catch { }
            }
            return inPackage;
        }
    }
    private static string LearnedPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Typefly", "learned.tsv");

    /// 开始按住说话时在后台先读好（说话的工夫就读完了）
    public static void Preload() => Task.Run(() => { try { Ensure(); } catch (Exception e) { Log.Write($"语音用词库：读不了（{e.GetType().Name}）"); } });

    /// 换好的字和换了几处（0 = 原样）
    public static (string Text, int Changes) Fix(string text, string tag)
    {
        if (tag != "hans" || text.Length < 2) return (text, 0);
        try
        {
            Ensure();
            List<Word> list;
            HashSet<string> common;
            lock (gate) { list = words; common = commonHomophones; }
            return Fix(text, list, common);
        }
        catch { return (text, 0); }
    }

    private static (string, int) Fix(string text, List<Word> list, HashSet<string> common)
    {
        if (list.Count == 0 || charSounds == null) return (text, 0);
        var sb = new StringBuilder(text);
        int changes = 0;
        foreach (var w in list)   // 长的词先换
        {
            int n = w.Text.Length;
            for (int i = 0; i + n <= sb.Length;)
            {
                bool hit = false;
                bool differs = false;
                for (int j = 0; j < n; j++)
                {
                    char c = sb[i + j];
                    if (c != w.Text[j]) differs = true;
                    if (!charSounds.TryGetValue(c, out var s) || !s.Overlaps(w.Sounds[j])) { differs = false; hit = false; goto next; }
                }
                hit = differs && !common.Contains(sb.ToString(i, n));
            next:
                if (hit)
                {
                    for (int j = 0; j < n; j++) sb[i + j] = w.Text[j];
                    changes++;
                    i += n;
                }
                else i++;
            }
        }
        return (sb.ToString(), changes);
    }

    private static void Ensure()
    {
        lock (gate)
        {
            var t = Environment.TickCount64;
            if (charSounds != null && t - loadedAt < 60_000) return;
            loadedAt = t;
            var info = new FileInfo(LearnedPath);
            bool learnedChanged = !info.Exists ? learnedSize != 0 : info.LastWriteTimeUtc != learnedTime || info.Length != learnedSize;
            if (charSounds != null && !learnedChanged) return;
            var sw = System.Diagnostics.Stopwatch.StartNew();
            var user = ReadLearned(info);
            learnedTime = info.Exists ? info.LastWriteTimeUtc : default;
            learnedSize = info.Exists ? info.Length : 0;
            // 字的读音只读一次（词库里单个字那几行）；用户词变了再算和它同音的常见写法
            var dictLines = File.ReadLines(DictPath);
            if (charSounds == null)
            {
                var cs = new Dictionary<char, HashSet<string>>();
                foreach (var line in dictLines)
                {
                    int a = line.IndexOf('\t');
                    if (a != 1) continue;
                    int b = line.IndexOf('\t', a + 1);
                    if (b < 0) continue;
                    var py = line[(b + 1)..].Trim();
                    if (!cs.TryGetValue(line[0], out var set)) cs[line[0]] = set = new HashSet<string>();
                    set.Add(py);
                }
                charSounds = cs;
            }
            var list = new List<Word>();
            var keys = new HashSet<string>();
            foreach (var u in user)
            {
                var sounds = new HashSet<string>[u.Length];
                bool ok = true;
                for (int j = 0; j < u.Length && ok; j++)
                    ok = charSounds.TryGetValue(u[j], out sounds[j]!);
                if (!ok) continue;
                list.Add(new Word(u, sounds));
                foreach (var k in Keys(sounds)) keys.Add(k);
            }
            list.Sort((x, y) => y.Text.Length.CompareTo(x.Text.Length));
            // 和用户词同音、本身也常见的写法（「包管」之于「报关」）：识别出这种写法就不动
            var common = new HashSet<string>();
            if (keys.Count > 0)
                foreach (var line in File.ReadLines(DictPath))
                {
                    int a = line.IndexOf('\t');
                    if (a < 2) continue;
                    int b = line.IndexOf('\t', a + 1);
                    if (b < 0 || !int.TryParse(line.AsSpan(a + 1, b - a - 1), out var f) || f < 100) continue;
                    if (keys.Contains(line[(b + 1)..].Trim())) common.Add(line[..a]);
                }
            foreach (var w in list) common.Remove(w.Text);
            words = list;
            commonHomophones = common;
            Log.Write($"语音用词库：{list.Count} 个常用词，{common.Count} 个同音常见写法，{sw.ElapsedMilliseconds} ms");
        }
    }

    /// learned.tsv：「词<TAB>编码<TAB>次数<TAB>时间」。只要两个字以上、全是汉字的，次数多的 300 个
    private static List<string> ReadLearned(FileInfo info)
    {
        var all = new Dictionary<string, int>();
#if BUBBLE_TEST
        if (TestWords != null) info = new FileInfo(Path.Combine(Path.GetTempPath(), "typefly-no-such-file"));   // 测试只用给的词，不读用户的
#endif
        if (info.Exists)
            foreach (var line in File.ReadLines(info.FullName))
            {
                var p = line.Split('\t');
                if (p.Length < 3 || !int.TryParse(p[2], out var n)) continue;
                var w = p[0];
                if (w.Length < 2 || w.Length > 8 || !w.All(IsHan)) continue;
                all[w] = all.TryGetValue(w, out var m) ? m + n : n;
            }
#if BUBBLE_TEST
        if (TestWords != null) foreach (var w in TestWords) all[w] = 1;
#endif
        return all.OrderByDescending(kv => kv.Value).Take(300).Select(kv => kv.Key).ToList();
    }

    private static bool IsHan(char c) => c is >= '一' and <= '鿿' or >= '㐀' and <= '䶿';

    /// 每个字的读音组合成「zhu su jian」这样的串（多音字最多展开 32 种）
    private static IEnumerable<string> Keys(HashSet<string>[] sounds)
    {
        IEnumerable<string> acc = new[] { "" };
        foreach (var s in sounds) acc = acc.SelectMany(a => s.Select(x => a.Length == 0 ? x : a + " " + x)).Take(32);
        return acc;
    }

#if BUBBLE_TEST
    public static string[]? TestWords;

    /// --voice-words-test <词表> <识别结果+原句 tsv> <本来对的句子>：数错字、误改、每句用时
    public static void Test(string wordsFile, string casesFile, string corpusFile, string outFile)
    {
        var log = new StringBuilder();
        TestWords = File.ReadAllLines(wordsFile).Select(x => x.Trim()).Where(x => x.Length > 0 && !x.StartsWith("ja:")).ToArray();
        var sw = System.Diagnostics.Stopwatch.StartNew();
        Ensure();
        log.AppendLine($"load {sw.ElapsedMilliseconds} ms words={words.Count} common={commonHomophones.Count}");
        int before = 0, after = 0;
        double worst = 0;
        foreach (var line in File.ReadAllLines(casesFile))
        {
            var p = line.Split('\t');   // 识别出的 \t 原句
            if (p.Length < 2) continue;
            sw.Restart();
            var (fixedText, n) = Fix(p[0], "hans");
            worst = Math.Max(worst, sw.Elapsed.TotalMilliseconds);
            int e0 = Errors(p[1], p[0]), e1 = Errors(p[1], fixedText);
            before += e0; after += e1;
            log.AppendLine($"{e0}->{e1} changes={n}: {fixedText}");
        }
        log.AppendLine($"errors {before} -> {after}, slowest fix {worst:0.00} ms");
        int bad = 0, total = 0;
        foreach (var s in File.ReadAllLines(corpusFile))
        {
            if (s.Length == 0) continue;
            total++;
            var (o, _) = Fix(s, "hans");
            if (o != s) { bad++; log.AppendLine($"  wrong change: {s} -> {o}"); }
        }
        log.AppendLine($"correct sentences changed: {bad} / {total}");
        File.WriteAllText(outFile, log.ToString());
    }

    internal static int Errors(string want, string got)
    {
        string N(string s) => new(s.Where(c => !char.IsPunctuation(c) && !char.IsWhiteSpace(c)).ToArray());
        string a = N(want), b = N(got);
        var d = Enumerable.Range(0, b.Length + 1).ToArray();
        for (int i = 1; i <= a.Length; i++)
        {
            int prev = d[0]; d[0] = i;
            for (int j = 1; j <= b.Length; j++) { int t = d[j]; d[j] = Math.Min(Math.Min(d[j] + 1, d[j - 1] + 1), prev + (a[i - 1] == b[j - 1] ? 0 : 1)); prev = t; }
        }
        return d[b.Length];
    }
#endif
}
