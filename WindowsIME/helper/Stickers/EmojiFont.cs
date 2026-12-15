namespace Typefly;

/// 读 Windows 的彩色 emoji 字体（Segoe UI Emoji，C:\Windows\Fonts\seguiemj.ttf）。
/// GDI+ 的 DrawString / TextRenderer 画 emoji 只有黑白，所以自己读字体里的彩色层（COLR v0 / v1 + CPAL）和轮廓（glyf），
/// 再用 GDI+ 的路径一层层填色。这里只管解析，不碰 System.Drawing（画在 ColorEmoji.cs）。
/// 支持：cmap 格式 4 / 12，glyf（简单和组合字形），hmtx，GSUB 连字（ZWJ 序列、肤色），COLR v0 / v1，CPAL 第 0 套调色板。
internal sealed class EmojiFont
{
    internal interface IOutlineSink
    {
        void MoveTo(float x, float y);
        void LineTo(float x, float y);
        void QuadTo(float cx, float cy, float x, float y);
        void Close();
    }

    private readonly byte[] d;
    private readonly Dictionary<string, (int Offset, int Length)> tables = new();
    public int UnitsPerEm { get; } = 2048;
    private readonly int numGlyphs;
    private readonly bool longLoca;
    private readonly int numHMetrics;
    private readonly Dictionary<int, int> cmap = new();
    private readonly List<(int Start, int End, int Glyph)> cmapRanges = new();
    private readonly Dictionary<int, List<(int[] Tail, int Lig)>>[] ligLookups;
    private readonly Dictionary<int, (int First, int Count)> colrV0 = new();
    private readonly Dictionary<int, int> colrV1 = new();   // 字形 → paint 的绝对偏移
    private readonly int layerList;                          // COLR v1 LayerList 的绝对偏移，0 = 没有
    private readonly int layerRecords;
    private readonly uint[] palette = Array.Empty<uint>();
    private readonly int zwj, vs16, vs15;

    public bool HasColor => colrV0.Count > 0 || colrV1.Count > 0;

    public static EmojiFont? Load(string path)
    {
        try { return File.Exists(path) ? new EmojiFont(File.ReadAllBytes(path)) : null; }
        catch { return null; }
    }

    public EmojiFont(byte[] data)
    {
        d = data;
        int font = 0;
        if (Tag(0) == "ttcf") font = (int)U32(12);   // 字体集合：用第一个
        int n = U16(font + 4);
        for (int i = 0; i < n; i++)
        {
            int rec = font + 12 + i * 16;
            tables[Tag(rec)] = ((int)U32(rec + 8), (int)U32(rec + 12));
        }
        if (!tables.ContainsKey("glyf") || !tables.ContainsKey("loca") || !tables.ContainsKey("cmap"))
            throw new InvalidDataException("not a glyf font");
        int head = tables["head"].Offset;
        UnitsPerEm = Math.Max(16, (int)U16(head + 18));
        longLoca = I16(head + 50) != 0;
        numGlyphs = U16(tables["maxp"].Offset + 4);
        numHMetrics = tables.TryGetValue("hhea", out var hhea) ? U16(hhea.Offset + 34) : 0;
        ReadCmap();
        ligLookups = ReadGsub();
        if (tables.TryGetValue("COLR", out var colr)) ReadColr(colr.Offset, out layerList, out layerRecords);
        if (tables.TryGetValue("CPAL", out var cpal)) palette = ReadCpal(cpal.Offset);
        zwj = GlyphFor(0x200D);
        vs16 = GlyphFor(0xFE0F);
        vs15 = GlyphFor(0xFE0E);
    }

    // MARK: 读数

    public int U8(int o) => d[o];
    public int U16(int o) => (d[o] << 8) | d[o + 1];
    public int I16(int o) => (short)((d[o] << 8) | d[o + 1]);
    public int U24(int o) => (d[o] << 16) | (d[o + 1] << 8) | d[o + 2];
    public uint U32(int o) => (uint)((d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3]);
    public float F2Dot14(int o) => I16(o) / 16384f;
    public float Fixed(int o) => (int)U32(o) / 65536f;
    private string Tag(int o) => new(new[] { (char)d[o], (char)d[o + 1], (char)d[o + 2], (char)d[o + 3] });

    // MARK: cmap

    private void ReadCmap()
    {
        int cm = tables["cmap"].Offset;
        int n = U16(cm + 2);
        int best12 = -1, best4 = -1;
        for (int i = 0; i < n; i++)
        {
            int rec = cm + 4 + i * 8;
            int platform = U16(rec), encoding = U16(rec + 2);
            int sub = cm + (int)U32(rec + 4);
            int format = U16(sub);
            bool unicode = platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10));
            if (!unicode) continue;
            if (format == 12 && best12 < 0) best12 = sub;
            if (format == 4 && best4 < 0) best4 = sub;
        }
        if (best12 >= 0)
        {
            int groups = (int)U32(best12 + 12);
            for (int g = 0; g < groups; g++)
            {
                int o = best12 + 16 + g * 12;
                cmapRanges.Add(((int)U32(o), (int)U32(o + 4), (int)U32(o + 8)));
            }
        }
        else if (best4 >= 0)
        {
            int segX2 = U16(best4 + 6);
            int ends = best4 + 14, starts = ends + segX2 + 2, deltas = starts + segX2, ranges = deltas + segX2;
            for (int s = 0; s < segX2 / 2; s++)
            {
                int end = U16(ends + s * 2), start = U16(starts + s * 2), delta = I16(deltas + s * 2);
                int ro = U16(ranges + s * 2);
                if (start == 0xFFFF) continue;
                for (int c = start; c <= end; c++)
                {
                    int g;
                    if (ro == 0) g = (c + delta) & 0xFFFF;
                    else
                    {
                        int at = ranges + s * 2 + ro + (c - start) * 2;
                        if (at + 1 >= d.Length) continue;
                        g = U16(at);
                        if (g != 0) g = (g + delta) & 0xFFFF;
                    }
                    if (g != 0) cmap[c] = g;
                }
            }
        }
    }

    public int GlyphFor(int codepoint)
    {
        if (cmap.TryGetValue(codepoint, out var g)) return g;
        // 格式 12 的范围不多（几千段），二分查找
        int lo = 0, hi = cmapRanges.Count - 1;
        while (lo <= hi)
        {
            int mid = (lo + hi) / 2;
            var r = cmapRanges[mid];
            if (codepoint < r.Start) hi = mid - 1;
            else if (codepoint > r.End) lo = mid + 1;
            else return r.Glyph + (codepoint - r.Start);
        }
        return 0;
    }

    // MARK: GSUB 连字

    private Dictionary<int, List<(int[] Tail, int Lig)>>[] ReadGsub()
    {
        var result = new List<Dictionary<int, List<(int[] Tail, int Lig)>>>();
        if (!tables.TryGetValue("GSUB", out var gsub)) return result.ToArray();
        int g = gsub.Offset;
        try
        {
            int featureList = g + U16(g + 6), lookupList = g + U16(g + 8);
            // 只用 ccmp / liga / rlig / clig 这几个特性里的查找表；一个都没有就全用
            var wanted = new SortedSet<int>();
            int fc = U16(featureList);
            for (int i = 0; i < fc; i++)
            {
                int rec = featureList + 2 + i * 6;
                var tag = Tag(rec);
                if (tag is not ("ccmp" or "liga" or "rlig" or "clig")) continue;
                int feature = featureList + U16(rec + 4);
                int cnt = U16(feature + 2);
                for (int k = 0; k < cnt; k++) wanted.Add(U16(feature + 4 + k * 2));
            }
            int lc = U16(lookupList);
            IEnumerable<int> order = wanted.Count > 0 ? wanted : Enumerable.Range(0, lc);
            foreach (int li in order)
            {
                if (li >= lc) continue;
                int lookup = lookupList + U16(lookupList + 2 + li * 2);
                int type = U16(lookup), subCount = U16(lookup + 4);
                var map = new Dictionary<int, List<(int[] Tail, int Lig)>>();
                for (int s = 0; s < subCount; s++)
                {
                    int sub = lookup + U16(lookup + 6 + s * 2);
                    int t = type;
                    if (t == 7) { t = U16(sub + 2); sub += (int)U32(sub + 4); }
                    if (t == 4) ReadLigatures(sub, map);
                }
                if (map.Count > 0) result.Add(map);
            }
        }
        catch (IndexOutOfRangeException) { }
        return result.ToArray();
    }

    private void ReadLigatures(int sub, Dictionary<int, List<(int[] Tail, int Lig)>> map)
    {
        if (U16(sub) != 1) return;
        var covered = Coverage(sub + U16(sub + 2));
        int setCount = U16(sub + 4);
        for (int i = 0; i < setCount && i < covered.Count; i++)
        {
            int set = sub + U16(sub + 6 + i * 2);
            int ligCount = U16(set);
            if (!map.TryGetValue(covered[i], out var list)) map[covered[i]] = list = new();
            for (int k = 0; k < ligCount; k++)
            {
                int lig = set + U16(set + 2 + k * 2);
                int glyph = U16(lig), comps = U16(lig + 2);
                var rest = new int[Math.Max(0, comps - 1)];
                for (int c = 0; c < rest.Length; c++) rest[c] = U16(lig + 4 + c * 2);
                list.Add((rest, glyph));
            }
        }
    }

    private List<int> Coverage(int o)
    {
        var list = new List<int>();
        int format = U16(o);
        if (format == 1)
        {
            int n = U16(o + 2);
            for (int i = 0; i < n; i++) list.Add(U16(o + 4 + i * 2));
        }
        else if (format == 2)
        {
            int n = U16(o + 2);
            for (int i = 0; i < n; i++)
            {
                int r = o + 4 + i * 6;
                int start = U16(r), end = U16(r + 2), index = U16(r + 4);
                for (int gl = start; gl <= end; gl++)
                {
                    int at = index + gl - start;
                    while (list.Count <= at) list.Add(0);
                    list[at] = gl;
                }
            }
        }
        return list;
    }

    /// 文字 → 字形：查 cmap，再按 GSUB 连字合成 ZWJ 序列和肤色；剩下的 ZWJ 和变体选择符不画
    public List<int> Shape(string text)
    {
        var glyphs = new List<int>();
        foreach (var r in text.EnumerateRunes())
        {
            int g = GlyphFor(r.Value);
            if (g == 0 && (r.Value == 0xFE0F || r.Value == 0xFE0E)) continue;
            glyphs.Add(g);
        }
        foreach (var lookup in ligLookups)
        {
            for (int i = 0; i < glyphs.Count; i++)
            {
                if (!lookup.TryGetValue(glyphs[i], out var ligs)) continue;
                foreach (var (rest, lig) in ligs)
                {
                    if (i + rest.Length >= glyphs.Count) continue;
                    bool match = true;
                    for (int k = 0; k < rest.Length && match; k++) match = glyphs[i + 1 + k] == rest[k];
                    if (!match) continue;
                    glyphs.RemoveRange(i + 1, rest.Length);
                    glyphs[i] = lig;
                    break;
                }
            }
        }
        glyphs.RemoveAll(g => g == 0 || (g == zwj && zwj != 0) || (g == vs16 && vs16 != 0) || (g == vs15 && vs15 != 0));
        return glyphs;
    }

    // MARK: 宽度

    public int Advance(int gid)
    {
        if (!tables.TryGetValue("hmtx", out var hmtx) || numHMetrics == 0) return UnitsPerEm;
        int i = Math.Min(gid, numHMetrics - 1);
        return U16(hmtx.Offset + i * 4);
    }

    // MARK: 轮廓（glyf）

    private (int Start, int End) GlyphRange(int gid)
    {
        if (gid < 0 || gid >= numGlyphs) return (0, 0);
        int loca = tables["loca"].Offset;
        int a, b;
        if (longLoca) { a = (int)U32(loca + gid * 4); b = (int)U32(loca + gid * 4 + 4); }
        else { a = U16(loca + gid * 2) * 2; b = U16(loca + gid * 2 + 2) * 2; }
        int glyf = tables["glyf"].Offset;
        return (glyf + a, glyf + b);
    }

    /// 把字形轮廓（字体单位，y 朝上）送进 sink；m = 组合字形里部件的变换 (xx, yx, xy, yy, dx, dy)
    public void Outline(int gid, IOutlineSink sink) => Outline(gid, sink, (1, 0, 0, 1, 0, 0), 0);

    private void Outline(int gid, IOutlineSink sink, (float xx, float yx, float xy, float yy, float dx, float dy) m, int depth)
    {
        if (depth > 8) return;
        var (start, end) = GlyphRange(gid);
        if (end <= start) return;
        int contours = I16(start);
        if (contours >= 0) SimpleGlyph(start, contours, sink, m);
        else CompositeGlyph(start + 10, sink, m, depth);
    }

    private void SimpleGlyph(int o, int contours, IOutlineSink sink, (float xx, float yx, float xy, float yy, float dx, float dy) m)
    {
        if (contours == 0) return;
        var endPts = new int[contours];
        for (int i = 0; i < contours; i++) endPts[i] = U16(o + 10 + i * 2);
        int nPts = endPts[^1] + 1;
        int p = o + 10 + contours * 2;
        int instr = U16(p);
        p += 2 + instr;
        var flags = new byte[nPts];
        for (int i = 0; i < nPts;)
        {
            byte f = d[p++];
            flags[i++] = f;
            if ((f & 8) != 0)
            {
                int rep = d[p++];
                for (int r = 0; r < rep && i < nPts; r++) flags[i++] = f;
            }
        }
        var xs = new int[nPts];
        var ys = new int[nPts];
        int v = 0;
        for (int i = 0; i < nPts; i++)
        {
            byte f = flags[i];
            if ((f & 2) != 0) { int dx = d[p++]; v += (f & 16) != 0 ? dx : -dx; }
            else if ((f & 16) == 0) { v += I16(p); p += 2; }
            xs[i] = v;
        }
        v = 0;
        for (int i = 0; i < nPts; i++)
        {
            byte f = flags[i];
            if ((f & 4) != 0) { int dy = d[p++]; v += (f & 32) != 0 ? dy : -dy; }
            else if ((f & 32) == 0) { v += I16(p); p += 2; }
            ys[i] = v;
        }
        (float X, float Y) T(float x, float y) => (m.xx * x + m.xy * y + m.dx, m.yx * x + m.yy * y + m.dy);

        int first = 0;
        for (int c = 0; c < contours; c++)
        {
            int last = endPts[c];
            int count = last - first + 1;
            if (count < 2) { first = last + 1; continue; }
            bool On(int k) => (flags[first + k % count] & 1) != 0;
            (float X, float Y) P(int k) => (xs[first + k % count], ys[first + k % count]);
            // 起点：找一个线上的点；全是控制点就用最后一个和第一个的中点
            int s = -1;
            for (int k = 0; k < count; k++) if (On(k)) { s = k; break; }
            (float X, float Y) startPt;
            int from, steps;
            if (s >= 0) { startPt = P(s); from = s + 1; steps = count; }
            else
            {
                var (ax, ay) = P(count - 1); var (bx, by) = P(0);
                startPt = ((ax + bx) / 2, (ay + by) / 2);
                from = 0; steps = count;
            }
            var st = T(startPt.X, startPt.Y);
            sink.MoveTo(st.X, st.Y);
            (float X, float Y)? ctrl = null;
            for (int k = 0; k < steps; k++)
            {
                int idx = from + k;
                var pt = P(idx);
                if (On(idx))
                {
                    var q = T(pt.X, pt.Y);
                    if (ctrl is { } cc) { var a = T(cc.X, cc.Y); sink.QuadTo(a.X, a.Y, q.X, q.Y); ctrl = null; }
                    else sink.LineTo(q.X, q.Y);
                }
                else
                {
                    if (ctrl is { } cc)
                    {
                        var a = T(cc.X, cc.Y); var q = T((cc.X + pt.X) / 2, (cc.Y + pt.Y) / 2);
                        sink.QuadTo(a.X, a.Y, q.X, q.Y);
                    }
                    ctrl = pt;
                }
            }
            if (ctrl is { } tail)
            {
                var a = T(tail.X, tail.Y);
                sink.QuadTo(a.X, a.Y, st.X, st.Y);
            }
            sink.Close();
            first = last + 1;
        }
    }

    private void CompositeGlyph(int p, IOutlineSink sink, (float xx, float yx, float xy, float yy, float dx, float dy) m, int depth)
    {
        while (true)
        {
            int flags = U16(p), gid = U16(p + 2);
            p += 4;
            float e, f;
            if ((flags & 1) != 0) { e = I16(p); f = I16(p + 2); p += 4; }
            else { e = (sbyte)d[p]; f = (sbyte)d[p + 1]; p += 2; }
            if ((flags & 2) == 0) { e = 0; f = 0; }   // 按点对齐的部件：不支持，当作不偏移
            float a = 1, b = 0, c = 0, dd = 1;
            if ((flags & 8) != 0) { a = dd = F2Dot14(p); p += 2; }
            else if ((flags & 0x40) != 0) { a = F2Dot14(p); dd = F2Dot14(p + 2); p += 4; }
            else if ((flags & 0x80) != 0) { a = F2Dot14(p); b = F2Dot14(p + 2); c = F2Dot14(p + 4); dd = F2Dot14(p + 6); p += 8; }
            // 部件变换先作用，再套上外层的 m
            var inner = (xx: a, yx: b, xy: c, yy: dd, dx: e, dy: f);
            var combined = (
                m.xx * inner.xx + m.xy * inner.yx, m.yx * inner.xx + m.yy * inner.yx,
                m.xx * inner.xy + m.xy * inner.yy, m.yx * inner.xy + m.yy * inner.yy,
                m.xx * inner.dx + m.xy * inner.dy + m.dx, m.yx * inner.dx + m.yy * inner.dy + m.dy);
            Outline(gid, sink, combined, depth + 1);
            if ((flags & 0x20) == 0) break;
        }
    }

    // MARK: COLR / CPAL

    private void ReadColr(int c, out int layerListAbs, out int layerRecordsAbs)
    {
        layerListAbs = 0;
        int version = U16(c);
        int nBase = U16(c + 2);
        int baseRecs = (int)U32(c + 4);
        layerRecordsAbs = c + (int)U32(c + 8);
        if (baseRecs != 0)
            for (int i = 0; i < nBase; i++)
            {
                int r = c + baseRecs + i * 6;
                colrV0[U16(r)] = (U16(r + 2), U16(r + 4));
            }
        if (version >= 1)
        {
            int baseList = (int)U32(c + 14), layers = (int)U32(c + 18);
            if (baseList != 0)
            {
                int bl = c + baseList;
                int n = (int)U32(bl);
                for (int i = 0; i < n; i++)
                {
                    int r = bl + 4 + i * 6;
                    colrV1[U16(r)] = bl + (int)U32(r + 2);
                }
            }
            if (layers != 0) layerListAbs = c + layers;
        }
    }

    private uint[] ReadCpal(int c)
    {
        int entries = U16(c + 2), nColors = U16(c + 6);
        int recs = c + (int)U32(c + 8);
        int first = U16(c + 12);
        var pal = new uint[entries];
        for (int i = 0; i < entries; i++)
        {
            int k = first + i;
            if (k >= nColors) break;
            int o = recs + k * 4;
            pal[i] = ((uint)d[o + 3] << 24) | ((uint)d[o + 2] << 16) | ((uint)d[o + 1] << 8) | d[o];   // BGRA → ARGB
        }
        return pal;
    }

    /// 调色板颜色（ARGB）；0xFFFF = 文字颜色，当黑色
    public uint Color(int paletteIndex) =>
        paletteIndex >= 0 && paletteIndex < palette.Length ? palette[paletteIndex] : 0xFF000000;

    /// COLR v0 的层：(字形, 调色板序号)，从下往上
    public bool TryLayersV0(int gid, out List<(int Gid, int Palette)> layers)
    {
        layers = new();
        if (!colrV0.TryGetValue(gid, out var r)) return false;
        for (int i = 0; i < r.Count; i++)
        {
            int o = layerRecords + (r.First + i) * 4;
            layers.Add((U16(o), U16(o + 2)));
        }
        return layers.Count > 0;
    }

    /// COLR v1：字形的 paint 表绝对偏移
    public bool TryPaintV1(int gid, out int paint) => colrV1.TryGetValue(gid, out paint);

    /// COLR v1 LayerList 里第 i 个 paint 的绝对偏移
    public int LayerPaint(int index) => layerList == 0 ? 0 : layerList + (int)U32(layerList + 4 + index * 4);

    public int LayerCount => layerList == 0 ? 0 : (int)U32(layerList);

    public int DataLength => d.Length;
}
