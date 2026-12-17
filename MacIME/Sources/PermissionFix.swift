import AppKit

/// 权限：开关开着却不生效时自己处理（用户 12-18：「看着是已经添加了……每一次点的时候，它就没办法使用」）。
/// 两种原因，都不用用户懂：
/// - 屏幕录制权限只对新启动的进程生效，输入法一直在后台跑：查到新进程已经有权限，就自己重启
/// - 装过签名不同的旧版，系统设置里那条记录认的是旧版：删掉这条，再按现在这一版重新申请
enum PermissionFix {
    static let checkArgument = "--check-screen"
    private static let resumeKey = "screenshotAfterRestart"
    private static var watching = false

    /// 另开一个自己问系统（算在输入法名下）：现在重启的话，有没有屏幕录制权限。不要在主线程调
    static func screenGrantedForNewProcess() -> Bool {
        guard let exe = Bundle.main.executableURL else { return false }
        return run(exe.path, [checkArgument]) == 0
    }

    /// 删掉系统里这个输入法的这条权限记录（只删自己的；本来就没生效，删了不会更差）。不要在主线程调
    static func resetEntry(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let code = run("/usr/bin/tccutil", ["reset", service, id])
        DebugLog.write("权限：清掉旧记录 \(service)，结果 \(code)")
    }

    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// 重启输入法。系统会自己再开；没开的话由后面这句补开
    @MainActor static func restart(thenScreenshot: Bool) {
        if thenScreenshot { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: resumeKey) }
        DebugLog.write("输入法重启（接着截图 \(thenScreenshot)）")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 2; /usr/bin/pgrep -x Typefly >/dev/null || /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        exit(0)
    }

    /// 启动时：刚才是为了截图重启的，接着截
    @MainActor static func resumeScreenshotIfNeeded() {
        let d = UserDefaults.standard
        let at = d.double(forKey: resumeKey)
        guard at > 0 else { return }
        d.removeObject(forKey: resumeKey)
        guard Date().timeIntervalSince1970 - at < 20, CGPreflightScreenCaptureAccess() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { Screenshot.shared.start() } }
    }

    /// 等用户在系统设置里打开（最多 3 分钟），打开了就自己重启，不用用户退出重开
    @MainActor static func restartWhenScreenGranted() {
        guard !watching else { return }
        watching = true
        Task.detached {
            for _ in 0..<90 {
                try? await Task.sleep(for: .seconds(2))
                if screenGrantedForNewProcess() {
                    await MainActor.run { restart(thenScreenshot: false) }
                    return
                }
            }
            await MainActor.run { watching = false }
        }
    }
}
