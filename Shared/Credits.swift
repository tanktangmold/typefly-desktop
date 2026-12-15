import Foundation

/// 词库的来源和许可。iPhone 首页底部、Mac 设置面板「词库来源」都显示这一份；Windows 设置面板照抄同样的内容。
/// 换词库时一起改这里和 KeyboardUI/Resources 里对应的 *_LICENSE.txt。
/// 我们改过的 CC BY-SA 词库（pinyin_dict.txt、words_*.txt）连同许可说明、生成脚本另存在 docs/open-data/，需要时按同样许可公开；
/// 换词库后跑一次 tools/export_open_data.sh 更新那一份。
enum Credits {
    struct Source {
        let name: String
        let url: String
        let license: String
        let licenseURL: String
    }

    struct Group: Identifiable {
        let title: String
        let sources: [Source]
        var note: String? = nil
        var id: String { title }
    }

    private static let apache = "https://www.apache.org/licenses/LICENSE-2.0"
    private static let mit = "https://opensource.org/license/mit"
    private static let bsd3 = "https://opensource.org/license/bsd-3-clause"
    private static let bySA = "https://creativecommons.org/licenses/by-sa/4.0/"
    private static let byFR = "https://creativecommons.org/licenses/by/2.0/fr/"
    private static let cc0 = "https://creativecommons.org/publicdomain/zero/1.0/"
    private static let ipadic = "https://github.com/google/mozc/blob/master/src/data/dictionary_oss/README.txt"

    static var groups: [Group] {
        [
            Group(title: String(localized: "拼音词库", comment: "词库来源：分类名"), sources: [
                Source(name: "AOSP PinyinIME", url: "https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/",
                       license: "Apache 2.0", licenseURL: apache),
                Source(name: "jieba", url: "https://github.com/fxsjy/jieba", license: "MIT", licenseURL: mit),
                Source(name: "pinyin-data", url: "https://github.com/mozillazg/pinyin-data", license: "MIT", licenseURL: mit),
                Source(name: "phrase-pinyin-data", url: "https://github.com/mozillazg/phrase-pinyin-data", license: "MIT", licenseURL: mit),
                Source(name: "THUOCL", url: "https://github.com/thunlp/THUOCL", license: "MIT", licenseURL: mit),
                Source(name: "CC-CEDICT", url: "https://cc-cedict.org/wiki/", license: "CC BY-SA 4.0", licenseURL: bySA),
                Source(name: String(localized: "中文维基百科条目名（维基百科贡献者）", comment: "词库来源：只用了条目名"),
                       url: "https://github.com/felixonmars/fcitx5-pinyin-zhwiki", license: "CC BY-SA 4.0", licenseURL: bySA),
                Source(name: String(localized: "Tatoeba 例句统计", comment: "词库来源：只用了词的统计，没有例句"),
                       url: "https://tatoeba.org", license: "CC BY 2.0 FR", licenseURL: byFR),
            ], note: String(localized: "我们合并修改后的拼音词库按 CC BY-SA 4.0 提供。", comment: "词库来源")),
            Group(title: String(localized: "五笔码表", comment: "词库来源：分类名"), sources: [
                Source(name: "rime-wubi86-jidian", url: "https://github.com/KyleBing/rime-wubi86-jidian", license: "MIT", licenseURL: mit),
            ]),
            Group(title: String(localized: "日文词库", comment: "词库来源：分类名"), sources: [
                Source(name: "Mozc", url: "https://github.com/google/mozc", license: "BSD 3-Clause", licenseURL: bsd3),
                Source(name: "IPAdic", url: ipadic, license: "NAIST/ICOT", licenseURL: ipadic),
                Source(name: "SudachiDict", url: "https://github.com/WorksApplications/SudachiDict", license: "Apache 2.0", licenseURL: apache),
            ]),
            Group(title: String(localized: "英文、俄文、韩文、越南文、西班牙文、法文、德文词表", comment: "词库来源：分类名"), sources: [
                Source(name: "FrequencyWords (Hermit Dave, OpenSubtitles 2018)", url: "https://github.com/hermitdave/FrequencyWords",
                       license: "CC BY-SA 4.0", licenseURL: bySA),
            ], note: String(localized: "我们筛选后的词表同样按 CC BY-SA 4.0 提供。", comment: "词库来源")),
            Group(title: String(localized: "泰文词表", comment: "词库来源：分类名"), sources: [
                Source(name: "PyThaiNLP TNC", url: "https://github.com/PyThaiNLP/pythainlp", license: "CC0", licenseURL: cc0),
            ]),
        ]
    }

    /// 一类一行：分类名加粗，后面「来源 (许可)」，来源和许可都是链接
    static func line(_ g: Group) -> AttributedString {
        let items = g.sources.map { "[\($0.name)](\($0.url)) ([\($0.license)](\($0.licenseURL)))" }
        var md = "**\(g.title)** " + items.joined(separator: " · ")
        if let note = g.note { md += " " + note }
        return (try? AttributedString(markdown: md)) ?? AttributedString(md)
    }
}
