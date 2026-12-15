namespace Typefly;

/// 动图 GIF89a 编码（System.Drawing 存不了多帧 GIF，自己写）：
/// 所有帧共用一张 255 色的调色板（中位切分），第 256 色留给透明；每帧有自己的时长，无限循环。
/// GIF 的透明只有全透明 / 不透明两档：半透明的边按一半切开（和 Mac 版 StickerGIF.hardAlpha 一样）。
/// 输入是不预乘的 BGRA（LockBits 的 Format32bppArgb）。
internal static class GifEncoder
{
    /// frames：每帧 width*height*4 字节 BGRA；delaysCs：每帧时长，单位 1/100 秒
    public static byte[] Encode(int width, int height, IReadOnlyList<byte[]> frames, IReadOnlyList<int> delaysCs)
    {
        if (frames.Count == 0) throw new ArgumentException("no frames");
        var hard = frames.Select(HardAlpha).ToList();
        var (palette, lookup) = BuildPalette(hard);
        int transparent = 255;

        using var ms = new MemoryStream();
        void U16(int v) { ms.WriteByte((byte)(v & 0xFF)); ms.WriteByte((byte)((v >> 8) & 0xFF)); }
        void Ascii(string s) { foreach (var c in s) ms.WriteByte((byte)c); }

        Ascii("GIF89a");
        U16(width);
        U16(height);
        ms.WriteByte(0xF7);                 // 有全局调色板，8 位色深，256 色
        ms.WriteByte((byte)transparent);   // 背景色 = 透明
        ms.WriteByte(0);
        for (int i = 0; i < 256; i++)
        {
            uint c = i < palette.Length ? palette[i] : 0;
            ms.WriteByte((byte)(c >> 16));
            ms.WriteByte((byte)(c >> 8));
            ms.WriteByte((byte)c);
        }
        // NETSCAPE2.0：无限循环
        ms.WriteByte(0x21); ms.WriteByte(0xFF); ms.WriteByte(11);
        Ascii("NETSCAPE2.0");
        ms.WriteByte(3); ms.WriteByte(1); U16(0); ms.WriteByte(0);

        var indices = new byte[width * height];
        for (int f = 0; f < hard.Count; f++)
        {
            var px = hard[f];
            for (int i = 0, p = 0; i < indices.Length; i++, p += 4)
            {
                if (px[p + 3] == 0) { indices[i] = (byte)transparent; continue; }
                indices[i] = lookup[Bin(px[p + 2], px[p + 1], px[p])];
            }
            // 图形控制扩展：处理方式 2（下一帧前清成背景），有透明色
            ms.WriteByte(0x21); ms.WriteByte(0xF9); ms.WriteByte(4);
            ms.WriteByte((2 << 2) | 1);
            U16(Math.Clamp(f < delaysCs.Count ? delaysCs[f] : 10, 2, 65535));
            ms.WriteByte((byte)transparent);
            ms.WriteByte(0);
            // 图像描述
            ms.WriteByte(0x2C);
            U16(0); U16(0); U16(width); U16(height);
            ms.WriteByte(0);
            ms.WriteByte(8);   // LZW 最小码长
            Lzw(indices, ms);
            ms.WriteByte(0);   // 数据块结束
        }
        ms.WriteByte(0x3B);
        return ms.ToArray();
    }

    /// 透明度不到一半的算全透明，其余算不透明
    private static byte[] HardAlpha(byte[] src)
    {
        var p = (byte[])src.Clone();
        for (int i = 0; i < p.Length; i += 4)
        {
            if (p[i + 3] < 128) { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; p[i + 3] = 0; }
            else p[i + 3] = 255;
        }
        return p;
    }

    private static int Bin(int r, int g, int b) => ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);

    // MARK: 调色板（中位切分）

    private sealed class Box
    {
        public int R0, R1, G0, G1, B0, B1;   // 5 位色的范围，含两端
        public long Count;
    }

    /// 返回调色板（0xRRGGBB，最多 255 个）和「5 位色 → 调色板序号」的表
    private static (uint[] Palette, byte[] Lookup) BuildPalette(List<byte[]> frames)
    {
        var count = new long[32768];
        var sr = new long[32768];
        var sg = new long[32768];
        var sb = new long[32768];
        foreach (var px in frames)
        {
            for (int i = 0; i < px.Length; i += 4)
            {
                if (px[i + 3] == 0) continue;
                int b = px[i], g = px[i + 1], r = px[i + 2];
                int k = Bin(r, g, b);
                count[k]++; sr[k] += r; sg[k] += g; sb[k] += b;
            }
        }

        var boxes = new List<Box>();
        var first = Shrink(new Box { R0 = 0, R1 = 31, G0 = 0, G1 = 31, B0 = 0, B1 = 31 }, count);
        if (first != null) boxes.Add(first);
        while (boxes.Count < 255)
        {
            // 挑「像素多 × 范围大」的盒子切
            Box? pick = null;
            long best = 0;
            foreach (var bx in boxes)
            {
                int span = Math.Max(bx.R1 - bx.R0, Math.Max(bx.G1 - bx.G0, bx.B1 - bx.B0));
                if (span == 0) continue;
                long score = bx.Count * (span + 1);
                if (score > best) { best = score; pick = bx; }
            }
            if (pick == null) break;
            var (a, b2) = Split(pick, count);
            if (a == null || b2 == null) break;
            boxes.Remove(pick);
            boxes.Add(a);
            boxes.Add(b2);
        }

        var palette = new uint[Math.Max(1, boxes.Count)];
        var lookup = new byte[32768];
        if (boxes.Count == 0) return (palette, lookup);
        var pr = new int[boxes.Count];
        var pg = new int[boxes.Count];
        var pb = new int[boxes.Count];
        for (int n = 0; n < boxes.Count; n++)
        {
            var bx = boxes[n];
            long c = 0, r = 0, g = 0, b = 0;
            for (int ri = bx.R0; ri <= bx.R1; ri++)
                for (int gi = bx.G0; gi <= bx.G1; gi++)
                    for (int bi = bx.B0; bi <= bx.B1; bi++)
                    {
                        int k = (ri << 10) | (gi << 5) | bi;
                        c += count[k]; r += sr[k]; g += sg[k]; b += sb[k];
                    }
            if (c == 0) c = 1;
            pr[n] = (int)(r / c); pg[n] = (int)(g / c); pb[n] = (int)(b / c);
            palette[n] = (uint)((pr[n] << 16) | (pg[n] << 8) | pb[n]);
        }
        // 每个用到的 5 位色找最近的调色板颜色
        for (int k = 0; k < 32768; k++)
        {
            if (count[k] == 0) continue;
            int r = (int)(sr[k] / count[k]), g = (int)(sg[k] / count[k]), b = (int)(sb[k] / count[k]);
            int bestN = 0, bestD = int.MaxValue;
            for (int n = 0; n < boxes.Count; n++)
            {
                int dr = r - pr[n], dg = g - pg[n], db = b - pb[n];
                int d = dr * dr * 3 + dg * dg * 4 + db * db * 2;
                if (d < bestD) { bestD = d; bestN = n; }
            }
            lookup[k] = (byte)bestN;
        }
        return (palette, lookup);
    }

    /// 把盒子缩到真正有像素的范围；没有像素返回 null
    private static Box? Shrink(Box bx, long[] count)
    {
        int r0 = 32, r1 = -1, g0 = 32, g1 = -1, b0 = 32, b1 = -1;
        long total = 0;
        for (int r = bx.R0; r <= bx.R1; r++)
            for (int g = bx.G0; g <= bx.G1; g++)
                for (int b = bx.B0; b <= bx.B1; b++)
                {
                    long c = count[(r << 10) | (g << 5) | b];
                    if (c == 0) continue;
                    total += c;
                    r0 = Math.Min(r0, r); r1 = Math.Max(r1, r);
                    g0 = Math.Min(g0, g); g1 = Math.Max(g1, g);
                    b0 = Math.Min(b0, b); b1 = Math.Max(b1, b);
                }
        if (total == 0) return null;
        return new Box { R0 = r0, R1 = r1, G0 = g0, G1 = g1, B0 = b0, B1 = b1, Count = total };
    }

    /// 沿最长的那一维，在像素数的中位处切开
    private static (Box?, Box?) Split(Box bx, long[] count)
    {
        int dr = bx.R1 - bx.R0, dg = bx.G1 - bx.G0, db = bx.B1 - bx.B0;
        int axis = dg >= dr && dg >= db ? 1 : dr >= db ? 0 : 2;
        int lo = axis == 0 ? bx.R0 : axis == 1 ? bx.G0 : bx.B0;
        int hi = axis == 0 ? bx.R1 : axis == 1 ? bx.G1 : bx.B1;
        var slice = new long[32];
        for (int r = bx.R0; r <= bx.R1; r++)
            for (int g = bx.G0; g <= bx.G1; g++)
                for (int b = bx.B0; b <= bx.B1; b++)
                {
                    long c = count[(r << 10) | (g << 5) | b];
                    slice[axis == 0 ? r : axis == 1 ? g : b] += c;
                }
        long half = bx.Count / 2, acc = 0;
        int cut = lo;
        for (int v = lo; v < hi; v++)
        {
            acc += slice[v];
            cut = v;
            if (acc >= half) break;
        }
        Box Part(int a, int z) => axis switch
        {
            0 => new Box { R0 = a, R1 = z, G0 = bx.G0, G1 = bx.G1, B0 = bx.B0, B1 = bx.B1 },
            1 => new Box { R0 = bx.R0, R1 = bx.R1, G0 = a, G1 = z, B0 = bx.B0, B1 = bx.B1 },
            _ => new Box { R0 = bx.R0, R1 = bx.R1, G0 = bx.G0, G1 = bx.G1, B0 = a, B1 = z },
        };
        return (Shrink(Part(lo, cut), count), Shrink(Part(cut + 1, hi), count));
    }

    // MARK: LZW（照 compress.c / GIFEncoder 的做法）

    private static void Lzw(byte[] pixels, Stream output)
    {
        const int initBits = 9, maxBits = 12, maxMaxCode = 1 << maxBits;
        int clearCode = 256, eofCode = 257;
        int nBits = initBits, maxCode = (1 << nBits) - 1, freeEnt = clearCode + 2;
        bool clearFlag = false;
        var table = new Dictionary<int, int>(8192);

        int accum = 0, accumBits = 0;
        var packet = new byte[256];
        int packetLen = 0;

        void FlushPacket()
        {
            if (packetLen == 0) return;
            output.WriteByte((byte)packetLen);
            output.Write(packet, 0, packetLen);
            packetLen = 0;
        }
        void Byte(int b)
        {
            packet[packetLen++] = (byte)b;
            if (packetLen >= 255) FlushPacket();
        }
        void Output(int code)
        {
            accum |= code << accumBits;
            accumBits += nBits;
            while (accumBits >= 8) { Byte(accum & 0xFF); accum >>= 8; accumBits -= 8; }
            if (freeEnt > maxCode || clearFlag)
            {
                if (clearFlag) { nBits = initBits; maxCode = (1 << nBits) - 1; clearFlag = false; }
                else
                {
                    nBits++;
                    maxCode = nBits == maxBits ? maxMaxCode : (1 << nBits) - 1;
                }
            }
            if (code == eofCode)
            {
                while (accumBits > 0) { Byte(accum & 0xFF); accum >>= 8; accumBits -= 8; }
                FlushPacket();
            }
        }

        Output(clearCode);
        int ent = pixels.Length > 0 ? pixels[0] : 0;
        for (int i = 1; i < pixels.Length; i++)
        {
            int c = pixels[i];
            int key = (c << maxBits) + ent;
            if (table.TryGetValue(key, out var code)) { ent = code; continue; }
            Output(ent);
            ent = c;
            if (freeEnt < maxMaxCode) table[key] = freeEnt++;
            else
            {
                table.Clear();
                freeEnt = clearCode + 2;
                clearFlag = true;
                Output(clearCode);
            }
        }
        Output(ent);
        Output(eofCode);
    }
}
