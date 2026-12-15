using System.Diagnostics;
using System.Text.Json.Nodes;

namespace Typefly;

/// 开发用：ChatGPT 订阅这条路能不能用服务端网页搜索（屏幕向导「帮我做」的查资料想在后台做）。只问一次
internal static class Probe
{
    public static void WebSearch(string outFile)
    {
        var lines = new List<string>();
        try
        {
            var s = AppSettings.Shared;
            lines.Add($"provider={s.Provider} model={s.ChatGPTModel}");
            if (s.Provider == Provider.Claude)   // 设置里选的是 Claude：走 look 请求本来的路，看 _web
            {
                lines.Add($"claude model={s.ClaudeModel}");
                var look = new JsonObject
                {
                    ["system"] = "You answer with one JSON object {\"answer\": string}. Use web search for current facts.",
                    ["user"] = "Search the web: current lowest price of a one-way Sendai (SDJ) to Wuhan (WUH) flight on 2027-01-20. One short line.",
                    ["tools"] = new JsonArray(new JsonObject { ["type"] = "web_search" }),
                };
                var w = Stopwatch.StartNew();
                var reply = Extensions.LookAsync(look.ToJsonString()).GetAwaiter().GetResult();
                lines.Add($"ok in {w.ElapsedMilliseconds} ms");
                lines.Add(reply);
                return;
            }
            var t = ChatGPTAuth.Load();
            lines.Add($"chatgpt tokens: {(t == null ? "none" : "present")}");
            if (t == null || string.IsNullOrEmpty(s.ChatGPTModel)) { lines.Add("skipped: ChatGPT subscription not connected"); return; }
            // 快过期就不试：刷新会换掉正在跑的后台程序也在用的凭证
            // 设置里选的是别家时后台程序不用 ChatGPT，不会同时刷新凭证；刷新后的凭证写回文件，后台程序看到文件变了会重新读
            if (t.ExpiresAt - DateTimeOffset.UtcNow < TimeSpan.FromMinutes(3) && s.Provider == Provider.ChatGPT) { lines.Add("skipped: access token about to expire"); return; }
            var req = new JsonObject
            {
                ["system"] = "You answer with one JSON object {\"answer\": string}. Use web search for current facts.",
                ["user"] = "Search the web: current lowest price of a one-way Sendai (SDJ) to Wuhan (WUH) flight on 2027-01-20. One short line.",
                ["tools"] = new JsonArray(new JsonObject { ["type"] = "web_search" }),
            };
            // 直接走 ChatGPT 订阅（不管设置里现在选的是哪家）
            var extras = new ResponseExtras();
            var watch = Stopwatch.StartNew();
            var text = ChatGPTClient.CompleteAsync(s.ChatGPTModel, req["system"]!.ToString(), JsonValue.Create(req["user"]!.ToString())!, CancellationToken.None,
                                                   tools: (JsonArray)req["tools"]!, extras: extras).GetAwaiter().GetResult();
            lines.Add($"ok in {watch.ElapsedMilliseconds} ms; searches={extras.Searches} statuses={string.Join(",", extras.SearchStatuses)} sources={extras.Sources.Count}");
            lines.Add($"usage={extras.Usage?.ToJsonString()}");
            lines.Add($"text={text}");
            lines.Add($"sources={extras.Sources.ToJsonString()}");
        }
        catch (Exception e)
        {
            lines.Add($"failed: {e.GetType().Name}: {e.Message}");
        }
        finally
        {
            try { File.WriteAllLines(outFile, lines); } catch { }
        }
    }

    /// 开发用（0.8.6）：中→日（正式）、中→英各翻一次再回译，再回译一段长的日文。一共 5 次 AI 请求，
    /// 每次的用时、用量（ChatGPT 订阅才有）、结果写进 outFile；长的那段的回译另存 outFile + ".long.txt"（画浮条用）
    public static void Meaning(string outFile)
    {
        var lines = new List<string>();
        try
        {
            var s = AppSettings.Shared;
            lines.Add($"provider={s.Provider} model={(s.Provider == Provider.ChatGPT ? s.ChatGPTModel : s.Provider == Provider.Claude ? s.ClaudeModel : "")}");
            var zh = Language.Find("zh")!;
            string Back(string text, string tag)
            {
                var w = Stopwatch.StartNew();
                string back;
                string usage = "";
                if (s.Provider == Provider.ChatGPT)
                {
                    var extras = new ResponseExtras();
                    var effort = ChatGPTClient.SavedEffort(s.ChatGPTModel);
                    back = ChatGPTClient.CompleteAsync(s.ChatGPTModel, Translator.BackTranslatePrompt(zh.PromptName),
                        JsonValue.Create($"<text>\n{text.Trim()}\n</text>")!, CancellationToken.None, null,
                        string.IsNullOrEmpty(effort) ? null : effort, extras: extras).GetAwaiter().GetResult().Trim();
                    usage = extras.Usage?.ToJsonString() ?? "";
                }
                else back = Translator.BackTranslateAsync(text, zh, null).GetAwaiter().GetResult();
                lines.Add($"[{tag}] back in {w.ElapsedMilliseconds} ms usage={usage}");
                lines.Add($"[{tag}] back={back}");
                return back;
            }
            var cases = new (string tag, string text, string lang, Tone? tone)[]
            {
                ("ja-formal", "明天下午三点前我会把样品寄出，到了请您确认一下，有问题随时联系我。", "ja", Tone.Formal),
                ("en", "这批货下周一发，运费我们来出，到了跟我说一声。", "en", null),
            };
            foreach (var c in cases)
            {
                var w = Stopwatch.StartNew();
                var tr = Translator.TranslateAsync(c.text, Language.Find(c.lang)!, null, CancellationToken.None, null, c.tone).GetAwaiter().GetResult();
                lines.Add($"[{c.tag}] source={c.text}");
                lines.Add($"[{c.tag}] translated in {w.ElapsedMilliseconds} ms: {tr}");
                Back(tr, c.tag);
            }
            const string longJa =
                "いつも大変お世話になっております。\n先日はお忙しいところお打ち合わせのお時間をいただき、誠にありがとうございました。"
                + "ご依頼いただいておりましたサンプル三点につきまして、本日午後に発送いたしましたので、お知らせいたします。"
                + "お問い合わせ伝票番号：1234-5678-9012\n到着は明後日の午前中を予定しております。"
                + "お手数をおかけいたしますが、お受け取りの際に内容物をご確認いただき、万が一不備などございましたら、ご遠慮なくお申し付けくださいませ。"
                + "また、正式なお見積書につきましては、今週金曜日までにメールにてお送りいたします。\n今後ともどうぞよろしくお願い申し上げます。";
            var longBack = Back(longJa, "long-ja");
            File.WriteAllText(outFile + ".long.txt", longBack);
        }
        catch (Exception e)
        {
            lines.Add($"failed: {e.GetType().Name}: {e.Message}");
        }
        finally
        {
            try { File.WriteAllLines(outFile, lines); } catch { }
        }
    }
}
