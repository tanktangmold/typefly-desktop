import AppKit

/// 开发用：Typefly --upgrade-selftest：升级清理、装完检查、一键修复（不出界面，跑完把这台 Mac 的设置放回去）
enum UpgradeSelfTest {
    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let d = UserDefaults.standard
        let g = AppGroup.defaults
        // 测试会动到的设置：先存下来，跑完放回去
        let touched = Upgrade.allObsoleteKeys + ["upgradeCleanedFor", "oldTargetsMerged", "langShortcuts", "inputLanguages", "bubbleTopLeft"]
        var saved: [String: Any?] = [:]
        for k in touched { saved[k] = d.object(forKey: k) }
        // 一键修复不能动的（存下来只为比较）
        let keep = ["learnedWords", "memWords", "provider", "aiConsent", "writingStyle", "aiUsage.v1"]
        func snapshot() -> [String: String] {
            var s: [String: String] = [:]
            for k in keep { s[k] = g.object(forKey: k).map { "\($0)" } ?? "-" }
            s["inputLanguages"] = "\(d.object(forKey: "inputLanguages") ?? "-")"
            return s
        }

        var ok = 0, total = 0
        func check(_ pass: Bool, _ what: String, _ got: String = "") {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(what)\(pass || got.isEmpty ? "" : "（得到 \(got)）")")
        }

        // 1. 表里每个旧设置都删掉；「译成」里勾过的韩文先并进输入语言
        Prefs.inputLanguages = ["pinyin", "japanese", "english"]
        for k in Upgrade.allObsoleteKeys { d.set(1, forKey: k) }
        d.set(["ja", "ko"], forKey: "targets")
        d.set(false, forKey: "oldTargetsMerged")
        let removed = Upgrade.removeObsolete()
        check(removed == Upgrade.allObsoleteKeys.count, "删掉表里的旧设置 \(Upgrade.allObsoleteKeys.count) 个", "\(removed)")
        check(Upgrade.allObsoleteKeys.allSatisfy { d.object(forKey: $0) == nil }, "旧设置一个不剩")
        check(Prefs.inputLanguages.contains("korean"), "旧版勾过的韩文先打开了再删", "\(Prefs.inputLanguages)")
        check(Upgrade.removeObsolete() == 0, "再删一次：什么都不删（删过的再删也没事）")

        // 2. 换了版本才清；清过记下版本号
        d.set("0.0.1", forKey: "upgradeCleanedFor")
        d.set(true, forKey: "translateAhead")
        Upgrade.runIfNeeded()
        check(d.object(forKey: "translateAhead") == nil && d.string(forKey: "upgradeCleanedFor") == AppInfo.version, "换了版本：启动时清掉，记下 \(AppInfo.version)")
        d.set(true, forKey: "translateAhead")
        Upgrade.runIfNeeded()
        check(d.object(forKey: "translateAhead") != nil, "同一个版本：不再清")
        d.removeObject(forKey: "translateAhead")

        // 3. 装完检查：版本、另一份
        check(Upgrade.installedVersion() == AppInfo.version, "磁盘上的版本 = 正在跑的版本", Upgrade.installedVersion() ?? "-")
        check(Upgrade.duplicates().isEmpty, "输入法文件夹里没有另一份", "\(Upgrade.duplicates())")
        let problems = Upgrade.problems()
        print("  这台 Mac 现在的问题：\(problems.isEmpty ? "没有" : problems.map(\.text).joined(separator: " / "))")
        check(!problems.contains { if case .oldVersionRunning = $0 { return true } else { return false } }, "没报「还在用旧版」")
        check(problems.contains(.noAccessibility) == !SelectionTranslator.trusted, "辅助功能权限的报法和实际一致")

        // 4. 另一份：临时放一份同 ID 的到 ~/Library/Input Methods，能找到；删掉后不再报
        let fake = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods/TypeflyUpgradeTest.app")
        try? FileManager.default.removeItem(at: fake)
        try? FileManager.default.createDirectory(at: fake.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": Bundle.main.bundleIdentifier ?? "", "CFBundlePackageType": "APPL"]
        info.write(to: fake.appendingPathComponent("Contents/Info.plist"), atomically: true)
        check(Upgrade.duplicates().contains(fake.path), "装了两份：找得到另一份", "\(Upgrade.duplicates())")
        try? FileManager.default.removeItem(at: fake)
        check(Upgrade.duplicates().isEmpty, "删掉另一份：不再报")

        // 5. 一键修复：快捷键回默认、框位置忘掉、旧设置删掉；常用词、AI、输入语言不动
        Shortcuts.set(Shortcut(keyCode: 14, mods: [.control, .option]), for: "ja")
        d.set(["dx": 1, "dy": 2, "screen": "x"], forKey: "bubbleTopLeft")
        d.set(true, forKey: "shortcutTip")
        let before = snapshot()
        let r = Upgrade.repair()
        print("  修了：" + r.done.joined(separator: " / "))
        check(Shortcuts.key(for: "ja") == .control(2), "快捷键恢复默认（日文 ⌃2）", Shortcuts.key(for: "ja")?.label ?? "-")
        check(d.object(forKey: "bubbleTopLeft") == nil, "译文框位置忘掉")
        check(d.object(forKey: "shortcutTip") == nil, "旧设置删掉")
        check(!r.needsRestart, "开发时跑：不重启输入法")
        let after = snapshot()
        check(before == after, "常用词、AI 服务、说话风格、用量、输入语言都没动",
              after.filter { before[$0.key] != $0.value }.keys.sorted().joined(separator: ","))

        print("升级清理和修复 \(ok)/\(total)")
        for (k, v) in saved { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        exit(ok == total ? 0 : 1)
    }
}
