#include "EmojiWords.h"

#include <map>
#include <set>
#include <sstream>

namespace typefly {

namespace {

// 一行：词/词/… 表情 表情（照 Mac 版的表）
const char* kRaw = R"EMOJI(哈哈/哈哈哈/笑/笑死/大笑/笑い/わらい/www 😄 😂
开心/高兴/快乐/嬉しい/楽しい 😊 😄
微笑/笑顔 🙂 😊
笑哭/笑死了/爆笑 😂 🤣
哭/哭了/大哭/泣く/泣き/悲しい/难过/伤心 😭 😢
难受/委屈/つらい 🥺 😢
生气/愤怒/怒/怒る/気持ち悪い 😠 😡
无语/汗/尴尬/困る 😅 😓
害羞/恥ずかしい/照れる 😳 ☺️
惊讶/吃惊/震惊/びっくり/驚く 😮 😲
害怕/怕/怖い/恐い 😱 😨
困/困了/睡觉/晚安/眠い/おやすみ/寝る 😴 💤
累/累了/疲れた/疲れ 😩 😮‍💨
思考/想想/考虑/考える/うーん 🤔
酷/帅/クール/かっこいい 😎
亲亲/么么哒/亲/キス/ちゅ 😘 😙
爱/爱你/喜欢/好き/大好き/愛/愛してる/ラブ 😍 ❤️
心/爱心/ハート/心心 ❤️ 💕
心碎/失恋 💔
加油/がんばれ/頑張れ/頑張って/ファイト 💪 🔥
赞/点赞/厉害/棒/好棒/牛/いいね/すごい 👍 👏
好/好的/可以/ok/OK/没问题/オッケー/了解/りょうかい 👌 👍
不/不行/不要/ダメ/だめ 🙅 👎
谢谢/感谢/多谢/ありがとう/ありがとうございます/感謝 🙏 😊
拜托/求求你/お願い/お願いします/よろしく 🙏
对不起/抱歉/不好意思/ごめん/ごめんなさい/すみません/申し訳ありません 🙇 🙏
你好/嗨/哈喽/こんにちは/やあ 👋 😊
早上好/早安/おはよう/おはようございます ☀️ 👋
再见/拜拜/バイバイ/さようなら/またね 👋
鼓掌/拍手/拍手喝采 👏
庆祝/恭喜/祝贺/おめでとう/おめでとうございます 🎉 🎊
生日/生日快乐/誕生日/お誕生日 🎂 🎉
礼物/プレゼント/贈り物 🎁
新年/新年快乐/あけおめ/あけましておめでとう 🎍 🎉
圣诞/圣诞节/クリスマス 🎄 🎅
钱/有钱/お金/金 💰 💴
火/火爆/火焰/炎/燃える 🔥
太阳/晴/晴天/晴れ/太陽 ☀️
雨/下雨/雨天 🌧️ ☔
雪/下雪 ❄️ ☃️
云/多云/曇り/雲 ☁️
月亮/月/夜/夜晚 🌙
星星/星 ⭐ ✨
花/花朵/鲜花/お花 🌸 💐
樱花/桜/さくら 🌸
猫/猫咪/小猫/ねこ/ネコ 🐱 🐈
狗/狗狗/小狗/犬/いぬ/イヌ 🐶 🐕
熊猫/パンダ 🐼
猪/豚/ぶた 🐷
兔子/兔/うさぎ/ウサギ 🐰
鱼/魚/さかな 🐟
鸟/鳥/とり 🐦
吃/吃饭/饭/ご飯/ごはん/食べる 🍚 😋
饿/饿了/お腹すいた/腹減った 🤤
好吃/美味しい/おいしい/うまい 😋 👍
面/拉面/面条/ラーメン 🍜
寿司/すし 🍣
咖啡/コーヒー/カフェ ☕
茶/お茶/喝茶 🍵
啤酒/ビール/喝酒/乾杯/干杯 🍺 🍻
酒/お酒/葡萄酒/ワイン 🍷
蛋糕/ケーキ 🍰
苹果/りんご 🍎
水果/果物/フルーツ 🍓
西瓜/スイカ 🍉
汉堡/ハンバーガー 🍔
披萨/ピザ 🍕
冰淇淋/アイス 🍦
车/汽车/開車/开车/車/くるま 🚗
飞机/飛行機/ひこうき ✈️
火车/地铁/電車/新幹線 🚆 🚄
家/回家/家に帰る/うち 🏠
学校/上学 🏫
工作/上班/仕事/働く 💼
电脑/パソコン/コンピューター 💻
手机/电话/打电话/携帯/スマホ/電話 📱 📞
邮件/メール 📧
音乐/音楽/歌/唱歌 🎵 🎶
电影/映画 🎬
游戏/ゲーム 🎮
运动/スポーツ/健身 🏃 💪
足球/サッカー ⚽
篮球/バスケ 🏀
书/看书/本/読書 📖 📚
时间/時間 ⏰
等/等等/等一下/待って/ちょっと待って ⏳
快/赶紧/急/急いで ⚡
钱包/財布 👛
买/购物/買い物/ショッピング 🛍️
旅行/旅游/旅 ✈️ 🧳
拍照/照片/写真 📷
眼睛/看/目 👀
嘘/秘密/内緒 🤫
病/生病/感冒/風邪 🤒 😷
医院/病院 🏥
好运/幸运/ラッキー 🍀
成功/完成/搞定/できた/完了 ✅ 🎉
错/错误/間違い ❌
问号/疑问/为什么/なぜ/なんで ❓ 🤔
注意/警告/危险/危ない ⚠️
一百分/满分/完美/完璧/パーフェクト 💯
鬼/幽霊/お化け 👻
外星人/宇宙人 👽
机器人/ロボット 🤖
便便/うんち 💩
)EMOJI";

struct Table {
    std::map<std::string, std::vector<std::string>> words;
    std::set<std::string> emojis;
    Table() {
        std::istringstream in(kRaw);
        std::string line;
        while (std::getline(in, line)) {
            std::istringstream parts(line);
            std::string keys, e;
            if (!(parts >> keys)) continue;
            std::vector<std::string> list;
            while (parts >> e) { list.push_back(e); emojis.insert(e); }
            if (list.empty()) continue;
            size_t pos = 0;
            while (pos <= keys.size()) {
                size_t slash = keys.find('/', pos);
                std::string k = keys.substr(pos, slash == std::string::npos ? std::string::npos : slash - pos);
                if (!k.empty()) {
                    auto& v = words[k];
                    for (const auto& x : list) v.push_back(x);
                }
                if (slash == std::string::npos) break;
                pos = slash + 1;
            }
        }
    }
};

const Table& table() {
    static const Table t;
    return t;
}

}  // namespace

std::vector<std::string> emojisFor(const std::string& word) {
    auto it = table().words.find(word);
    if (it == table().words.end()) return {};
    std::vector<std::string> out;
    for (const auto& e : it->second) {
        if (out.size() >= 2) break;
        bool dup = false;
        for (const auto& o : out) dup = dup || o == e;
        if (!dup) out.push_back(e);
    }
    return out;
}

bool isEmojiCandidate(const std::string& s) { return table().emojis.count(s) > 0; }

}  // namespace typefly
