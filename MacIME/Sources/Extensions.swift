import AppKit
import Security

// MARK: - Typefly 的扩展
//
// 扩展是单独安装的小 App，输入法本身不带，想用的人自己装（放进「应用程序」文件夹）。现在只有一个：
// 「屏幕向导」（com.tank.Typefly.Guide，代码在 MacIME/Guide）：找不到某个设置在哪时双击 Control 问一句，屏幕上圈出要点的地方。
// 输入法这边只做三件事：
// 1. 加载：输入法启动时把装好的扩展在后台打开（不出窗口），扩展的快捷键才能在任何 App 里用；
// 2. 入口：菜单栏输入法图标里的「找不到在哪？」，没装时点了看说明；
// 3. 替扩展问 AI（Typefly --ext-ai）：AI 服务的登录凭证只在输入法的钥匙串里，扩展拿不到。
// 录屏之类的权限只给扩展，输入法本身看不到屏幕。

enum Extensions {
    static let guideID = "com.tank.Typefly.Guide"
    private static let guideAsk = URL(string: "typefly-guide://ask")!

    /// 装好的屏幕向导（系统认得的位置，一般在「应用程序」或「~/应用程序」）
    static var guideApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: guideID) }

    /// 输入法启动时：扩展装了、还没在运行，就在后台打开
    static func loadInstalled() {
        guard let app = guideApp,
              NSRunningApplication.runningApplications(withBundleIdentifier: guideID).isEmpty else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = ["--background"]
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
            if let error { DebugLog.write("ext: guide not loaded: \(error.localizedDescription)") }
        }
    }

    /// 菜单里的「找不到在哪？」：打开屏幕向导的提问框；没装返回 false
    static func openGuide() -> Bool {
        guard guideApp != nil else { return false }
        NSWorkspace.shared.open(guideAsk)
        return true
    }

    // MARK: 替扩展问 AI

    /// Typefly --ext-ai：扩展从 stdin 交来请求，结果写到 stdout，都是 JSON。
    /// 请求 {"system", "user", "image"（JPEG，base64）, "schema"}；
    /// 结果 {"ok": true, "answer": {…}, "usage": {"service", "model", "input", "output"}（token 数，可能没有）} 或 {"ok": false, "error": "not_allowed | not_configured | needs_consent | failed", "message": "…"}。
    /// 只接受 Typefly 自己的扩展（和输入法同一个开发者签名）启动的请求：别的程序借不到你的 AI 账号。
    static func serveAI() {
        func reply(_ obj: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: obj) { FileHandle.standardOutput.write(data) }
        }
        guard callerIsExtension() else {
            reply(["ok": false, "error": "not_allowed", "message": "Only Typefly extensions can use this."])
            return
        }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let req = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let system = req["system"] as? String, let user = req["user"] as? String,
              let b64 = req["image"] as? String, let image = b64.isEmpty ? Data() : Data(base64Encoded: b64),
              let schema = req["schema"] as? [String: Any] else {
            reply(["ok": false, "error": "failed", "message": "bad request"])
            return
        }
        // 向导的「上网查」：[{"type": "web_search"}]（API 2 起）
        let tools = req["tools"] as? [[String: Any]]
        Access.unlocked = true
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            defer { finished.signal() }
            do {
                let answer = try await Translator().look(system: system, user: user, image: image, schema: schema, tools: tools)
                // 用量（token 数，不含任何文字）一起交回去：向导按步骤、按任务算花了多少
                var out: [String: Any] = ["ok": true, "answer": answer]
                if let usage = AIUsage.last { out["usage"] = usage }
                // 查了几次、引用了哪些网页（只有网址和标题）
                if tools != nil { out["_web"] = ChatGPTClient.lastWeb ?? ["searches": 0, "sources": [[String: String]]()] }
                reply(out)
            } catch TranslateError.notConfigured {
                reply(["ok": false, "error": "not_configured", "message": ""])
            } catch TranslateError.needsConsent {
                reply(["ok": false, "error": "needs_consent", "message": ""])
            } catch {
                reply(["ok": false, "error": "failed", "message": (error as? LocalizedError)?.errorDescription ?? error.localizedDescription])
            }
        }
        finished.wait()
    }

    /// 启动这个进程的是不是屏幕向导：和输入法同一个开发者（Team ID）签名，标识是 com.tank.Typefly.Guide
    private static func callerIsExtension() -> Bool {
        guard let team = teamID() else { return false }
        var parent: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: getppid())] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &parent) == errSecSuccess, let parent else { return false }
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(guideID)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(parent, [], requirement) == errSecSuccess
    }

    /// 输入法自己签名里的 Team ID
    private static func teamID() -> String? {
        var me: SecCode?
        var staticMe: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopySigningInformation(staticMe, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let dict = info as NSDictionary?
        else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
