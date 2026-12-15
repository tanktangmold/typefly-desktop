using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Typefly;

/// 0.9.0 按住说话的本机识别（用户 12-15 选的「本机识别模型」：准、不联网、不花钱）。
/// 识别用 whisper.cpp（MIT），编成 typefly_asr.dll 放在 Typefly.exe 旁边；模型第一次用时在设置里下载（不放进安装包），
/// 下完校验 sha256，存在 %LOCALAPPDATA%\Typefly\models。录音只在内存里，不存文件、不上传；识别出的字不写日志
internal static class Asr
{
    /// 用的模型（官方发布处：huggingface.co/ggerganov/whisper.cpp，MIT 许可证）。0.9.7：同一个文件有三个下载地址，按顺序换着试
    /// （中国大陆常连不上 huggingface.co）；哪个下的都核对同一个 sha256
    internal sealed record Model(string File, string[] Urls, long Bytes, string Sha256, string Name);

    /// 12-15 在用户的 PC（Ultra 7 155H）上后台实测：small 一句 6 秒的话 0.8～1.7 秒；large-v3-turbo q5_0 要 8～14 秒，太慢没选。
    /// small 中文偶尔听错同音字（吗→码），「说完自动整理」按上下文改回来
    public static readonly Model Current = new(
        "ggml-small.bin",
        new[]
        {
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
            "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
            // ModelScope 上别人传的同一个文件（12-15 核对过：大小 487,601,967、sha256 和官方一样）
            "https://modelscope.cn/api/v1/models/cjc1887415157/whisper.cpp/repo?Revision=master&FilePath=ggml-small.bin",
        },
        487_601_967,
        "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b",
        "Whisper small");

    /// 下载地址的名字（提示里用）
    public static string Host(string url) => new Uri(url).Host;

    public static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Typefly", "models");
    public static string ModelPath => Path.Combine(Folder, Current.File);
    public static bool Downloaded => File.Exists(ModelPath);

    // MARK: 下载（设置 › 语音输入 › 下载语音模型）

    private static CancellationTokenSource? downloading;
    public static bool Downloading => downloading != null;
    /// 0～1；没在下载时 -1
    public static double Progress { get; private set; } = -1;
    public static event Action? Changed;

    public static async Task DownloadAsync()
    {
        if (downloading != null || Downloaded) return;
        var cts = downloading = new CancellationTokenSource();
        Progress = 0;
        LastError = null;
        Changed?.Invoke();
        var part = ModelPath + ".part";
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var tried = new List<string>();
        try
        {
            Directory.CreateDirectory(Folder);
            using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("TypeflyKeyboard/" + Tray.Version);
            using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var done = new long[1];   // 已经下好、算进 sha256 的字节数（换地址时接着这里往下下）
            File.Delete(part);
            foreach (var url in Current.Urls)
            {
                tried.Add(Host(url));
                try
                {
                    await FetchFrom(http, url, part, sha, done, cts.Token);
                    if (done[0] >= Current.Bytes) break;
                }
                catch (Exception e) when (e is not OperationCanceledException || !cts.IsCancellationRequested)
                {
                    // 连不上、太慢、中途断：换下一个地址，接着已经下好的部分往下下（同一个文件）
                    Log.Write($"语音模型：{Host(url)} 没下成（{e.GetType().Name}，已下 {done[0] / 1_000_000} MB），换下一个地址");
                }
            }
            long got = done[0];
            if (got < Current.Bytes) throw new HttpRequestException("all sources failed");
            var hash = Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant();
            if (Current.Sha256.Length > 0 && hash != Current.Sha256)
            {
                File.Delete(part);
                Log.Write($"语音模型：下载完校验不对（{Current.File}），删掉了");
                throw new InvalidDataException(L.T("下载的文件不完整，请再下一次"));
            }
            File.Move(part, ModelPath, true);
            Log.Write($"语音模型：下载好了（{Current.File}，{got / 1_000_000} MB，{sw.Elapsed.TotalSeconds:0} 秒，sha256 对）");
        }
        catch (OperationCanceledException)
        {
            TryDelete(part);
            Log.Write("语音模型：取消下载");
        }
        catch (Exception e)
        {
            TryDelete(part);
            Log.Write($"语音模型：下载没成（{e.GetType().Name}，试过 {string.Join("、", tried)}）");
            LastError = e is InvalidDataException ? e.Message
                : L.F("{0} 都连不上：检查网络（或代理）后再试", string.Join("、", Current.Urls.Select(Host)));
        }
        finally
        {
            downloading = null;
            Progress = -1;
            Changed?.Invoke();
        }
    }

    /// 从一个地址下（已经下了 from 字节就要后面的部分）。20 秒连不上、或 30 秒一点没收到就算这个地址不行
    private static async Task FetchFrom(HttpClient http, string url, string part, IncrementalHash sha, long[] done, CancellationToken cancel)
    {
        long from = done[0];
        using var connect = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        connect.CancelAfter(20000);
        using var req = new HttpRequestMessage(HttpMethod.Get, url);
        if (from > 0) req.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(from, null);
        using var resp = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, connect.Token);
        resp.EnsureSuccessStatusCode();
        if (from > 0 && resp.StatusCode != System.Net.HttpStatusCode.PartialContent)
            throw new HttpRequestException("no range");   // 不能接着下：这个地址跳过（已下的部分留给下一个）
        long total = Current.Bytes;
        await using var src = await resp.Content.ReadAsStreamAsync(cancel);
        await using var dst = new FileStream(part, FileMode.Append, FileAccess.Write, FileShare.None, 1 << 20, true);
        var buf = new byte[1 << 20];
        long shown = from;
        while (true)
        {
            using var stall = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            stall.CancelAfter(30000);
            int n = await src.ReadAsync(buf, stall.Token);
            if (n <= 0) break;
            await dst.WriteAsync(buf.AsMemory(0, n), cancel);
            sha.AppendData(buf, 0, n);
            done[0] += n;
            if (done[0] - shown > total / 200) { shown = done[0]; Progress = Math.Min(0.999, (double)done[0] / total); Changed?.Invoke(); }
        }
    }

#if BUBBLE_TEST
    /// --download-test <结果文件>：三个地址各只要开头 1 MB（不下整个模型），看能不能连上、能不能从中间接着下
    public static void DownloadTest(string outFile)
    {
        var log = new StringBuilder();
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("TypeflyKeyboard/" + Tray.Version);
        foreach (var url in Current.Urls)
        {
            var sw = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, url);
                req.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(Current.Bytes - 1_048_576, Current.Bytes - 1);
                using var resp = http.Send(req, HttpCompletionOption.ResponseHeadersRead);
                var len = resp.Content.Headers.ContentRange?.Length;
                log.AppendLine($"{Host(url)}: {(int)resp.StatusCode} total={len} resumable={resp.StatusCode == System.Net.HttpStatusCode.PartialContent} {sw.ElapsedMilliseconds} ms");
            }
            catch (Exception e) { log.AppendLine($"{Host(url)}: FAIL {e.GetType().Name} {sw.ElapsedMilliseconds} ms"); }
        }
        File.WriteAllText(outFile, log.ToString());
    }
#endif

    public static string? LastError { get; private set; }

    public static void CancelDownload() => downloading?.Cancel();

    public static void Delete()
    {
        Unload();
        TryDelete(ModelPath);
        Log.Write("语音模型：删掉了");
        Changed?.Invoke();
    }

    private static void TryDelete(string path) { try { if (File.Exists(path)) File.Delete(path); } catch { } }

    // MARK: 识别

    private static readonly object Gate = new();
    private static IntPtr ctx;
    private static System.Threading.Timer? idle;

    /// 开始录音时就在后台载入（说话的工夫载好）；10 分钟没用放掉内存
    public static void Preload() => ThreadPool.QueueUserWorkItem(_ => { try { lock (Gate) Load(); } catch { } });

    private static bool resolverSet;

    /// whisper 用 AVX2 编的快；老 CPU（没有 AVX2）用另编的一份，不然一按就闪退
    private static void UseRightDll()
    {
        if (resolverSet) return;
        resolverSet = true;
        try
        {
            NativeLibrary.SetDllImportResolver(typeof(Asr).Assembly, (name, asm, path) =>
            {
                if (name != "typefly_asr.dll") return IntPtr.Zero;
                var file = System.Runtime.Intrinsics.X86.Avx2.IsSupported && System.Runtime.Intrinsics.X86.Fma.IsSupported ? "typefly_asr.dll" : "typefly_asr_sse.dll";
                return NativeLibrary.TryLoad(Path.Combine(AppContext.BaseDirectory, file), out var h) ? h : IntPtr.Zero;
            });
        }
        catch { }
    }

    private static void Load()
    {
        UseRightDll();
        if (ctx != IntPtr.Zero || !Downloaded) return;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        ctx = tfasr_load(ModelPath, Threads, Flags);
        Log.Write(ctx == IntPtr.Zero ? "语音模型：载入失败" : $"语音模型：载入 {sw.ElapsedMilliseconds} ms（{Threads} 线程）");
    }

    public static int Threads =>
#if BUBBLE_TEST
        int.TryParse(Environment.GetEnvironmentVariable("TYPEFLY_ASR_THREADS"), out var t) && t > 0 ? t :
#endif
        Math.Clamp(Environment.ProcessorCount / 2, 2, 6);   // 实测 6 比 8 快（多了会用上慢的能效核）

    public static int Flags =>
#if BUBBLE_TEST
        Environment.GetEnvironmentVariable("TYPEFLY_ASR_FA") is { } fa ? (fa == "1" ? 1 : 0) :
#endif
        0;   // flash attention 实测没更快

    /// pcm：16 kHz 单声道，-1～1。lang：zh / ja / en …（whisper 的代码）。回识别出的字，没听到回空
    public static string Transcribe(float[] pcm, string lang, string prompt)
    {
        lock (Gate)
        {
            Load();
            if (ctx == IntPtr.Zero) throw new InvalidOperationException(L.T("语音模型载入不了，请在设置里删掉再重新下载"));
            pcm = Trim(pcm);
            var buf = new byte[16 * 1024];
            int n = tfasr_run(ctx, pcm, pcm.Length, lang, prompt, AudioCtx(pcm.Length), buf, buf.Length);
            idle ??= new System.Threading.Timer(_ => Unload(), null, Timeout.Infinite, Timeout.Infinite);
            idle.Change(600_000, Timeout.Infinite);
            if (n < 0) throw new InvalidOperationException(L.T("识别出错了"));
            return Encoding.UTF8.GetString(buf, 0, n).Trim();
        }
    }

    /// 编码器只看说话那么长（加一点余量），短句快很多；30 秒以上照整段
    public static int AudioCtx(int samples) => Math.Min(1500, (int)Math.Ceiling(samples / 16000.0 * 50) + 128);

    /// 去掉开头、结尾的静音（留 0.2 秒）：少算一截，也少出「谢谢观看」这种凭空的字
    public static float[] Trim(float[] pcm)
    {
        const int frame = 320;   // 20 毫秒
        int frames = pcm.Length / frame;
        if (frames < 10) return pcm;
        var rms = new double[frames];
        double peak = 0;
        for (int f = 0; f < frames; f++)
        {
            double sum = 0;
            for (int i = f * frame; i < (f + 1) * frame; i++) sum += pcm[i] * pcm[i];
            rms[f] = Math.Sqrt(sum / frame);
            peak = Math.Max(peak, rms[f]);
        }
        double gate = Math.Max(0.005, peak * 0.08);
        int first = Array.FindIndex(rms, x => x > gate), last = Array.FindLastIndex(rms, x => x > gate);
        if (first < 0) return pcm;
        int a = Math.Max(0, (first - 10) * frame), b = Math.Min(pcm.Length, (last + 11) * frame);
        return b - a >= pcm.Length - frame ? pcm : pcm[a..b];
    }

    public static void Unload()
    {
        lock (Gate)
        {
            if (ctx == IntPtr.Zero) return;
            tfasr_free(ctx);
            ctx = IntPtr.Zero;
            Log.Write("语音模型：10 分钟没用，放掉内存");
        }
    }

    /// 输入语言 → whisper 的语言代码，和让它写简体 / 繁体的提示
    public static (string Lang, string Prompt) LanguageFor(string tag) => tag switch
    {
        "hans" => ("zh", "以下是普通话的句子，使用简体中文。"),
        "hant" => ("zh", "以下是國語的句子，使用繁體中文。"),
        "ja" => ("ja", ""),
        var t => (t, ""),
    };

    [DllImport("typefly_asr.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr tfasr_load(string modelPath, int threads, int flags);

    [DllImport("typefly_asr.dll", CharSet = CharSet.Ansi)]
    private static extern int tfasr_run(IntPtr ctx, float[] pcm, int samples, string lang, [MarshalAs(UnmanagedType.LPUTF8Str)] string prompt, int audioCtx, byte[] output, int capacity);

    [DllImport("typefly_asr.dll")]
    private static extern void tfasr_free(IntPtr ctx);

#if BUBBLE_TEST
    /// 测试用：读 16 kHz 单声道 16 位 wav，识别，只写时长、字数、耗时（和识别出的字，测试文件里看准不准；正式版不写字）
    /// 测试版：用指定的模型文件（不在用户的模型文件夹里时）
    internal static void UseModelForTest(string modelPath)
    {
        lock (Gate) { UseRightDll(); if (ctx == IntPtr.Zero) ctx = tfasr_load(modelPath, Threads, Flags); }
    }

    public static void Test(string modelPath, string outFile, string[] wavs)
    {
        var log = new StringBuilder();
        UseRightDll();
        var sw = System.Diagnostics.Stopwatch.StartNew();
        ctx = tfasr_load(modelPath, Threads, Flags);
        log.AppendLine($"load {sw.ElapsedMilliseconds} ms threads={Threads} fa={Flags} avx2={System.Runtime.Intrinsics.X86.Avx2.IsSupported} ok={ctx != IntPtr.Zero}");
        foreach (var w in wavs)
        {
            var parts = w.Split('=', 2);   // ja=path
            var pcm = Trim(ReadWav(parts[1]));
            var (lang, prompt) = LanguageFor(parts[0]);
            // 用词库帮识别的试验：TYPEFLY_ASR_HINT_FILE = 一行一个词，加在提示后面
            if (Environment.GetEnvironmentVariable("TYPEFLY_ASR_HINT_FILE") is { } hf && File.Exists(hf))
            {
                var words = File.ReadAllLines(hf).Select(x => x.Trim()).Where(x => x.Length > 0 && (lang == "ja") == x.StartsWith("ja:")).Select(x => x.StartsWith("ja:") ? x[3..] : x).ToArray();
                if (words.Length > 0) prompt += (lang == "ja" ? "よく使う言葉：" : "常用词：") + string.Join(lang == "ja" ? "、" : "，", words) + (lang == "ja" ? "。" : "。");
            }
            foreach (var full in Environment.GetEnvironmentVariable("TYPEFLY_ASR_FULL") == "1" ? new[] { false, true } : new[] { false })
                for (int round = 0; round < 2; round++)
                {
                    sw.Restart();
                    var buf = new byte[16 * 1024];
                    int n = tfasr_run(ctx, pcm, pcm.Length, lang, prompt, full ? 0 : AudioCtx(pcm.Length), buf, buf.Length);
                    var text = n < 0 ? "(error)" : Encoding.UTF8.GetString(buf, 0, n).Trim();
                    log.AppendLine($"{parts[0]} {Path.GetFileName(parts[1])} audio={pcm.Length / 16000.0:0.0}s ctx={(full ? "full" : AudioCtx(pcm.Length).ToString())} run{round + 1}={sw.ElapsedMilliseconds} ms chars={text.Length}: {text}");
                }
        }
        File.WriteAllText(outFile, log.ToString());
    }

    private static float[] ReadWav(string path)
    {
        var b = File.ReadAllBytes(path);
        int pos = 12;
        while (pos + 8 <= b.Length)
        {
            var id = Encoding.ASCII.GetString(b, pos, 4);
            int size = BitConverter.ToInt32(b, pos + 4);
            if (id == "data")
            {
                var pcm = new float[size / 2];
                for (int i = 0; i < pcm.Length; i++) pcm[i] = BitConverter.ToInt16(b, pos + 8 + i * 2) / 32768f;
                return pcm;
            }
            pos += 8 + size + (size & 1);
        }
        return Array.Empty<float>();
    }
#endif
}
