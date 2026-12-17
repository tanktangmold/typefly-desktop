import AppKit
import InputMethodKit

// 输入法另开一个自己来问：新启动的进程有没有屏幕录制权限（PermissionFix）
if CommandLine.arguments.contains(PermissionFix.checkArgument) { exit(CGPreflightScreenCaptureAccess() ? 0 : 1) }

if let i = CommandLine.arguments.firstIndex(of: "--render-stickers"), i + 1 < CommandLine.arguments.count {
    SelfTest.renderStickers(to: CommandLine.arguments[i + 1])
    exit(0)
}

// 扩展（比如「屏幕向导」）借输入法的 AI 服务：请求从 stdin 进、结果从 stdout 出（Extensions.swift）
if CommandLine.arguments.contains("--ext-ai") {
    Extensions.serveAI()
    exit(0)
}

// 开发用：Typefly --settings-shot <png>：把设置面板的全部内容画成一张图（看排版、各语言文字，可加 -AppleLanguages "(en)"）
if let i = CommandLine.arguments.firstIndex(of: "--settings-shot"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { SelfTest.settingsShot(to: CommandLine.arguments[i + 1]) }
    NSApplication.shared.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--settings-selftest"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { SelfTest.settingsSelfTest(shot: CommandLine.arguments[i + 1]) }
    NSApplication.shared.run()
}

// 开发用：Typefly --english-selftest：用假的输入框按键打英文，看候选、空格纠正、回车 Tab Esc 对不对
if CommandLine.arguments.contains("--english-selftest") {
    MainActor.assumeIsolated { EnglishSelfTest.run() }
}

// 开发用：Typefly --bubble-selftest：选中只读文字的译文框（不用 AI，TF_SHOT=路径 截一张）
if CommandLine.arguments.contains("--bubble-selftest") {
    MainActor.assumeIsolated { BubbleSelfTest.run() }
}

// 开发用：Typefly --upgrade-selftest：升级清理、装完检查
if CommandLine.arguments.contains("--upgrade-selftest") {
    MainActor.assumeIsolated { UpgradeSelfTest.run() }
}

// 开发用：Typefly --voice-vocab-eval：同一组合成语音，接不接用户词各认一遍，比错字和用时（要已经有语音识别权限，用 open 启动）
if CommandLine.arguments.contains("--voice-vocab-eval") {
    MainActor.assumeIsolated { VoiceVocabulary.runEval() }
    NSApplication.shared.run()
}

// 开发用：Typefly --voice-selftest：按住右 ⌥ 说话（音量、按键、本机识别；TF_AI=1 真整理一次）
if CommandLine.arguments.contains("--voice-selftest") {
    MainActor.assumeIsolated { VoiceSelfTest.run() }
    NSApplication.shared.run()
}

// 开发用：Typefly --screenshot-selftest：截图的工具条、每种标注、合成、保存、拷贝、钉住、文字识别（用画好的假屏幕，不用录屏权限；
// TF_SHOT=文件夹 存每个工具的截图，TF_AI=1 再真翻译一次）
if CommandLine.arguments.contains("--screenshot-selftest") {
    MainActor.assumeIsolated { ScreenshotSelfTest.run() }
    NSApplication.shared.run()
}

// 开发用：Typefly --shift-selftest：单按 Shift 轮流换输入语言（不出界面）
if CommandLine.arguments.contains("--shift-selftest") {
    MainActor.assumeIsolated { ShiftSelfTest.run() }
}

// 开发用：Typefly --shortcut-selftest：⌃1…⌃9 翻译、⌃` 润色的快捷键
if CommandLine.arguments.contains("--shortcut-selftest") {
    MainActor.assumeIsolated { ShortcutSelfTest.run() }
}

// 开发用：Typefly --reply-test：真 AI 跑用户的两个回复例子（用额度，少跑）
if CommandLine.arguments.contains("--reply-test") {
    MainActor.assumeIsolated { ReplyTest.run() }
}

// 开发用：Typefly --meaning-test [--no-ai]：翻译后显示母语意思（不带 --no-ai 时用真 AI 5 次）
if CommandLine.arguments.contains("--meaning-test") {
    MainActor.assumeIsolated { MeaningTest.run() }
}

// 开发用：Typefly --settings 只打开设置面板（看界面、各语言的文字，可加 -AppleLanguages "(en)"）
if CommandLine.arguments.contains("--settings") {
    MainActor.assumeIsolated {
        // 从「自由输入法 Typefly 设置」App 打开（输入法进程没在跑）：收起面板就退出
        SettingsWindowController.shared.exitWhenHidden = CommandLine.arguments.contains("--from-settings-app")
        SettingsWindowController.shared.show()
    }
    NSApplication.shared.run()
}

// 输入法进程：系统按需启动，没有窗口，只有候选条和气泡
let connection = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String ?? "com.tank.inputmethod.Typefly_Connection"
let server = IMKServer(name: connection, bundleIdentifier: Bundle.main.bundleIdentifier)
_ = server
PinyinEngine.shared.load()
// 简体、繁體、日本語、English 几种输入方式：让系统认得新加的，第一次按默认打开
InputMode.setUp()
// 换了版本：删掉旧版留下、已经不用的设置（Upgrade.obsolete 那张表）
Upgrade.runIfNeeded()
// 电脑版免费（用户 12-15：电脑上免费、开源，引导到 iPhone 上付费）
Access.unlocked = true
NSApplication.shared.setActivationPolicy(.accessory)
// 看外文：任何 App 里选中外文连按两下 ⌘C，鼠标旁弹出中文意思（一直在看剪贴板，不只在打字时）
MainActor.assumeIsolated { ClipboardWatcher.shared.start() }
// 选中回复：任何 App 里用鼠标选中别人的话，记成对方的话（读选区的辅助功能也在这里）
MainActor.assumeIsolated { SelectionTranslator.shared.start() }
// 任何 App 里选中字按语言键（⌃1…）、连按两下 Control：译成那种语言（能改就替换，只读就弹气泡）
MainActor.assumeIsolated { SelectionShortcut.shared.startWhenTrusted() }
DebugLog.write("启动 \(AppInfo.version) 辅助功能权限 \(SelectionTranslator.trusted) 屏幕录制权限 \(CGPreflightScreenCaptureAccess())")
// 「自由输入法 Typefly 设置」App（启动台、Spotlight）点开时：输入法在跑就由它打开设置面板
DistributedNotificationCenter.default().addObserver(forName: .init("com.typefly.openSettings"), object: nil, queue: .main) { _ in
    MainActor.assumeIsolated { SettingsWindowController.shared.show() }
}
// 屏幕向导送测试按键前告诉一声：这时的双击 Control 不是用户按的
// （输入法进程从不在前面：用 deliverImmediately，免得系统攒着等它到前面才送）
final class GuideSyntheticObserver: NSObject {
    @objc func noted(_ n: Notification) { MainActor.assumeIsolated { TypeflyInputController.guideSyntheticAt = Date() } }
}
let guideSyntheticObserver = GuideSyntheticObserver()
DistributedNotificationCenter.default().addObserver(guideSyntheticObserver, selector: #selector(GuideSyntheticObserver.noted(_:)),
                                                    name: .init("com.typefly.guide.syntheticKeys"), object: nil,
                                                    suspensionBehavior: .deliverImmediately)
// 截图（⌃⌥A，设置里能改）：全局热键，不用辅助功能权限；设置 App 里改了键时重新注册
MainActor.assumeIsolated { ScreenshotHotKey.shared.register() }
DistributedNotificationCenter.default().addObserver(forName: ScreenshotHotKey.changedNote, object: nil, queue: .main) { _ in
    MainActor.assumeIsolated { ScreenshotHotKey.shared.register() }
}
MainActor.assumeIsolated { PermissionFix.resumeScreenshotIfNeeded() }
// 加载扩展：装了「屏幕向导」就在后台打开它（双击 Control、⌃⌥G 由它自己管）
Extensions.loadInstalled()
NSApplication.shared.run()
