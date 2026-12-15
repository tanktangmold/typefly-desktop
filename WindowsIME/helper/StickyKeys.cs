using System.Runtime.InteropServices;

namespace Typefly;

/// Windows 的「连按 5 次 Shift 弹出粘滞键」快捷方式（辅助功能里的设置）。
/// 只在用户自己点了设置里的按钮时关掉它：只清掉这一个快捷方式开关（SKF_HOTKEYACTIVE），粘滞键本身和其他设置都不动
internal static class StickyKeys
{
    [StructLayout(LayoutKind.Sequential)]
    private struct STICKYKEYS { public uint cbSize; public uint dwFlags; }

    private const uint SPI_GETSTICKYKEYS = 0x003A, SPI_SETSTICKYKEYS = 0x003B;
    private const uint SKF_HOTKEYACTIVE = 0x00000004;
    private const uint SPIF_UPDATEINIFILE = 0x01, SPIF_SENDCHANGE = 0x02;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SystemParametersInfo(uint action, uint param, ref STICKYKEYS value, uint winIni);

    /// 按 5 次 Shift 会不会弹出粘滞键（读不到当成会）
    public static bool HotkeyOn
    {
        get
        {
            var sk = new STICKYKEYS { cbSize = (uint)Marshal.SizeOf<STICKYKEYS>() };
            return !SystemParametersInfo(SPI_GETSTICKYKEYS, sk.cbSize, ref sk, 0) || (sk.dwFlags & SKF_HOTKEYACTIVE) != 0;
        }
    }

    public static bool TurnOffHotkey()
    {
        var sk = new STICKYKEYS { cbSize = (uint)Marshal.SizeOf<STICKYKEYS>() };
        if (!SystemParametersInfo(SPI_GETSTICKYKEYS, sk.cbSize, ref sk, 0)) return false;
        sk.dwFlags &= ~SKF_HOTKEYACTIVE;
        return SystemParametersInfo(SPI_SETSTICKYKEYS, sk.cbSize, ref sk, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);
    }
}
