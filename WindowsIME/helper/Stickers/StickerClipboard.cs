using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

namespace Typefly;

/// 表情包放进剪贴板，让微信、LINE、浏览器里都能 Ctrl+V：
/// - 静态：PNG（透明）、CF_DIBV5（带 alpha）、CF_HDROP（指向临时 .png 文件）
/// - 动图：CF_HDROP（临时 .gif 文件）、GIF 原始数据，再加第一帧的 PNG / DIBV5 给只认图片的程序
/// 临时文件在 %TEMP%\Typefly\stickers，一天以前的和超过 40 个的旧文件删掉。
/// 直接用 Win32 剪贴板接口（WinForms 的 DataObject 放不了 CF_DIBV5）。
internal static class StickerClipboard
{
    public static string Folder => Path.Combine(Path.GetTempPath(), "Typefly", "stickers");

    private const uint CF_HDROP = 15, CF_DIBV5 = 17, GMEM_MOVEABLE = 0x2;

    [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool CloseClipboard();
    [DllImport("user32.dll", SetLastError = true)] private static extern bool EmptyClipboard();
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetClipboardData(uint format, IntPtr mem);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern uint RegisterClipboardFormat(string name);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalLock(IntPtr mem);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GlobalUnlock(IntPtr mem);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalFree(IntPtr mem);

    /// 静态表情
    public static bool CopyStatic(byte[] png)
    {
        var path = SaveTemp(png, ".png");
        var formats = new List<(uint, byte[])> { (RegisterClipboardFormat("PNG"), png) };
        if (DibV5(png) is { } dib) formats.Add((CF_DIBV5, dib));
        if (path != null)
        {
            formats.Add((CF_HDROP, DropFiles(path)));
            formats.Add((RegisterClipboardFormat("Preferred DropEffect"), BitConverter.GetBytes(1)));   // 复制
        }
        return Set(formats);
    }

    /// 动图：文件优先（微信、LINE、网页聊天都按文件收 GIF），再放第一帧给只认图片的程序
    public static bool CopyAnimated(byte[] gif, byte[] firstFramePng)
    {
        var path = SaveTemp(gif, ".gif");
        var formats = new List<(uint, byte[])>();
        if (path != null)
        {
            formats.Add((CF_HDROP, DropFiles(path)));
            formats.Add((RegisterClipboardFormat("Preferred DropEffect"), BitConverter.GetBytes(1)));
        }
        formats.Add((RegisterClipboardFormat("GIF"), gif));
        formats.Add((RegisterClipboardFormat("PNG"), firstFramePng));
        if (DibV5(firstFramePng) is { } dib) formats.Add((CF_DIBV5, dib));
        return Set(formats);
    }

    private static bool Set(List<(uint Format, byte[] Data)> formats)
    {
        var owner = Program.Ui?.IsHandleCreated == true ? Program.Ui.Handle : IntPtr.Zero;
        bool opened = false;
        for (int i = 0; i < 10 && !opened; i++)
        {
            opened = OpenClipboard(owner);
            if (!opened) Thread.Sleep(30);   // 别的程序正在用剪贴板
        }
        if (!opened) { Log.Write("表情包：打不开剪贴板"); return false; }
        int ok = 0;
        try
        {
            EmptyClipboard();
            foreach (var (format, data) in formats)
            {
                if (format == 0) continue;
                var mem = GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)data.Length);
                if (mem == IntPtr.Zero) continue;
                var p = GlobalLock(mem);
                if (p == IntPtr.Zero) { GlobalFree(mem); continue; }
                Marshal.Copy(data, 0, p, data.Length);
                GlobalUnlock(mem);
                if (SetClipboardData(format, mem) == IntPtr.Zero) GlobalFree(mem);   // 成功后内存归系统
                else ok++;
            }
        }
        finally { CloseClipboard(); }
        return ok > 0;
    }

    /// DROPFILES 结构 + 一个 UTF-16 路径 + 两个 \0
    private static byte[] DropFiles(string path)
    {
        var name = Encoding.Unicode.GetBytes(path + "\0\0");
        var buf = new byte[20 + name.Length];
        BitConverter.GetBytes(20).CopyTo(buf, 0);   // pFiles
        BitConverter.GetBytes(1).CopyTo(buf, 16);   // fWide
        name.CopyTo(buf, 20);
        return buf;
    }

    /// BITMAPV5HEADER + 自下而上的 32 位 BGRA（不预乘）。
    /// 很多程序读位图时不管 alpha：半透明的地方先往白色混一点，这样它们看到的是白底贴纸，而不是黑边
    private static byte[]? DibV5(byte[] png)
    {
        try
        {
            using var ms = new MemoryStream(png);
            using var bmp = new Bitmap(ms);
            int w = bmp.Width, h = bmp.Height;
            var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            var px = new byte[w * h * 4];
            for (int y = 0; y < h; y++) Marshal.Copy(data.Scan0 + y * data.Stride, px, (h - 1 - y) * w * 4, w * 4);
            bmp.UnlockBits(data);
            for (int i = 0; i < px.Length; i += 4)
            {
                int a = px[i + 3];
                if (a == 255) continue;
                for (int k = 0; k < 3; k++) px[i + k] = (byte)((px[i + k] * a + 255 * (255 - a)) / 255);
            }
            var buf = new byte[124 + px.Length];
            void I32(int at, int v) => BitConverter.GetBytes(v).CopyTo(buf, at);
            void U32(int at, uint v) => BitConverter.GetBytes(v).CopyTo(buf, at);
            I32(0, 124);                 // bV5Size
            I32(4, w);
            I32(8, h);                   // 正数：自下而上
            buf[12] = 1;                 // bV5Planes
            buf[14] = 32;                // bV5BitCount
            I32(16, 3);                  // BI_BITFIELDS
            I32(20, px.Length);          // bV5SizeImage
            I32(24, 3780);               // 96 DPI
            I32(28, 3780);
            U32(40, 0x00FF0000);         // 红
            U32(44, 0x0000FF00);         // 绿
            U32(48, 0x000000FF);         // 蓝
            U32(52, 0xFF000000);         // alpha
            U32(56, 0x73524742);         // LCS_sRGB
            I32(108, 4);                 // LCS_GM_IMAGES
            px.CopyTo(buf, 124);
            return buf;
        }
        catch (Exception e)
        {
            Log.Write($"表情包：做位图失败 {e.GetType().Name}");
            return null;
        }
    }

    private static string? SaveTemp(byte[] data, string ext)
    {
        try
        {
            Directory.CreateDirectory(Folder);
            Clean();
            var path = Path.Combine(Folder, $"sticker-{DateTime.Now:yyyyMMdd-HHmmss-fff}{ext}");
            File.WriteAllBytes(path, data);
            return path;
        }
        catch (Exception e)
        {
            Log.Write($"表情包：存临时文件失败 {e.GetType().Name}");
            return null;
        }
    }

    /// 删一天以前的；最多留 40 个（粘贴时有的程序才去读文件，刚拷贝的不能删）
    private static void Clean()
    {
        var files = new DirectoryInfo(Folder).GetFiles("sticker-*").OrderByDescending(f => f.LastWriteTimeUtc).ToList();
        for (int i = 0; i < files.Count; i++)
        {
            if (i < 40 && DateTime.UtcNow - files[i].LastWriteTimeUtc < TimeSpan.FromDays(1)) continue;
            try { files[i].Delete(); } catch { }
        }
    }
}
