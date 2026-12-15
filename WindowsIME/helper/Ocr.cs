using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Typefly;

/// 0.9.3 截图「提取文字」：用 Windows 自带的文字识别（Windows.Media.Ocr，在这台电脑上做，不联网、不加第三方 SDK）。
/// 直接按 WinRT 的接口表调用（接口号从这台 PC 的 Windows 元数据里读的），不用为它多带 20 多 MB 的 Windows SDK 投影。
/// Windows 的识别一次只认一种语言：按打开的输入语言挨个试（最多 3 种），哪种认出的「本语言的字」最多用哪种
internal static unsafe class Ocr
{
    private static readonly Guid IID_IOcrEngineStatics = new("5bffa85a-3384-3540-9940-699120d428a8");
    private static readonly Guid IID_ILanguageFactory = new("9b0252ac-0c27-44f8-b792-9793fb66c63e");
    private static readonly Guid IID_ISoftwareBitmapFactory = new("c99feb69-2d62-4d47-a6b3-4fdb6a07fdf8");
    private static readonly Guid IID_IMemoryBuffer = new("fbc4dd2a-245b-11e4-af98-689423260cf8");
    private static readonly Guid IID_IMemoryBufferByteAccess = new("5b0d3235-4dba-4d44-865e-8f1d0e4fd04d");
    private static readonly Guid IID_IClosable = new("30d5a829-7fa4-4026-83bb-d75bae4ea99e");
    private static readonly Guid IID_IAsyncInfo = new("00000036-0000-0000-c000-000000000046");

    [DllImport("combase.dll")] private static extern int RoInitialize(int type);
    [DllImport("combase.dll")] private static extern int RoGetActivationFactory(IntPtr classId, ref Guid iid, out IntPtr factory);
    [DllImport("combase.dll", CharSet = CharSet.Unicode)] private static extern int WindowsCreateString(string s, int length, out IntPtr h);
    [DllImport("combase.dll")] private static extern int WindowsDeleteString(IntPtr h);
    [DllImport("combase.dll")] private static extern char* WindowsGetStringRawBuffer(IntPtr h, out uint length);

    private static void** V(IntPtr p) => *(void***)p;
    private static void Check(int hr, string what) { if (hr < 0) throw new COMException(what, hr); }
    private static void Release(IntPtr p) { if (p != IntPtr.Zero) Marshal.Release(p); }

    private static IntPtr Factory(string cls, Guid iid)
    {
        Check(WindowsCreateString(cls, cls.Length, out var h), cls);
        try { Check(RoGetActivationFactory(h, ref iid, out var f), cls); return f; }
        finally { WindowsDeleteString(h); }
    }

    private static string Str(IntPtr h)
    {
        if (h == IntPtr.Zero) return "";
        var p = WindowsGetStringRawBuffer(h, out var n);
        var s = new string(p, 0, (int)n);
        WindowsDeleteString(h);
        return s;
    }

    /// 输入语言 → Windows 识别用的语言名
    private static string? Tag(string mode) => mode switch
    {
        "hans" => "zh-Hans", "hant" => "zh-Hant", "ja" => "ja", "en" => "en-US", "ko" => "ko", "ru" => "ru",
        "es" => "es", "fr" => "fr", "de" => "de", "pt" => "pt", "vi" => "vi", "th" => "th", _ => null,
    };

    /// 这台电脑能认哪些语言（装了对应的 Windows 语言包才有）
    public static List<string> Available()
    {
        var list = new List<string>();
        RoInitialize(1);
        var statics = Factory("Windows.Media.Ocr.OcrEngine", IID_IOcrEngineStatics);
        try
        {
            IntPtr view;
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(statics)[7])(statics, &view), "languages");
            uint n;
            ((delegate* unmanaged[Stdcall]<IntPtr, uint*, int>)V(view)[7])(view, &n);
            for (uint i = 0; i < n; i++)
            {
                IntPtr lang;
                if (((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)V(view)[6])(view, i, &lang) < 0) continue;
                IntPtr h;
                ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(lang)[6])(lang, &h);
                list.Add(Str(h));
                Release(lang);
            }
            Release(view);
        }
        finally { Release(statics); }
        return list;
    }

    /// 认出图里的字：一行一行，从上往下；中日文字之间不留空格。认不出 = ""
    public static string Recognize(Bitmap image, IEnumerable<string> modes)
    {
        RoInitialize(1);
        var statics = Factory("Windows.Media.Ocr.OcrEngine", IID_IOcrEngineStatics);
        IntPtr bitmap = IntPtr.Zero;
        try
        {
            uint max;
            ((delegate* unmanaged[Stdcall]<IntPtr, uint*, int>)V(statics)[6])(statics, &max);
            bitmap = ToSoftwareBitmap(image, (int)Math.Max(1000, max));
            var tags = modes.Select(Tag).Where(t => t != null).Cast<string>().Append("en-US").Distinct().ToList();
            string best = "";
            double bestScore = -1;
            int tried = 0;
            foreach (var tag in tags)
            {
                var engine = Engine(statics, tag);
                if (engine == IntPtr.Zero) continue;
                string text;
                try { text = Run(engine, bitmap); }
                finally { Release(engine); }
                double score = Score(text, tag);
                if (score > bestScore) { best = text; bestScore = score; }
                if (++tried >= 3) break;
            }
            if (tried == 0)
            {
                // 输入语言都没装识别：用 Windows 账户的语言
                IntPtr engine;
                if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(statics)[10])(statics, &engine) >= 0 && engine != IntPtr.Zero)
                    try { best = Run(engine, bitmap); }
                    finally { Release(engine); }
            }
            return best;
        }
        finally
        {
            Release(bitmap);
            Release(statics);
        }
    }

    private static IntPtr Engine(IntPtr statics, string tag)
    {
        var factory = Factory("Windows.Globalization.Language", IID_ILanguageFactory);
        IntPtr lang = IntPtr.Zero;
        try
        {
            Check(WindowsCreateString(tag, tag.Length, out var h), tag);
            try { if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)V(factory)[6])(factory, h, &lang) < 0) return IntPtr.Zero; }
            finally { WindowsDeleteString(h); }
            byte ok;
            if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, byte*, int>)V(statics)[8])(statics, lang, &ok) < 0 || ok == 0) return IntPtr.Zero;
            IntPtr engine;
            return ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)V(statics)[9])(statics, lang, &engine) < 0 ? IntPtr.Zero : engine;
        }
        finally { Release(lang); Release(factory); }
    }

    private static string Run(IntPtr engine, IntPtr bitmap)
    {
        IntPtr op;
        Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr*, int>)V(engine)[6])(engine, bitmap, &op), "RecognizeAsync");
        IntPtr info = IntPtr.Zero, result = IntPtr.Zero, lines = IntPtr.Zero;
        try
        {
            var iid = IID_IAsyncInfo;
            Check(Marshal.QueryInterface(op, ref iid, out info), "IAsyncInfo");
            int status = 0;
            var until = Environment.TickCount64 + 15000;
            while (true)
            {
                ((delegate* unmanaged[Stdcall]<IntPtr, int*, int>)V(info)[7])(info, &status);
                if (status != 0 || Environment.TickCount64 > until) break;
                Thread.Sleep(5);
            }
            if (status != 1) throw new COMException("OCR status " + status);
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(op)[8])(op, &result), "GetResults");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(result)[6])(result, &lines), "Lines");
            uint n;
            ((delegate* unmanaged[Stdcall]<IntPtr, uint*, int>)V(lines)[7])(lines, &n);
            var sb = new StringBuilder();
            for (uint i = 0; i < n; i++)
            {
                IntPtr line;
                if (((delegate* unmanaged[Stdcall]<IntPtr, uint, IntPtr*, int>)V(lines)[6])(lines, i, &line) < 0) continue;
                IntPtr h;
                ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(line)[7])(line, &h);
                var t = Tidy(Str(h));
                Release(line);
                if (t.Length == 0) continue;
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(t);
            }
            return sb.ToString();
        }
        finally { Release(lines); Release(result); Release(info); Release(op); }
    }

    private const string Wide = @"⺀-鿿豈-﫿＀-￯　-〿가-힯";
    private static readonly Regex CjkSpace = new($"(?<=[{Wide}])\\s+(?=[{Wide}])");

    /// Windows 认中日文时字和字之间会加空格：去掉
    public static string Tidy(string line) => CjkSpace.Replace(line.Trim(), "");

    /// 这种语言「自己的字」有多少（认错了语言的话，本语言的字很少）
    private static double Score(string text, string tag)
    {
        double s = 0;
        foreach (var c in text)
        {
            bool han = c is >= '一' and <= '鿿';
            bool kana = c is >= '぀' and <= 'ヿ';
            bool hangul = c is >= '가' and <= '힯';
            bool cyr = c is >= 'Ѐ' and <= 'ӿ';
            bool thai = c is >= '฀' and <= '๿';
            bool latin = c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= 'À' and <= 'ɏ';
            s += tag switch
            {
                "zh-Hans" or "zh-Hant" => han ? 1 : latin ? 0.4 : 0,
                "ja" => kana ? 1.5 : han ? 0.9 : latin ? 0.4 : 0,
                "ko" => hangul ? 1.5 : latin ? 0.4 : 0,
                "ru" => cyr ? 1.2 : latin ? 0.3 : 0,
                "th" => thai ? 1.2 : latin ? 0.3 : 0,
                _ => latin ? 0.5 : 0,
            };
        }
        return s;
    }

    /// GDI+ 的图 → Windows 识别要的 SoftwareBitmap（BGRA8）。太大就缩小，字太小就放大一倍（认得更准）
    private static IntPtr ToSoftwareBitmap(Bitmap src, int max)
    {
        double scale = Math.Max(src.Width, src.Height) < 900 ? 2 : 1;
        scale = Math.Min(scale, (double)max / Math.Max(src.Width, src.Height));
        int w = Math.Max(1, (int)(src.Width * scale)), h = Math.Max(1, (int)(src.Height * scale));
        using var img = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(img))
        {
            g.Clear(Color.White);
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
            g.DrawImage(src, new Rectangle(0, 0, w, h));
        }
        var factory = Factory("Windows.Graphics.Imaging.SoftwareBitmap", IID_ISoftwareBitmapFactory);
        IntPtr sb = IntPtr.Zero, buffer = IntPtr.Zero, memory = IntPtr.Zero, reference = IntPtr.Zero, access = IntPtr.Zero;
        try
        {
            Check(((delegate* unmanaged[Stdcall]<IntPtr, int, int, int, IntPtr*, int>)V(factory)[6])(factory, 87 /* Bgra8 */, w, h, &sb), "SoftwareBitmap");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, int, IntPtr*, int>)V(sb)[15])(sb, 2 /* Write */, &buffer), "LockBuffer");
            Plane plane;
            Check(((delegate* unmanaged[Stdcall]<IntPtr, int, Plane*, int>)V(buffer)[7])(buffer, 0, &plane), "Plane");
            var iid = IID_IMemoryBuffer;
            Check(Marshal.QueryInterface(buffer, ref iid, out memory), "IMemoryBuffer");
            Check(((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)V(memory)[6])(memory, &reference), "CreateReference");
            iid = IID_IMemoryBufferByteAccess;
            Check(Marshal.QueryInterface(reference, ref iid, out access), "ByteAccess");
            byte* dst; uint cap;
            Check(((delegate* unmanaged[Stdcall]<IntPtr, byte**, uint*, int>)V(access)[3])(access, &dst, &cap), "GetBuffer");
            var data = img.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try
            {
                for (int y = 0; y < h; y++)
                {
                    long at = plane.StartIndex + (long)y * plane.Stride;
                    if (at + w * 4 > cap) break;
                    Buffer.MemoryCopy((byte*)data.Scan0 + (long)y * data.Stride, dst + at, cap - at, w * 4);
                }
            }
            finally { img.UnlockBits(data); }
            Release(access); access = IntPtr.Zero;
            Close(reference); Release(reference); reference = IntPtr.Zero;
            Release(memory); memory = IntPtr.Zero;
            Close(buffer); Release(buffer); buffer = IntPtr.Zero;
            var done = sb; sb = IntPtr.Zero;
            return done;
        }
        finally { Release(access); Release(reference); Release(memory); Release(buffer); Release(sb); Release(factory); }
    }

    private static void Close(IntPtr p)
    {
        var iid = IID_IClosable;
        if (Marshal.QueryInterface(p, ref iid, out var c) >= 0)
        {
            ((delegate* unmanaged[Stdcall]<IntPtr, int>)V(c)[6])(c);
            Release(c);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Plane { public int StartIndex, Width, Height, Stride; }
}
