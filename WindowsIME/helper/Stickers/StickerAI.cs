using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;

namespace Typefly;

/// AI 真的画一张（和 Shared/Stickers.swift 的 StickerAI 一致）：用户在设置里填了 OpenAI 的 API Key 时，
/// 用 gpt-image 画图，费用走用户自己的 Key。
internal static class StickerAI
{
    private static string Key => ProviderPreset.Find("openai") is { } p ? AppSettings.Shared.KeyFor(p) : "";

    public static bool CanDraw => Key.Length > 0;

    /// 返回 PNG（1024×1024，透明底）
    public static async Task<byte[]> DrawAsync(string scene, string caption, CancellationToken ct)
    {
        var key = Key;
        if (key.Length == 0) throw new TranslateException(Translator.NotConfiguredMessage);
        if (!AppSettings.Shared.AIConsent)
            throw new TranslateException(L.T("请先在设置里同意把要翻译的文字发给 AI 服务（右键任务栏的「中」› 设置）"));
        var prompt =
            "A single chat sticker in a cute, bold cartoon style, with a thick white die-cut outline, on a transparent background. "
            + $"It expresses: {scene}. Include the text \"{caption}\" in big, playful hand-lettering as part of the sticker. "
            + "No other text, no frame, no watermark.";
        var body = new JsonObject
        {
            ["model"] = "gpt-image-1",
            ["prompt"] = prompt,
            ["size"] = "1024x1024",
            ["quality"] = "low",
            ["background"] = "transparent",
            ["n"] = 1,
        }.ToJsonString();
        var json = await Translator.SendAsync(() =>
        {
            var req = new HttpRequestMessage(HttpMethod.Post, "https://api.openai.com/v1/images/generations");
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            req.Content = new StringContent(body, Encoding.UTF8, "application/json");
            return req;
        }, ct);
        var b64 = (json["data"] as JsonArray)?.FirstOrDefault()?["b64_json"]?.GetValue<string>();
        if (string.IsNullOrEmpty(b64)) throw new TranslateException(L.T("接口返回内容无法解析"));
        try { return Convert.FromBase64String(b64); }
        catch (FormatException) { throw new TranslateException(L.T("接口返回内容无法解析")); }
    }
}
