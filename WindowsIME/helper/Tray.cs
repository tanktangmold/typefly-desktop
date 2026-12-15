namespace Typefly;

/// 版本号。0.8.15：查「还在用 0.5.2 以前输入法的程序」（只写日志）删了，换成自检（Health）里的「程序里还是旧版输入法」
/// 0.8.3：托盘里的紫色图标去掉了（和任务栏右下角的「中 / 英」重复，用户看到两个图标）；设置、换语言都点「中 / 英」，
/// 用别的输入法时从开始菜单「自由输入法 Typefly 设置」打开
internal static class Tray
{
    public static string Version
    {
        get { var v = typeof(Tray).Assembly.GetName().Version; return v == null ? "" : $"{v.Major}.{v.Minor}.{v.Build}"; }
    }
}
