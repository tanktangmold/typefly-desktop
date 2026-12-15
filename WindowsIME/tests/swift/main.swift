import Foundation
// 和 C++ 版跑同一份输入，输出同样的格式，用来对比
UserDefaults(suiteName: "typefly.enginetest")!.removePersistentDomain(forName: "typefly.enginetest")
let args = CommandLine.arguments
let e = PinyinEngine.shared
e.dictionaryURL = URL(fileURLWithPath: args[1])
e.bigramURL = URL(fileURLWithPath: args[2])
e.loadSync(); e.isLoaded = true; e.restoreLearnedPhrases()
var last: PinyinEngine.Suggestion?
var previous: String? = nil
for line in try! String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n") {
    if line.hasPrefix("#") { continue }
    if line.hasPrefix(">") {
        let i = Int(line.dropFirst().trimmingCharacters(in: .whitespaces))!
        if let s = last, i < s.candidates.count { e.learn(s.candidates[i]); print("learn \(s.candidates[i].word)") }
        continue
    }
    if line.hasPrefix("@") { previous = String(line.dropFirst(2)); continue }
    let s = e.suggest(String(line), after: previous)
    previous = nil
    last = s
    print("== \(line) | \(s.display)")
    for c in s.candidates.prefix(12) {
        print("  \(c.word) c=\(c.consumed) k=\(c.key) n=\(c.count)\(c.consumesAll ? " all" : "")\(c.isCorrection ? " fix" : "")")
    }
}
UserDefaults(suiteName: "typefly.enginetest")!.removePersistentDomain(forName: "typefly.enginetest")
