using System.Diagnostics;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.Win32;

namespace Typefly;

/// 扩展：用户自己另外装的功能，装在输入法外面（第一个是「屏幕向导」TypeflyGuide.exe，见 WindowsIME/guide）。
/// 扩展不碰 AI 账号：要问 AI 时通过管道发 look 请求，这里用输入法设置里接好的 AI 服务去问，把回答（JSON）交回去。
/// 截图只经过这里转给 AI 服务，不保存、不记日志。
internal static class Extensions
{
    private static AppSettings S => AppSettings.Shared;

    /// 屏幕向导装在哪：安装屏幕向导.cmd 写在 HKCU\Software\Typefly\Guide 的 Path；没写就看默认位置
    public static string? GuidePath()
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Typefly\Guide");
            if (k?.GetValue("Path") is string p && File.Exists(p)) return p;
        }
        catch { }
        var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                "Programs", "Typefly", "Guide", "TypeflyGuide.exe");
        return File.Exists(path) ? path : null;
    }

    /// 输入法菜单里的「找不到在哪？（屏幕向导）」：装了就打开提问框，没装就说怎么装
    public static void OpenGuide()
    {
        var exe = GuidePath();
        if (exe == null)
        {
            Bubble.Show(L.T("屏幕向导还没装"),
                L.T("屏幕向导是自由输入法 Typefly的扩展，要另外装：解压 Typefly-Guide-Windows 压缩包，双击里面的「安装屏幕向导.cmd」。"), Caret.Last, 12);
            return;
        }
        try { Process.Start(new ProcessStartInfo(exe, "--ask") { UseShellExecute = false }); }
        catch (Exception e) { Log.Write($"打开屏幕向导失败：{e.Message}"); }
    }

    /// look：{system, user, image（base64 JPEG）, schema} → AI 回答的 JSON 对象
    public static async Task<string> LookAsync(string json, CancellationToken ct = default)
    {
        JsonObject? req = null;
        try { req = JsonNode.Parse(json) as JsonObject; } catch (System.Text.Json.JsonException) { }
        if (req == null) throw new TranslateException(L.T("请求格式不对"));
        string Str(string key) => req[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
        string system = Str("system"), user = Str("user"), image = Str("image");
        var schema = req["schema"] as JsonObject;
        var tools = req["tools"] as JsonArray;   // 服务端工具（[{"type":"web_search"}]）：现在只有 ChatGPT 订阅会带上
        ResponseExtras? extras = tools is { Count: > 0 } ? new ResponseExtras() : null;
        if (!S.AIConfigured) throw new TranslateException(Translator.NotConfiguredMessage);
        if (!S.AIConsent) throw new TranslateException(L.T("请先在设置里同意把内容发给 AI 服务（右键任务栏的「中」› 设置）"));
        string raw;
        switch (S.Provider)
        {
            case Provider.Claude:
                raw = await ClaudeAsync(system, user, image, schema, ct, tools, extras);
                break;
            case Provider.ChatGPT:
            {
                // 带图时内容拆成文字 + 图片（data URL）；high：看得清界面上的小字
                var content = new JsonArray(new JsonObject { ["type"] = "input_text", ["text"] = user });
                if (image.Length > 0)
                    content.Add(new JsonObject { ["type"] = "input_image", ["image_url"] = "data:image/jpeg;base64," + image, ["detail"] = "high" });
                raw = await ChatGPTClient.CompleteAsync(S.ChatGPTModel, system + "\nReturn only the JSON object.", content, ct,
                                                        tools: tools, extras: extras);
                break;
            }
            default:
                raw = await OpenAICompatibleAsync(system + "\nReturn only the JSON object.", user, image, ct);
                break;
        }
        var obj = Translator.ParseJsonObject(raw);
        if (obj == null && extras == null) throw new TranslateException(L.T("AI 的回答看不懂，再试一次？"));
        obj ??= new JsonObject { ["text"] = raw };
        if (extras != null)   // 带了工具：附上搜索了几次、引用的网页
            obj["_web"] = new JsonObject
            {
                ["searches"] = extras.Searches,
                ["statuses"] = new JsonArray(extras.SearchStatuses.Select(s => (JsonNode?)JsonValue.Create(s)).ToArray()),
                ["sources"] = extras.Sources.DeepClone(),
                ["usage"] = extras.Usage?.DeepClone(),
            };
        return obj.ToJsonString();
    }

    /// Claude 的服务端网页搜索：Claude 4.6 起用带动态筛选的版本，更老的模型（Haiku 4.5 这些）用基本版
    private static string ClaudeWebSearchType(string model) =>
        model.StartsWith("claude-haiku-4", StringComparison.Ordinal) || model.StartsWith("claude-3", StringComparison.Ordinal) ||
        model.StartsWith("claude-sonnet-4-5", StringComparison.Ordinal) || model.StartsWith("claude-opus-4-5", StringComparison.Ordinal) ||
        model.StartsWith("claude-opus-4-1", StringComparison.Ordinal) || model is "claude-sonnet-4-0" or "claude-opus-4-0"
            ? "web_search_20250305" : "web_search_20260318";

    private static async Task<string> ClaudeAsync(string system, string user, string image, JsonObject? schema, CancellationToken ct,
                                                  JsonArray? tools = null, ResponseExtras? extras = null)
    {
        var model = S.ClaudeModel;
        var fallback = !model.StartsWith("claude-haiku", StringComparison.Ordinal);
        var output = new JsonObject { ["effort"] = "low" };
        var webSearch = tools?.OfType<JsonObject>().Any(t => (t["type"] as JsonValue)?.ToString() == "web_search") == true;
        // 带网页搜索时不加 JSON 格式约束（回答里带引用）：说明里已经要求只回 JSON
        if (schema != null && !webSearch) output["format"] = new JsonObject { ["type"] = "json_schema", ["schema"] = schema.DeepClone() };
        var content = new JsonArray();
        if (image.Length > 0)
            content.Add(new JsonObject
            {
                ["type"] = "image",
                ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = "image/jpeg", ["data"] = image },
            });
        content.Add(new JsonObject { ["type"] = "text", ["text"] = user });
        var body = new JsonObject
        {
            ["model"] = model,
            ["max_tokens"] = 16000,
            ["system"] = system,
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = content }),
            ["output_config"] = output,
        };
        if (fallback) body["fallbacks"] = "default";
        if (webSearch)
            body["tools"] = new JsonArray(new JsonObject { ["type"] = ClaudeWebSearchType(model), ["name"] = "web_search", ["max_uses"] = 3 });
        var key = S.ClaudeKey;
        JsonObject json;
        var content0 = new JsonArray();   // 前面暂停（pause_turn）时回来的内容，最后一起看
        for (var round = 0; ; round++)
        {
            var payload = body.ToJsonString();
            json = await Translator.SendAsync(() =>
            {
                var req = new HttpRequestMessage(HttpMethod.Post, "https://api.anthropic.com/v1/messages");
                req.Headers.Add("x-api-key", key);
                req.Headers.Add("anthropic-version", "2026-10-21");
                if (fallback) req.Headers.Add("anthropic-beta", "server-side-fallback-2026-07-01");
                req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
                return req;
            }, ct);
            foreach (var b in (json["content"] as JsonArray ?? new JsonArray()).OfType<JsonObject>()) content0.Add(b.DeepClone());
            // 服务端搜索转了太多圈会暂停：回来的内容原样当助手的话接上，再发一次就接着做（最多再接 2 次）
            if ((json["stop_reason"] as JsonValue)?.ToString() != "pause_turn" || round >= 2) break;
            var messages = (JsonArray)body["messages"]!;
            messages.Add(new JsonObject { ["role"] = "assistant", ["content"] = json["content"]?.DeepClone() });
            if (json["container"] is JsonObject box && box["id"] is JsonValue id) body["container"] = id.ToString();
        }
        if (extras != null) ClaudeExtras(content0, json, extras);
        if (json["usage"] is JsonObject u)
        {
            int I(string k) => u[k] is JsonValue v && v.TryGetValue<int>(out var n) ? n : 0;
            AIUsage.Record("claude", (json["model"] as JsonValue)?.ToString() ?? model,
                I("input_tokens") + I("cache_creation_input_tokens") + I("cache_read_input_tokens"), I("output_tokens"));
        }
        switch ((json["stop_reason"] as JsonValue)?.ToString())
        {
            case "refusal": throw new TranslateException(L.T("AI 不肯回答这个问题"));
            case "max_tokens": throw new TranslateException(L.T("AI 的回答太长，被截断了"));
        }
        // 搜索时前面可能有「我先搜一下」这种话：只要最后一次用工具以后的文字
        var blocks = content0.OfType<JsonObject>().ToList();
        var lastTool = blocks.FindLastIndex(b => (b["type"] as JsonValue)?.ToString() is { } t && t != "text" && t != "thinking");
        var text = string.Concat(blocks.Skip(lastTool + 1)
            .Where(b => (b["type"] as JsonValue)?.ToString() == "text")
            .Select(b => (b["text"] as JsonValue)?.ToString() ?? ""));
        if (text.Length == 0) throw new TranslateException(L.T("接口返回内容无法解析"));
        return text;
    }

    /// Claude 的网页搜索：搜了几次（server_tool_use 叫 web_search 的）、找到的网页（结果和引用里的网址、标题）、用量
    private static void ClaudeExtras(JsonArray content, JsonObject json, ResponseExtras extras)
    {
        string? S(JsonNode? n) => (n as JsonValue)?.ToString();
        var seen = new HashSet<string>();
        void Add(JsonObject o)
        {
            var url = S(o["url"]);
            if (string.IsNullOrEmpty(url) || extras.Sources.Count >= 20 || !seen.Add(url)) return;
            extras.Sources.Add(new JsonObject { ["url"] = url, ["title"] = S(o["title"]) });
        }
        foreach (var b in content.OfType<JsonObject>())
        {
            switch (S(b["type"]))
            {
                case "server_tool_use" when S(b["name"]) == "web_search":
                    extras.Searches++;
                    break;
                case "web_search_tool_result":
                    // 成功时 content 是结果列表；出错时是一个对象（error_code）
                    if (b["content"] is JsonArray results)
                    {
                        extras.SearchStatuses.Add("completed");
                        foreach (var r in results.OfType<JsonObject>()) Add(r);
                    }
                    else extras.SearchStatuses.Add(S((b["content"] as JsonObject)?["error_code"]) ?? "error");
                    break;
                case "text" when b["citations"] is JsonArray cites:
                    foreach (var c in cites.OfType<JsonObject>()) Add(c);
                    break;
            }
        }
        if (json["usage"] is JsonObject u) extras.Usage = (JsonObject)u.DeepClone();
    }

    private static async Task<string> OpenAICompatibleAsync(string system, string user, string image, CancellationToken ct)
    {
        var baseUrl = S.OpenAIBaseUrl.Trim().TrimEnd('/');
        if (!Uri.TryCreate(baseUrl + "/chat/completions", UriKind.Absolute, out var url))
            throw new TranslateException(L.T("Base URL 格式不对"));
        var content = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = user });
        if (image.Length > 0)
            content.Add(new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = "data:image/jpeg;base64," + image } });
        var body = new JsonObject
        {
            ["model"] = S.OpenAIModel,
            ["messages"] = new JsonArray(
                new JsonObject { ["role"] = "system", ["content"] = system },
                new JsonObject { ["role"] = "user", ["content"] = content }),
        };
        var payload = body.ToJsonString();
        var key = S.OpenAIKey;
        var json = await Translator.SendAsync(() =>
        {
            var req = new HttpRequestMessage(HttpMethod.Post, url);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
            return req;
        }, ct);
        if (json["usage"] is JsonObject u)
        {
            int I(string k) => u[k] is JsonValue v && v.TryGetValue<int>(out var n) ? n : 0;
            AIUsage.Record("preset:" + S.Preset.Id, S.OpenAIModel, I("prompt_tokens"), I("completion_tokens"));
        }
        if (json["choices"] is not JsonArray { Count: > 0 } choices || choices[0] is not JsonObject first)
            throw new TranslateException(L.T("接口返回内容无法解析"));
        if ((first["finish_reason"] as JsonValue)?.ToString() == "length")
            throw new TranslateException(L.T("AI 的回答太长，被截断了"));
        var text = (first["message"]?["content"] as JsonValue)?.ToString();
        if (string.IsNullOrEmpty(text)) throw new TranslateException(L.T("接口返回内容无法解析"));
        return text;
    }
}
