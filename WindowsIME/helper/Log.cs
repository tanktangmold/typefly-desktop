using System.Text;

namespace Typefly;

/// 日志：%APPDATA%\Typefly\ime-log.txt（log.txt 是旧的托盘翻译程序的）。只记出错和状态，不记 API Key、不记要翻译的内容、不记按键。
internal static class Log
{
    public static string Folder { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Typefly");

    private static string FilePath = Path.Combine(Folder, "ime-log.txt");
#if BUBBLE_TEST
    /// 测试程序的日志写到测试文件夹里，不混进用户自己的 ime-log.txt
    public static void UseFileForTest(string path) => FilePath = path;
#endif
    private static readonly object Gate = new();

    public static void Write(string message)
    {
        try
        {
            lock (Gate)
            {
                Directory.CreateDirectory(Folder);
                if (File.Exists(FilePath) && new FileInfo(FilePath).Length > 1_000_000) File.Delete(FilePath);
                File.AppendAllText(FilePath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff}  {message}{Environment.NewLine}", Encoding.UTF8);
            }
        }
        catch { }
    }
}
