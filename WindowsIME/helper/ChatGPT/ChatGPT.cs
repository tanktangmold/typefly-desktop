using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Typefly;

/// 用 ChatGPT 订阅（Plus / Pro）的额度翻译：OpenAI 官方「Sign in with ChatGPT」的套餐额度（plan usage）流程。
/// 文档：https://developers.openai.com/siwc/token-sharing-open-source
/// 从 Shared/ChatGPT.swift（凭证、刷新、/v1/responses、模型列表、断开）和 App/ChatGPTSignIn.swift、
/// MacIME/Sources/SettingsWindow.swift（本机回调 + 默认浏览器登录）移植。
/// 凭证、client ID、host ID 存在 %APPDATA%\Typefly\chatgpt.json，每一项都用 DPAPI（当前 Windows 用户）加密。
/// 日志里不记 token、code、要翻译的内容。
internal static class ChatGPTErrors
{
    public static TranslateException NotConnected() => new(L.T("还没连接 ChatGPT：右键任务栏的「中」› 设置 › ChatGPT 订阅"));
    public static TranslateException Reconnect() => new(L.T("ChatGPT 连接已失效：右键任务栏的「中」› 设置，重新连接 ChatGPT"));
    public static TranslateException NotEligible() => new(L.T("这个 ChatGPT 账号不能把订阅额度用在其他 App 里（需要 Plus 或 Pro）"));
    public static TranslateException UsageLimit() => new(L.T("ChatGPT 订阅额度暂时用完了，可在 chatgpt.com/settings/usage 查看"), 429);
    public static TranslateException Unavailable() => new(L.T("ChatGPT 暂时不可用，请稍后再试"));
    public static TranslateException NotGranted() => new(L.T("登录时没有允许使用 ChatGPT 订阅额度，请重新连接并允许"));
    public static TranslateException Truncated() => new(L.T("内容太长，译文被截断了：请分几段翻译"));
    public static TranslateException Interrupted() => new(L.T("ChatGPT 的回复中断了，请再试一次"));
    public static TranslateException Failed(string message) => new(L.F("ChatGPT 出错：{0}", message));
    public static TranslateException Timeout() => new(L.T("连接超时，请检查网络"));
    public static TranslateException Network() => new(L.T("连不上 AI 服务，请检查网络"));
}

/// OAuth 接口返回的错误（error / error_description）
internal sealed class ChatGPTOAuthException(string code, string? description) : Exception(code)
{
    public string Code { get; } = code;
    public string? Description { get; } = description;
}

/// 一次登录得到的凭证
internal sealed class ChatGPTTokens
{
    public string ClientId { get; set; } = "";
    public string AccessToken { get; set; } = "";
    public string RefreshToken { get; set; } = "";
    public DateTimeOffset ExpiresAt { get; set; }
    public string? Email { get; set; }
}

internal static class ChatGPTAuth
{
    public const string AuthorizeUrl = "https://auth.openai.com/api/accounts/authorize";
    public const string TokenUrl = "https://auth.openai.com/api/accounts/oauth/token";
    public const string DiscoveryUrl = "https://auth.openai.com/.well-known/openid-configuration";
    public const string Resource = "https://api.openai.com/v1";
    public const string Scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct";
    public const string AppName = "Typefly";
    public const string UsageUrl = "https://chatgpt.com/settings/usage";

    public static bool IsConnected => Load() != null;
    public static string? Email => Load()?.Email;

    // MARK: 保存：%APPDATA%\Typefly\chatgpt.json，字段都用 DPAPI 加密

    private sealed class StoredFile
    {
        public string HostIdProtected { get; set; } = "";
        public string ClientIdProtected { get; set; } = "";
        public string TokensProtected { get; set; } = "";
    }

    private sealed class State
    {
        public string? HostId;
        public string? ClientId;
        public ChatGPTTokens? Tokens;
    }

    private static readonly string FilePath = Path.Combine(Log.Folder, "chatgpt.json");
    private static readonly object Gate = new();
    private static State? cache;
    private static DateTime cacheStamp;

    /// 读当前状态：文件改过（比如另一个进程刚刷新过凭证）就重新读
    private static State Current()
    {
        lock (Gate)
        {
            DateTime stamp;
            try { stamp = File.Exists(FilePath) ? File.GetLastWriteTimeUtc(FilePath) : DateTime.MinValue; }
            catch { stamp = DateTime.MinValue; }
            if (cache != null && stamp == cacheStamp) return cache;
            var s = new State();
            try
            {
                if (File.Exists(FilePath))
                {
                    var f = JsonSerializer.Deserialize<StoredFile>(File.ReadAllText(FilePath));
                    if (f != null)
                    {
                        s.HostId = NullIfEmpty(AppSettings.Unprotect(f.HostIdProtected));
                        s.ClientId = NullIfEmpty(AppSettings.Unprotect(f.ClientIdProtected));
                        var tokens = AppSettings.Unprotect(f.TokensProtected);
                        if (tokens.Length > 0) s.Tokens = JsonSerializer.Deserialize<ChatGPTTokens>(tokens);
                    }
                }
            }
            catch (Exception e) { Log.Write($"读取 ChatGPT 连接信息失败：{e.GetType().Name}"); }
            cache = s;
            cacheStamp = stamp;
            return s;
        }
    }

    private static void Update(Action<State> change)
    {
        lock (Gate)
        {
            var s = Current();
            var next = new State { HostId = s.HostId, ClientId = s.ClientId, Tokens = s.Tokens };
            change(next);
            var f = new StoredFile
            {
                HostIdProtected = AppSettings.Protect(next.HostId ?? ""),
                ClientIdProtected = AppSettings.Protect(next.ClientId ?? ""),
                TokensProtected = next.Tokens == null ? "" : AppSettings.Protect(JsonSerializer.Serialize(next.Tokens)),
            };
            cache = next; // 写盘失败也先在内存里生效
            try
            {
                Directory.CreateDirectory(Log.Folder);
                var tmp = FilePath + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(f));
                File.Move(tmp, FilePath, true);
                cacheStamp = File.GetLastWriteTimeUtc(FilePath);
            }
            catch (Exception e) { Log.Write($"保存 ChatGPT 连接信息失败：{e.GetType().Name}"); }
        }
    }

    private static string? NullIfEmpty(string s) => s.Length == 0 ? null : s;

    /// 本设备的 host ID：第一次登录前生成，之后一直用同一个
    internal static string HostId
    {
        get
        {
            lock (Gate)
            {
                var id = Current().HostId;
                if (id != null) return id;
                id = "urn:uuid:" + Guid.NewGuid().ToString("D").ToLowerInvariant();
                Update(s => s.HostId = id);
                return id;
            }
        }
    }

    /// 第一次登录时 OpenAI 发给这个 App 的 client ID（oaiapp_…），以后登录都用它
    internal static string? IssuedClientId => Current().ClientId;

    internal static ChatGPTTokens? Load() => Current().Tokens;

    internal static void Save(ChatGPTTokens? t) => Update(s => s.Tokens = t);

    // MARK: 登录：本机开一个回调地址，用默认浏览器打开登录页

    private static readonly object SignInGate = new();
    private static CancellationTokenSource? signInCts;

    /// 完整登录流程。用户点「取消」（CancelSignIn）时安静地返回，IsConnected 仍是 false；
    /// ct 被取消时抛 OperationCanceledException；其他失败抛 TranslateException。
    /// 已有一次登录在进行时直接返回。
    public static async Task ConnectAsync(Action<string> status, CancellationToken ct)
    {
        CancellationTokenSource cts;
        lock (SignInGate)
        {
            if (signInCts != null) return;
            cts = signInCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        }
        var listener = new TcpListener(IPAddress.Loopback, 0);
        try
        {
            listener.Start();
            var port = ((IPEndPoint)listener.LocalEndpoint).Port;
            var (url, pending) = MakeAuthorization($"http://127.0.0.1:{port}/auth/callback");

            status(L.T("已在浏览器打开 ChatGPT 登录页，登录并允许后回到这里…"));
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
            catch (Exception e)
            {
                Log.Write($"打开 ChatGPT 登录页失败：{e.GetType().Name}");
                throw new TranslateException(L.T("打不开浏览器，请检查 Windows 的默认浏览器设置"));
            }

            Dictionary<string, string> callback;
            try { callback = await WaitForCallbackAsync(listener, cts.Token); }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { return; } // 用户取消
            listener.Stop();

            status(L.T("正在完成连接…"));
            try { await FinishAsync(callback, pending, cts.Token); }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { return; }
        }
        catch (SocketException e)
        {
            Log.Write($"ChatGPT 登录回调端口打不开：{e.SocketErrorCode}");
            throw ChatGPTErrors.Failed(L.T("本机回调地址打不开，请重试"));
        }
        finally
        {
            try { listener.Stop(); } catch { }
            lock (SignInGate) { if (signInCts == cts) signInCts = null; }
            cts.Dispose();
        }
    }

    /// 用户点了「取消」
    public static void CancelSignIn()
    {
        lock (SignInGate)
        {
            try { signInCts?.Cancel(); } catch (ObjectDisposedException) { }
        }
    }

    private sealed record Pending(string ClientId, bool IsRegistration, string Verifier, string State, string Nonce, string RedirectUri);

    /// 登录第一步：拼授权网址（PKCE）
    private static (string Url, Pending Pending) MakeAuthorization(string redirectUri)
    {
        var issued = IssuedClientId;
        var clientId = issued ?? "dynamic_agent_client"; // 第一次是 dynamic_agent_client，之后是发下来的 oaiapp_…
        var verifier = RandomString(32);
        var pending = new Pending(clientId, issued == null, verifier, RandomString(16), RandomString(16), redirectUri);
        var items = new List<(string, string)>
        {
            ("client_id", clientId),
            ("ext_agent_host_id", HostId),
            ("response_type", "code"),
            ("redirect_uri", redirectUri),
            ("scope", Scope),
            ("resource", Resource),
            ("state", pending.State),
            ("nonce", pending.Nonce),
            ("code_challenge", CodeChallenge(verifier)),
            ("code_challenge_method", "S256"),
        };
        if (pending.IsRegistration) items.Add(("agent_name_hint", AppName));
        return (AuthorizeUrl + "?" + FormEncode(items), pending);
    }

    /// 登录第二步：用回调里的 code 换凭证
    private static async Task<ChatGPTTokens> FinishAsync(Dictionary<string, string> q, Pending pending, CancellationToken ct)
    {
        if (!q.TryGetValue("state", out var state) || state != pending.State)
            throw ChatGPTErrors.Failed(L.T("登录回调校验失败（state 不一致），请重试"));
        if (q.TryGetValue("error", out var err))
        {
            Log.Write($"ChatGPT 登录被拒绝：{err}");
            throw err == "access_denied" ? ChatGPTErrors.NotGranted()
                : ChatGPTErrors.Failed(q.TryGetValue("error_description", out var d) && d.Length > 0 ? d : err);
        }
        if (!q.TryGetValue("code", out var code) || code.Length == 0)
            throw ChatGPTErrors.Failed(L.T("登录回调里没有 code"));

        // 第一次登录：回调带回发给这个 App 的 client ID；以后登录可能不带，带了就必须一致
        string clientId;
        q.TryGetValue("client_id", out var returned);
        if (pending.IsRegistration)
        {
            if (string.IsNullOrEmpty(returned) || returned == "dynamic_agent_client")
                throw ChatGPTErrors.Failed(L.T("注册没有完成（没收到 client ID），请重试"));
            clientId = returned;
        }
        else
        {
            if (!string.IsNullOrEmpty(returned) && returned != pending.ClientId)
                throw ChatGPTErrors.Failed(L.T("登录回调的 client ID 不一致，请重试"));
            clientId = pending.ClientId;
        }

        JsonObject json;
        try
        {
            json = await PostFormAsync(TokenUrl, new()
            {
                ("grant_type", "authorization_code"),
                ("client_id", clientId),
                ("code", code),
                ("code_verifier", pending.Verifier),
                ("redirect_uri", pending.RedirectUri),
                ("resource", Resource),
            }, ct);
        }
        catch (ChatGPTOAuthException e)
        {
            Log.Write($"ChatGPT 换取凭证失败：{e.Code}");
            throw ChatGPTErrors.Failed(string.IsNullOrEmpty(e.Description) ? e.Code : e.Description);
        }

        var access = Str(json["access_token"]);
        var refresh = Str(json["refresh_token"]);
        if (access == null || refresh == null) throw ChatGPTErrors.Failed(L.T("登录没有拿到凭证"));

        // 必须真的授予了「使用 ChatGPT 订阅额度」
        var granted = (Str(json["scope"]) ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (!granted.Contains("chatgpt.tokens.use.direct")) throw ChatGPTErrors.NotGranted();

        // ID token 直接从 OpenAI 的 token 接口通过 HTTPS 拿到；核对 nonce、aud、过期时间
        string? email = null;
        if (Str(json["id_token"]) is { } idToken && JwtClaims(idToken) is { } claims)
        {
            if (Str(claims["nonce"]) != pending.Nonce) throw ChatGPTErrors.Failed(L.T("登录校验失败（nonce 不一致）"));
            var aud = claims["aud"] switch
            {
                JsonArray a => a.Select(Str).Where(x => x != null).ToList(),
                var n when Str(n) is { } one => new List<string?> { one },
                _ => new List<string?>(),
            };
            if (!aud.Contains(clientId)) throw ChatGPTErrors.Failed(L.T("登录校验失败（aud 不一致）"));
            if (Num(claims["exp"]) is { } exp && DateTimeOffset.FromUnixTimeMilliseconds((long)(exp * 1000)) < DateTimeOffset.UtcNow)
                throw ChatGPTErrors.Failed(L.T("登录校验失败（ID token 已过期）"));
            email = Str(claims["email"]);
        }

        var tokens = new ChatGPTTokens
        {
            ClientId = clientId,
            AccessToken = access,
            RefreshToken = refresh,
            ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(Num(json["expires_in"]) ?? 3600),
            Email = email,
        };
        Update(s => { s.ClientId = clientId; s.Tokens = tokens; });
        Log.Write("ChatGPT 已连接");
        return tokens;
    }

    // MARK: 本机回调：只监听 127.0.0.1 的一次性 HTTP 服务，收 GET /auth/callback

    private static async Task<Dictionary<string, string>> WaitForCallbackAsync(TcpListener listener, CancellationToken ct)
    {
        var done = new TaskCompletionSource<Dictionary<string, string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var reg = ct.Register(() => done.TrySetCanceled(ct));
        _ = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested && !done.Task.IsCompleted)
            {
                TcpClient client;
                try { client = await listener.AcceptTcpClientAsync(ct); }
                catch { break; } // 已停止或已取消
                _ = Task.Run(() => HandleConnectionAsync(client, done, ct));
            }
        });
        return await done.Task;
    }

    private static async Task HandleConnectionAsync(TcpClient client, TaskCompletionSource<Dictionary<string, string>> done, CancellationToken ct)
    {
        using (client)
        {
            try
            {
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
                timeout.CancelAfter(TimeSpan.FromSeconds(15)); // 浏览器预连接可能一直不发请求
                var stream = client.GetStream();
                var buf = new List<byte>();
                var chunk = new byte[4096];
                while (buf.Count < 65_536)
                {
                    var n = await stream.ReadAsync(chunk, timeout.Token);
                    if (n <= 0) break;
                    buf.AddRange(chunk.AsSpan(0, n).ToArray());
                    if (Encoding.ASCII.GetString(buf.ToArray()).Contains("\r\n\r\n")) break;
                }
                var request = Encoding.UTF8.GetString(buf.ToArray());
                var firstLine = request.Split("\r\n")[0];
                var parts = firstLine.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                var target = parts.Length >= 2 ? parts[1] : "";
                var qi = target.IndexOf('?');
                var path = qi >= 0 ? target[..qi] : target;
                if (parts.Length >= 1 && parts[0] == "GET" && path == "/auth/callback")
                {
                    var query = ParseQuery(qi >= 0 ? target[(qi + 1)..] : "");
                    await RespondAsync(stream, "200 OK", Page(query.ContainsKey("code")), timeout.Token);
                    done.TrySetResult(query);
                }
                else
                {
                    await RespondAsync(stream, "404 Not Found", "", timeout.Token);
                }
            }
            catch { /* 单个连接出错不影响继续等回调 */ }
        }
    }

    private static async Task RespondAsync(NetworkStream stream, string status, string body, CancellationToken ct)
    {
        var bytes = Encoding.UTF8.GetBytes(body);
        var head = $"HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {bytes.Length}\r\nConnection: close\r\n\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head), ct);
        await stream.WriteAsync(bytes, ct);
        await stream.FlushAsync(ct);
    }

    private static string Page(bool ok)
    {
        var msg = ok ? L.T("已连接 ChatGPT，可以关掉这个页面，回到 Typefly 设置窗口。") : L.T("没有完成连接，请回到 Typefly 设置窗口重试。");
        return "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
            + "<title>Typefly</title></head><body style=\"font-family:'Segoe UI',system-ui,sans-serif;text-align:center;padding:60px 24px;color:#333\">"
            + $"<p style=\"font-size:18px\">{WebUtility.HtmlEncode(msg)}</p></body></html>";
    }

    private static Dictionary<string, string> ParseQuery(string query)
    {
        var q = new Dictionary<string, string>();
        foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = pair.IndexOf('=');
            var name = Decode(eq >= 0 ? pair[..eq] : pair);
            var value = eq >= 0 ? Decode(pair[(eq + 1)..]) : "";
            q.TryAdd(name, value); // 同名取第一个
        }
        return q;

        static string Decode(string s)
        {
            try { return Uri.UnescapeDataString(s.Replace('+', ' ')); }
            catch { return s; }
        }
    }

    // MARK: 断开连接：撤销 refresh token，清掉本地凭证（client ID 和 host ID 保留，下次登录复用）

    public static async Task DisconnectAsync()
    {
        if (Load() is { } t)
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(30));
                var doc = JsonNode.Parse(await Translator.Http.GetStringAsync(DiscoveryUrl, cts.Token)) as JsonObject;
                if (Str(doc?["revocation_endpoint"]) is { } url && Uri.TryCreate(url, UriKind.Absolute, out _))
                {
                    await PostFormAsync(url, new()
                    {
                        ("token", t.RefreshToken),
                        ("token_type_hint", "refresh_token"),
                        ("client_id", t.ClientId),
                    }, CancellationToken.None);
                }
            }
            catch (Exception e) { Log.Write($"撤销 ChatGPT 凭证失败：{e.GetType().Name}"); } // 撤销失败也清掉本地凭证；用户还可以在 ChatGPT 设置里断开
        }
        Save(null);
        Log.Write("ChatGPT 已断开");
    }

    // MARK: 自动刷新：access token 一小时过期，提前两分钟换新的；同一进程里只同时刷新一次

    private static readonly object RefreshGate = new();
    private static Task<ChatGPTTokens>? refreshing;

    internal static async Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        var t = Load() ?? throw ChatGPTErrors.NotConnected();
        if (!forceRefresh && t.ExpiresAt - DateTimeOffset.UtcNow > TimeSpan.FromSeconds(120)) return t.AccessToken;
        Task<ChatGPTTokens> task;
        lock (RefreshGate)
        {
            task = refreshing ??= Task.Run(async () =>
            {
                try { return await RefreshAsync(t); }
                finally { lock (RefreshGate) refreshing = null; }
            });
        }
        return (await task.WaitAsync(ct)).AccessToken;
    }

    private static async Task<ChatGPTTokens> RefreshAsync(ChatGPTTokens t)
    {
        try
        {
            var json = await PostFormAsync(TokenUrl, new()
            {
                ("grant_type", "refresh_token"),
                ("client_id", t.ClientId),
                ("refresh_token", t.RefreshToken),
                ("resource", Resource),
            }, CancellationToken.None);
            var access = Str(json["access_token"]) ?? throw ChatGPTErrors.Reconnect();
            var n = new ChatGPTTokens
            {
                ClientId = t.ClientId,
                AccessToken = access,
                RefreshToken = Str(json["refresh_token"]) ?? t.RefreshToken, // 每次刷新都会换新的 refresh token
                ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(Num(json["expires_in"]) ?? 3600),
                Email = t.Email,
            };
            Save(n);
            return n;
        }
        catch (ChatGPTOAuthException e)
        {
            // 另一个进程刚换过的话，用它存下的新凭证
            if (e.Code == "refresh_token_reused" && Load() is { } latest
                && latest.RefreshToken != t.RefreshToken && latest.ExpiresAt - DateTimeOffset.UtcNow > TimeSpan.FromSeconds(60))
                return latest;
            Log.Write($"ChatGPT 刷新凭证失败：{e.Code}");
            if (e.Code == "invalid_client") throw ChatGPTErrors.Failed(L.T("App 配置有误（invalid_client）"));
            // invalid_grant、refresh_token_expired 等：凭证作废，需要重新登录
            Save(null);
            throw ChatGPTErrors.Reconnect();
        }
    }

    // MARK: 工具

    private static string RandomString(int bytes) => Base64Url(RandomNumberGenerator.GetBytes(bytes));

    private static string CodeChallenge(string verifier) => Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(verifier)));

    private static string Base64Url(byte[] d) =>
        Convert.ToBase64String(d).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    private static JsonObject? JwtClaims(string jwt)
    {
        var parts = jwt.Split('.');
        if (parts.Length < 2) return null;
        var s = parts[1].Replace('-', '+').Replace('_', '/');
        while (s.Length % 4 != 0) s += "=";
        try { return JsonNode.Parse(Convert.FromBase64String(s)) as JsonObject; }
        catch { return null; }
    }

    /// application/x-www-form-urlencoded 的转义：只留 A-Z a-z 0-9 - . _ ~（+ 也要转义）
    internal static string FormEncode(IEnumerable<(string Name, string Value)> fields) =>
        string.Join("&", fields.Select(f => $"{f.Name}={Uri.EscapeDataString(f.Value)}"));

    internal static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    internal static double? Num(JsonNode? n)
    {
        if (n is not JsonValue v) return null;
        if (v.TryGetValue<double>(out var d)) return d;
        if (v.TryGetValue<long>(out var l)) return l;
        if (v.TryGetValue<int>(out var i)) return i;
        return null;
    }

    private static async Task<JsonObject> PostFormAsync(string url, List<(string, string)> fields, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(30));
        using var req = new HttpRequestMessage(HttpMethod.Post, url);
        req.Content = new ByteArrayContent(Encoding.UTF8.GetBytes(FormEncode(fields)));
        req.Content.Headers.ContentType = new MediaTypeHeaderValue("application/x-www-form-urlencoded");
        HttpResponseMessage resp;
        string raw;
        try
        {
            resp = await Translator.Http.SendAsync(req, timeout.Token);
            raw = await resp.Content.ReadAsStringAsync(timeout.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw ChatGPTErrors.Timeout(); }
        catch (HttpRequestException e)
        {
            Log.Write($"ChatGPT 登录接口网络错误：{e.HttpRequestError}");
            throw ChatGPTErrors.Network();
        }
        using (resp)
        {
            JsonObject json;
            try { json = JsonNode.Parse(raw) as JsonObject ?? new JsonObject(); }
            catch (JsonException) { json = new JsonObject(); }
            var status = (int)resp.StatusCode;
            if (status is < 200 or >= 300)
                throw new ChatGPTOAuthException(Str(json["error"]) ?? $"HTTP {status}", Str(json["error_description"]));
            return json;
        }
    }
}

/// 一次请求除了文字以外带回来的：用了几次网页搜索、引用的网页、用量（扩展的 look 请求带 tools 时用）
internal sealed class ResponseExtras
{
    public int Searches;
    public List<string> SearchStatuses { get; } = new();
    public JsonArray Sources { get; } = new();
    public JsonObject? Usage;
}

/// 调用 POST https://api.openai.com/v1/responses（这个流程只支持 Responses API，必须 store=false、stream=true）
internal static class ChatGPTClient
{
    private enum FailKind { Unauthorized, Retryable, Final }

    private sealed class Failure(FailKind kind, TranslateException? error = null) : Exception
    {
        public FailKind Kind { get; } = kind;
        public TranslateException? Error { get; } = error;
    }

    private static readonly TimeSpan IdleTimeout = TimeSpan.FromSeconds(90);

    public static Task<string> CompleteAsync(string model, string instructions, string input, CancellationToken ct) =>
        CompleteAsync(model, instructions, JsonValue.Create(input)!, ct);

    /// 翻译、润色这种短活用的推理档：先试 none；模型不收时从报错里列出的值挑 none / minimal / low 里第一个有的，
    /// 都没有就不传 reasoning。按模型记在 HKCU\Software\Typefly\QuickEffort（"" = 不传）。和 Mac 版 Shared/ChatGPT.swift 一致
    private const string EffortKey = @"Software\Typefly\QuickEffort";
    private static readonly string[] QuickEfforts = { "none", "minimal", "low" };

    internal static string? SavedEffort(string model)
    {
        try { using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(EffortKey); return k?.GetValue(model) as string; }
        catch (Exception) { return null; }
    }

    private static void SaveEffort(string model, string effort)
    {
        try { using var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(EffortKey); k.SetValue(model, effort); }
        catch (Exception) { }
    }

    /// 模型不收这一档推理：supported 是报错里列出的值
    private sealed class EffortRejected(List<string> supported) : Exception
    {
        public List<string> Supported { get; } = supported;
    }

    /// quick：翻译、润色（看截图的 look 请求按模型默认）
    public static async Task<string> CompleteAsync(string model, string instructions, JsonNode content, CancellationToken ct,
                                                   Action<string>? progress, bool quick)
    {
        if (!quick) return await CompleteAsync(model, instructions, content, ct, progress);
        var effort = SavedEffort(model) ?? "none";
        for (var tries = 0; tries < 2; tries++)
        {
            try
            {
                var text = await CompleteAsync(model, instructions, content, ct, progress, effort.Length == 0 ? null : effort);
                if (SavedEffort(model) != effort)
                {
                    SaveEffort(model, effort);
                    Log.Write($"ChatGPT 推理档：{model} 用 {(effort.Length == 0 ? "默认" : effort)}");
                }
                return text;
            }
            catch (EffortRejected e)
            {
                effort = QuickEfforts.FirstOrDefault(e.Supported.Contains) ?? "";
            }
        }
        SaveEffort(model, "");
        return await CompleteAsync(model, instructions, content, ct, progress, null);
    }

    /// content：一段文字，或者文字 + 图片的数组（扩展的 look 请求带截图）
    /// progress：一边生成一边送到目前为止的全文（翻译、润色用来先显示出来）
    public static async Task<string> CompleteAsync(string model, string instructions, JsonNode content, CancellationToken ct,
                                                   Action<string>? progress = null, string? effort = null,
                                                   JsonArray? tools = null, ResponseExtras? extras = null)
    {
        if (string.IsNullOrEmpty(model)) throw ChatGPTErrors.Failed(L.T("还没选模型：右键任务栏的「中」› 设置 › ChatGPT 订阅"));
        var forcedRefresh = false;
        for (var attempt = 0; attempt < 3; attempt++)
        {
            var tokenWatch = System.Diagnostics.Stopwatch.StartNew();
            var token = await ChatGPTAuth.AccessTokenAsync(forcedRefresh, ct);
            if (tokenWatch.ElapsedMilliseconds > 300) Log.Write($"ChatGPT 取登录凭证用了 {tokenWatch.ElapsedMilliseconds} ms");
            try
            {
                return await StreamAsync(model, instructions, content, token, progress, effort, ct, tools, extras);
            }
            catch (Failure f)
            {
                switch (f.Kind)
                {
                    case FailKind.Unauthorized when !forcedRefresh:
                        forcedRefresh = true; // access token 可能刚被撤销或过期：强制刷新一次再试
                        break;
                    case FailKind.Unauthorized:
                        ChatGPTAuth.Save(null);
                        throw ChatGPTErrors.Reconnect();
                    case FailKind.Retryable when attempt < 2:
                        await Task.Delay(TimeSpan.FromSeconds(attempt + 1), ct);
                        break;
                    case FailKind.Retryable:
                        throw ChatGPTErrors.Unavailable();
                    default:
                        throw f.Error ?? ChatGPTErrors.Unavailable();
                }
            }
        }
        throw ChatGPTErrors.Unavailable();
    }

    /// "typefly-" + 说明文字的 SHA-256 前 16 位（只是说明的指纹，不含用户打的字）
    internal static string CacheKey(string instructions) =>
        "typefly-" + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(instructions)))[..16].ToLowerInvariant();

    private static async Task<string> StreamAsync(string model, string instructions, JsonNode content, string token, Action<string>? progress, string? effort,
                                                   CancellationToken ct, JsonArray? tools = null, ResponseExtras? extras = null)
    {
        using var idle = CancellationTokenSource.CreateLinkedTokenSource(ct);
        idle.CancelAfter(IdleTimeout);
        using var req = new HttpRequestMessage(HttpMethod.Post, ChatGPTAuth.Resource + "/responses");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        var body = new JsonObject
        {
            ["model"] = model,
            ["instructions"] = instructions,
            ["input"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = content.DeepClone() }),
            ["store"] = false,
            ["stream"] = true,
            // 同一份说明用同一个缓存键：ChatGPT 后台才会复用已经算过的前缀（Codex CLI 也这么发），说明长的请求（屏幕向导）省得最多
            ["prompt_cache_key"] = CacheKey(instructions),
        };
        if (effort != null) body["reasoning"] = new JsonObject { ["effort"] = effort };
        // 扩展要的服务端工具（比如 [{"type":"web_search"}]）：原样交给接口
        if (tools != null && tools.Count > 0) body["tools"] = tools.DeepClone();
        req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");

        try
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            using var resp = await Translator.Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, idle.Token);
            long headersAt = watch.ElapsedMilliseconds, firstAt = -1;
            var status = (int)resp.StatusCode;
            await using var stream = await resp.Content.ReadAsStreamAsync(idle.Token);
            using var reader = new StreamReader(stream, Encoding.UTF8);

            if (status != 200)
            {
                Log.Write($"ChatGPT 回应 {status} 用了 {headersAt} ms");
                var raw = new StringBuilder();
                while (raw.Length <= 4000 && await reader.ReadLineAsync(idle.Token) is { } errLine) raw.Append(errLine);
                JsonObject? errJson = null;
                try { errJson = JsonNode.Parse(raw.ToString()) as JsonObject; } catch (JsonException) { }
                Log.Write($"ChatGPT 接口错误 {status}");
                if (effort != null && status == 400 && (ChatGPTAuth.Str(errJson?["error"]?["param"]) ?? "").StartsWith("reasoning", StringComparison.Ordinal))
                {
                    // 只记接口的报错（说的是参数），不含用户的文字
                    var message = ChatGPTAuth.Str(errJson?["error"]?["message"]) ?? "";
                    Log.Write($"ChatGPT 不收推理档 {effort}：{message}");
                    // 只看「Supported values are: …」后面的值（前面引号里的是被拒的那个）
                    var at = message.IndexOf("Supported values", StringComparison.OrdinalIgnoreCase);
                    var supported = System.Text.RegularExpressions.Regex.Matches(at < 0 ? "" : message[at..], "'([a-z]+)'")
                        .Select(m => m.Groups[1].Value).Where(v => v != effort).ToList();
                    throw new EffortRejected(supported);
                }
                throw Classify(status, errJson?["error"], ChatGPTAuth.Str(errJson?["detail"]));
            }

            var text = new StringBuilder();
            var completed = false;
            while (true)
            {
                idle.CancelAfter(IdleTimeout); // 一直有数据就不算超时
                var line = await reader.ReadLineAsync(idle.Token);
                if (line == null) break;
                if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
                var payload = line[5..].Trim();
                if (payload == "[DONE]") break;
                JsonObject? obj;
                try { obj = JsonNode.Parse(payload) as JsonObject; } catch (JsonException) { continue; }
                if (obj == null) continue;
                switch (ChatGPTAuth.Str(obj["type"]))
                {
                    case "response.output_text.delta":
                        if (firstAt < 0) firstAt = watch.ElapsedMilliseconds;
                        text.Append(ChatGPTAuth.Str(obj["delta"]) ?? "");
                        progress?.Invoke(text.ToString());
                        break;
                    case "response.output_item.done" when extras != null:
                        // 不存档的流式请求：完成时的 response.output 可能是空的，网页搜索要从这里数
                        if (obj["item"] is JsonObject done && ChatGPTAuth.Str(done["type"]) == "web_search_call")
                        {
                            extras.Searches++;
                            extras.SearchStatuses.Add(ChatGPTAuth.Str(done["status"]) ?? "");
                        }
                        break;
                    case "response.output_text.annotation.added" when extras != null:
                        if (obj["annotation"] is JsonObject a && ChatGPTAuth.Str(a["type"]) == "url_citation" && extras.Sources.Count < 20)
                            extras.Sources.Add(new JsonObject { ["url"] = ChatGPTAuth.Str(a["url"]), ["title"] = ChatGPTAuth.Str(a["title"]) });
                        break;
                    case "response.completed":
                        completed = true;
                        var r = obj["response"] as JsonObject;
                        if (text.Length == 0 && r != null) text.Append(OutputText(r));
                        if (extras != null && r != null) CollectExtras(r, extras);
                        if (r?["usage"] is JsonObject u)
                            AIUsage.Record("chatgpt", model, (int)(ChatGPTAuth.Num(u["input_tokens"]) ?? 0), (int)(ChatGPTAuth.Num(u["output_tokens"]) ?? 0),
                                           (int)(ChatGPTAuth.Num((u["input_tokens_details"] as JsonObject)?["cached_tokens"]) ?? 0));
                        break;
                    case "response.incomplete":
                        throw new Failure(FailKind.Final, ChatGPTErrors.Truncated());
                    case "response.failed":
                        throw Classify(0, obj["response"]?["error"], null);
                    case "error":
                        throw Classify(0, obj["error"] ?? obj, null);
                }
                if (completed) break;
            }
            // 只记用时，不记内容：连上 / 第一个字 / 全部
            Log.Write($"ChatGPT 用时：HTTP/{resp.Version} 回应 {headersAt} ms，第一个字 {firstAt} ms，完成 {watch.ElapsedMilliseconds} ms");
            if (!completed) throw new Failure(FailKind.Final, ChatGPTErrors.Interrupted());
            var result = text.ToString().Trim();
            if (result.Length == 0) throw new Failure(FailKind.Final, ChatGPTErrors.Failed(L.T("没有返回译文")));
            return result;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw ChatGPTErrors.Timeout(); }
        catch (HttpRequestException e)
        {
            Log.Write($"ChatGPT 网络错误：{e.HttpRequestError}");
            throw ChatGPTErrors.Network();
        }
        catch (IOException e)
        {
            Log.Write($"ChatGPT 网络错误：{e.GetType().Name}");
            throw ChatGPTErrors.Network();
        }
    }

    /// 网页搜索的次数、状态和引用的网页（只是网址和标题）
    private static void CollectExtras(JsonObject response, ResponseExtras extras)
    {
        if (response["usage"] is JsonObject u) extras.Usage = (JsonObject)u.DeepClone();
        if (extras.Searches > 0 || extras.Sources.Count > 0) return;   // 流式事件里已经数过了
        if (response["output"] is not JsonArray output) return;
        foreach (var item in output.OfType<JsonObject>())
        {
            if (ChatGPTAuth.Str(item["type"]) == "web_search_call")
            {
                extras.Searches++;
                extras.SearchStatuses.Add(ChatGPTAuth.Str(item["status"]) ?? "");
            }
            if (item["content"] is not JsonArray content) continue;
            foreach (var c in content.OfType<JsonObject>())
                if (c["annotations"] is JsonArray notes)
                    foreach (var a in notes.OfType<JsonObject>())
                        if (ChatGPTAuth.Str(a["type"]) == "url_citation" && extras.Sources.Count < 20)
                            extras.Sources.Add(new JsonObject { ["url"] = ChatGPTAuth.Str(a["url"]), ["title"] = ChatGPTAuth.Str(a["title"]) });
        }
    }

    /// 从完整的 response 里取文字（没收到 delta 时用）
    private static string OutputText(JsonObject response)
    {
        var sb = new StringBuilder();
        if (response["output"] is not JsonArray output) return "";
        foreach (var item in output.OfType<JsonObject>())
            if (item["content"] is JsonArray content)
                foreach (var c in content.OfType<JsonObject>())
                    if (ChatGPTAuth.Str(c["type"]) == "output_text") sb.Append(ChatGPTAuth.Str(c["text"]) ?? "");
        return sb.ToString();
    }

    /// 按文档里的错误码分类：哪些要重试、哪些要重新登录、哪些直接告诉用户
    private static Failure Classify(int status, JsonNode? errorNode, string? detail)
    {
        var err = errorNode as JsonObject;
        var code = ChatGPTAuth.Str(err?["code"]) ?? "";
        var message = ChatGPTAuth.Str(err?["message"]) ?? detail ?? $"HTTP {status}";
        if (code.Length > 0) Log.Write($"ChatGPT 错误码：{code}");
        switch (code)
        {
            case "subscription_sharing_user_not_eligible": return new(FailKind.Final, ChatGPTErrors.NotEligible());
            case "subscription_sharing_usage_limit_exceeded": return new(FailKind.Final, ChatGPTErrors.UsageLimit());
            case "subscription_sharing_usage_unavailable" or "subscription_sharing_user_unavailable": return new(FailKind.Retryable);
            // OpenAI 那边一时太忙（12-13 用户碰到一次就以为连不上、换成了 Claude）：等一下自动再试
            case "server_is_overloaded" or "server_error" or "rate_limit_exceeded_retry": return new(FailKind.Retryable);
            case "subscription_sharing_invalid_user": return new(FailKind.Unauthorized);
            case "chatpass_v2_scope_not_authorized" or "chatpass_v2_invalid_authorization_context":
                return new(FailKind.Final, ChatGPTErrors.NotGranted());
        }
        return status switch
        {
            401 => new(FailKind.Unauthorized),
            429 => new(FailKind.Final, ChatGPTErrors.UsageLimit()),
            500 or 502 or 503 or 504 => new(FailKind.Retryable),
            _ => new(FailKind.Final, ChatGPTErrors.Failed(code.Length == 0 ? message : $"{code}：{message}")),
        };
    }

    // MARK: 模型列表：只列 visibility 为 list 的

    public static async Task<List<(string Id, string Name)>> ModelsAsync(CancellationToken ct)
    {
        var token = await ChatGPTAuth.AccessTokenAsync(false, ct);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(60));
        using var req = new HttpRequestMessage(HttpMethod.Get, ChatGPTAuth.Resource + "/models");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        byte[] data;
        int status;
        try
        {
            using var resp = await Translator.Http.SendAsync(req, timeout.Token);
            status = (int)resp.StatusCode;
            data = await resp.Content.ReadAsByteArrayAsync(timeout.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw ChatGPTErrors.Timeout(); }
        catch (HttpRequestException e)
        {
            Log.Write($"ChatGPT 模型列表网络错误：{e.HttpRequestError}");
            throw ChatGPTErrors.Network();
        }
        if (status != 200)
        {
            Log.Write($"ChatGPT 模型列表错误 {status}");
            throw ChatGPTErrors.Failed(L.F("拿不到模型列表（HTTP {0}）", status));
        }

        JsonNode? json = null;
        try { json = JsonNode.Parse(data); } catch (JsonException) { }
        var all = new List<((string Id, string Name) Model, string? Visibility)>();
        foreach (var m in ModelItems(json))
        {
            var id = ChatGPTAuth.Str(m["slug"]) ?? ChatGPTAuth.Str(m["id"]) ?? ChatGPTAuth.Str(m["model"]);
            if (id == null) continue;
            var name = ChatGPTAuth.Str(m["display_name"]) ?? ChatGPTAuth.Str(m["name"]) ?? id;
            all.Add(((id, name), ChatGPTAuth.Str(m["visibility"])));
        }
        // 文档说只列 visibility 为 list 的；全被过滤掉时退回显示全部
        var listed = all.Where(x => x.Visibility == null || x.Visibility == "list").Select(x => x.Model).ToList();
        var result = listed.Count == 0 ? all.Select(x => x.Model).ToList() : listed;
        if (result.Count == 0)
        {
            // 格式没认出来：把字段名和开头一小段带出来，方便排查（模型列表里没有隐私信息）
            var keys = json is JsonObject o ? string.Join(", ", o.Select(p => p.Key).OrderBy(k => k, StringComparer.Ordinal)) : L.T("无");
            var head = Encoding.UTF8.GetString(data, 0, Math.Min(160, data.Length));
            throw ChatGPTErrors.Failed(L.F("模型列表格式不认识（字段：{0}）{1}", keys, head));
        }
        return result;
    }

    /// 模型列表可能是 {"data":[…]}、{"models":[…]}，也可能直接是数组；都兼容
    private static List<JsonObject> ModelItems(JsonNode? json)
    {
        if (json is JsonArray array) return array.OfType<JsonObject>().ToList();
        if (json is not JsonObject dict) return new();
        foreach (var key in new[] { "data", "models", "items", "results" })
            if (dict[key] is JsonArray a) return a.OfType<JsonObject>().ToList();
        // 其他字段名：取第一个「元素是对象的数组」
        foreach (var (_, value) in dict)
            if (value is JsonArray a && a.Count > 0 && a.All(x => x is JsonObject)) return a.OfType<JsonObject>().ToList();
        return new();
    }
}
