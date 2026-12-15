namespace Typefly;

/// 没有大模型给 emoji 时：按关键词配 emoji（和 Shared/Stickers.swift 的 StickerEmoji 一致）
internal static class StickerEmoji
{
    private static readonly (string[] Keys, string[] Emoji)[] Table =
    {
        (new[] { "累", "困", "疲", "tired", "疲れ", "피곤" }, new[] { "😵‍💫", "🥱", "😮‍💨", "💤" }),
        (new[] { "开心", "高兴", "快乐", "棒", "happy", "嬉", "楽", "행복" }, new[] { "🥳", "😆", "🤩", "✨" }),
        (new[] { "谢", "感谢", "thank", "ありがと", "감사", "고마" }, new[] { "🙏", "🥰", "💐", "😊" }),
        (new[] { "晚安", "睡", "night", "おやすみ", "잘자" }, new[] { "😴", "🌙", "💤", "🛌" }),
        (new[] { "抱歉", "对不起", "sorry", "ごめん", "すみません", "미안" }, new[] { "🙇", "🥺", "😢", "🙏" }),
        (new[] { "加油", "努力", "fighting", "頑張", "화이팅" }, new[] { "💪", "🔥", "📣", "✊" }),
        (new[] { "哈哈", "笑", "lol", "haha", "ㅋㅋ" }, new[] { "🤣", "😂", "😹", "🙌" }),
        (new[] { "想你", "爱", "喜欢", "love", "好き", "사랑" }, new[] { "🥰", "💕", "😘", "🫶" }),
        (new[] { "饿", "吃", "hungry", "お腹", "배고" }, new[] { "🤤", "🍜", "🍣", "🍔" }),
        (new[] { "生气", "气死", "angry", "怒", "화나" }, new[] { "😤", "💢", "😡", "🙄" }),
        (new[] { "哭", "难过", "伤心", "sad", "悲し", "슬퍼" }, new[] { "😭", "🥲", "💧", "😢" }),
        (new[] { "好的", "收到", "ok", "了解", "알겠" }, new[] { "👌", "👍", "🫡", "✅" }),
        (new[] { "早", "morning", "おはよう", "좋은 아침" }, new[] { "☀️", "🌞", "☕", "😊" }),
        (new[] { "生日", "birthday", "誕生日", "생일" }, new[] { "🎂", "🎉", "🥳", "🎁" }),
        (new[] { "惊", "天哪", "wow", "びっくり", "대박" }, new[] { "😱", "🤯", "😳", "‼️" }),
    };

    public static string[] Pick(string text)
    {
        var lower = text.ToLowerInvariant();
        foreach (var (keys, emoji) in Table)
            if (keys.Any(k => lower.Contains(k, StringComparison.Ordinal))) return emoji;
        return new[] { "😊", "🥰", "😆", "👍" };
    }
}
