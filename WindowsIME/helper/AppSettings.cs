using System.Windows.Forms;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

namespace Typefly;

internal enum Provider { Claude, ChatGPT, OpenAICompatible }

internal enum Tone { Casual, Formal }

/// 「其他服务商」里的预设（和 Shared/Settings.swift 的 ProviderPreset 一致）：都是 OpenAI 兼容接口
internal sealed record ProviderPreset(string Id, string Name, string BaseUrl, string DefaultModel, string KeyUrl)
{
    public static readonly ProviderPreset[] All =
    {
        new("openai", "OpenAI（API Key）", "https://api.openai.com/v1", "", "https://platform.openai.com/api-keys"),
        new("gemini", "Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "", "https://aistudio.google.com/apikey"),
        new("deepseek", "DeepSeek 深度求索", "https://api.deepseek.com/v1", "deepseek-chat", "https://platform.deepseek.com/api_keys"),
        new("qwen", "通义千问（阿里云百炼）", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus", "https://bailian.console.aliyun.com/"),
        new("kimi", "Kimi（月之暗面）", "https://api.moonshot.cn/v1", "", "https://platform.moonshot.cn/console/api-keys"),
        new("glm", "智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "", "https://open.bigmodel.cn/"),
        new("doubao", "豆包（火山方舟）", "https://ark.cn-beijing.volces.com/api/v3", "", "https://console.volcengine.com/ark"),
        new("qianfan", "文心（百度千帆）", "https://qianfan.baidubce.com/v2", "", "https://console.bce.baidu.com/qianfan/"),
        new("siliconflow", "硅基流动 SiliconFlow", "https://api.siliconflow.cn/v1", "", "https://cloud.siliconflow.cn/"),
        new("xai", "xAI Grok", "https://api.x.ai/v1", "", "https://console.x.ai/"),
        new("mistral", "Mistral", "https://api.mistral.ai/v1", "mistral-large-latest", "https://console.mistral.ai/api-keys"),
        new("groq", "Groq", "https://api.groq.com/openai/v1", "", "https://console.groq.com/keys"),
        new("openrouter", "OpenRouter（多家模型）", "https://openrouter.ai/api/v1", "", "https://openrouter.ai/keys"),
        new("custom", "自定义（OpenAI 兼容接口）", "", "", ""),
    };

    public static ProviderPreset? Find(string? id) => All.FirstOrDefault(p => p.Id == id);
    public bool IsCustom => Id == "custom";
    public string DisplayName => L.T(Name);

    /// 不带括号说明的短名，如「通义千问」
    public string ShortName
    {
        get
        {
            var n = DisplayName;
            foreach (var sep in new[] { "（", " (" })
                if (n.Contains(sep)) return n[..n.IndexOf(sep, StringComparison.Ordinal)];
            return n;
        }
    }
}

/// AI 设置：%APPDATA%\Typefly\settings.json。API Key 用 Windows 当前用户加密（DPAPI），别的电脑或别的账号解不开。
internal sealed class AppSettings
{

    public Provider Provider { get; set; } = Provider.Claude;
    public string ClaudeKeyProtected { get; set; } = "";
    public string ClaudeModel { get; set; } = "claude-opus-5-5";
    public string PresetId { get; set; } = "deepseek";
    public Dictionary<string, string> PresetKeysProtected { get; set; } = new();
    public Dictionary<string, string> PresetModels { get; set; } = new();
    public string CustomBaseUrl { get; set; } = "";
    public string ChatGPTModel { get; set; } = "";
    /// 用户同意把要翻译的文字发给所选的 AI 服务商
    public bool AIConsent { get; set; }
    public Tone Tone { get; set; } = Tone.Casual;
    /// 其他服务商的单价（每 100 万 tokens）：[输入, 输出]，和币种
    public Dictionary<string, double[]> Prices { get; set; } = new();
    public Dictionary<string, string> PriceCurrency { get; set; } = new();

    public static readonly (string Id, string Name, string Note)[] ClaudeModels =
    {
        ("claude-opus-5-5", "Claude Opus 5.5", "质量最好"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5", "均衡"),
        ("claude-haiku-5-5", "Claude Haiku 5.5", "最快最便宜"),
    };

    [JsonIgnore]
    public string ClaudeKey
    {
        get => Unprotect(ClaudeKeyProtected);
        set => ClaudeKeyProtected = Protect(value.Trim());
    }

    [JsonIgnore] public ProviderPreset Preset => ProviderPreset.Find(PresetId) ?? ProviderPreset.All[2];

    public string KeyFor(ProviderPreset p) => PresetKeysProtected.TryGetValue(p.Id, out var v) ? Unprotect(v) : "";
    public void SetKey(ProviderPreset p, string key) => PresetKeysProtected[p.Id] = Protect(key.Trim());
    public string ModelFor(ProviderPreset p) => PresetModels.TryGetValue(p.Id, out var m) ? m : p.DefaultModel;
    public void SetModel(ProviderPreset p, string model) => PresetModels[p.Id] = model.Trim();

    [JsonIgnore] public string OpenAIBaseUrl => Preset.IsCustom ? CustomBaseUrl : Preset.BaseUrl;
    [JsonIgnore] public string OpenAIKey => KeyFor(Preset);
    [JsonIgnore] public string OpenAIModel => ModelFor(Preset);

    /// 选的 AI 服务填好了（Key、模型都有）
    [JsonIgnore]
    public bool AIConfigured => Provider switch
    {
        Provider.Claude => ClaudeKey.Length > 0,
        Provider.ChatGPT => ChatGPTAuth.IsConnected && ChatGPTModel.Length > 0,
        _ => OpenAIKey.Length > 0 && OpenAIBaseUrl.Length > 0 && OpenAIModel.Length > 0,
    };

    /// 设置页里显示的模型名
    [JsonIgnore]
    public string ModelTitle => Provider switch
    {
        Provider.Claude => ClaudeModels.FirstOrDefault(m => m.Id == ClaudeModel).Name ?? ClaudeModel,
        Provider.ChatGPT => ChatGPTModel.Length == 0 ? "ChatGPT" : $"ChatGPT · {ChatGPTModel}",
        _ => OpenAIModel.Length == 0 ? Preset.ShortName : $"{Preset.ShortName} · {OpenAIModel}",
    };

    // MARK: 读写

    // 文件名带 ime-：同一个文件夹里还有旧的托盘翻译程序（windows/Typefly）的 settings.json，格式不一样，不能共用
    private static readonly string FilePath = Path.Combine(Log.Folder, "ime-settings.json");
    private static readonly string OldSharedPath = Path.Combine(Log.Folder, "settings.json");
    private static readonly object Gate = new();

    private static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    // 要放在 FilePath、Gate、Json 后面：静态字段按书写顺序初始化，放前面时 Load() 看到的路径还是空的，设置每次启动都丢
    public static AppSettings Shared { get; private set; } = Load();

    private static AppSettings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath), Json) ?? new AppSettings();
            // 0.2.0–0.2.3 存在 settings.json 里：是本程序的格式（有 AIConsent）就搬过来，旧文件不动
            if (File.Exists(OldSharedPath))
            {
                var text = File.ReadAllText(OldSharedPath);
                if (System.Text.Json.Nodes.JsonNode.Parse(text) is System.Text.Json.Nodes.JsonObject o && o.ContainsKey("AIConsent"))
                {
                    var s = JsonSerializer.Deserialize<AppSettings>(text, Json) ?? new AppSettings();
                    s.Save();
                    Log.Write("设置从 settings.json 搬到 ime-settings.json");
                    return s;
                }
            }
        }
        catch (Exception e) { Log.Write($"读取设置失败，用默认设置：{e.Message}"); }
        return new AppSettings();
    }

    public void Save()
    {
        lock (Gate)
        {
            try
            {
                Directory.CreateDirectory(Log.Folder);
                var tmp = FilePath + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(this, Json));
                File.Move(tmp, FilePath, true);
            }
            catch (Exception e) { Log.Write($"保存设置失败：{e.Message}"); }
        }
    }

    // MARK: DPAPI

    public static string Protect(string plain)
    {
        if (plain.Length == 0) return "";
        try { return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(plain), null, DataProtectionScope.CurrentUser)); }
        catch { return ""; }
    }

    public static string Unprotect(string protectedText)
    {
        if (string.IsNullOrEmpty(protectedText)) return "";
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(protectedText), null, DataProtectionScope.CurrentUser)); }
        catch { return ""; }
    }
}

/// 输入法自己的设置（中文标点、输入语言和快捷键…）：放在注册表 HKCU\Software\Typefly，输入法 DLL 也读
internal static class ImePrefs
{
    private static string KeyPath = @"Software\Typefly";
#if BUBBLE_TEST
    /// 测试用：升级清理、一键修复在别的注册表键上跑，不碰用户的设置
    internal static void UseKeyForTest(string path) => KeyPath = path;
#endif

    /// 0.8.15 升级清理清单用：删掉几个注册表值，有删到的回 true
    internal static bool DeleteValues(params string[] names)
    {
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(KeyPath, writable: true);
            if (k == null) return false;
            bool any = false;
            foreach (var n in names)
                if (k.GetValue(n) != null) { k.DeleteValue(n, false); any = true; }
            return any;
        }
        catch { return false; }
    }

    /// 0.8.15 一键修复：翻译键、润色键回到默认（打开的输入语言按列表顺序 Alt+1、Alt+2…，润色 Alt+`）
    internal static void ResetKeys()
    {
        DeleteValues("LangKeys", "HotkeyKeys", "ScreenshotKey", "VoiceKey");
        FixLangKeys();
    }

    private static object? Get(string name)
    {
        try { using var k = Registry.CurrentUser.OpenSubKey(KeyPath); return k?.GetValue(name); }
        catch { return null; }
    }

    private static void Set(string name, object value, RegistryValueKind kind)
    {
        try { using var k = Registry.CurrentUser.CreateSubKey(KeyPath); k.SetValue(name, value, kind); }
        catch (Exception e) { Log.Write($"写注册表失败 {name}：{e.Message}"); }
    }

    private static bool Flag(string name, bool def) => Get(name) is int v ? v != 0 : def;

    /// 现在打的输入语言（hans hant ja en ko…）：输入法 DLL 读写同一个值，切回程序、按键时跟着换
    public static string CurrentInputMode
    {
        get => Get("InputMode") is string v && InputLanguages.All.Any(m => m.Tag == v) ? v : (Get("MainMode") as string ?? "hans");
        set
        {
            Set("InputMode", value, RegistryValueKind.String);
            if (value != "en") Set("MainMode", value, RegistryValueKind.String);
        }
    }

    /// 「中 日 英」按钮里有哪几种（hans hant ja en ko ru vi th es fr de pt，逗号隔开）；输入法 DLL 读同一个值
    public static string[] InputModes
    {
        get
        {
            var all = InputLanguages.All.Select(m => m.Tag).ToArray();
            var list = (Get("InputModes") as string ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Where(all.Contains).Distinct().ToArray();
            return list.Length > 0 ? list : DefaultModes();
        }
        set => Set("InputModes", string.Join(",", value), RegistryValueKind.String);
    }
    /// 没选过时打开的输入语言（和输入法 DLL、iPhone、Mac 一样）：Windows「语言」列表里第一个支持的那种 + 英文；
    /// 中文、日文也带上日文。读不到列表时看界面语言
    public static string[] DefaultModes()
    {
        string native = "en";
        string[] names = Array.Empty<string>();
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(@"Control Panel\International\User Profile");
            names = k?.GetValue("Languages") as string[] ?? Array.Empty<string>();
        }
        catch { }
        if (names.Length == 0) names = new[] { System.Globalization.CultureInfo.CurrentUICulture.Name };
        foreach (var name in names)
        {
            var n = name.ToLowerInvariant();
            var lang = n.Split('-')[0];
            if (lang == "zh")
            {
                native = n.Contains("hant") || n.Contains("-tw") || n.Contains("-hk") || n.Contains("-mo") ? "zh-Hant" : "zh";
                break;
            }
            if (new[] { "ja", "ko", "ru", "vi", "th", "es", "fr", "de", "pt", "en" }.Contains(lang)) { native = lang; break; }
        }
        return native switch
        {
            "zh" => new[] { "hans", "ja", "en" },
            "zh-Hant" => new[] { "hant", "ja", "en" },
            "en" => new[] { "en" },
            _ => new[] { native, "en" },
        };
    }

    private static void SetFlag(string name, bool v) => Set(name, v ? 1 : 0, RegistryValueKind.DWord);

    /// 译成的语言：0.7.7 起 = 打开的输入语言（按翻译键排好）；输入法 DLL 也这样算
    public static List<string> Targets => LangKeyList().Select(x => x.Code).ToList();

    /// 0.7.7（用户：快捷键直接写在语言后面）：每种输入语言的翻译键。注册表 LangKeys = "hans=4:49,ja=4:50,en=4:51"（0:0 = 不用），
    /// 按输入语言记；没记的拿下一个空着的 Alt+数字（0.8.14 起；以前是 Ctrl+数字，浏览器拿它换标签页）。输入法 DLL 读同一个值、用同一套规则（tsf/Helper.cpp readLangKeys）
    private static Dictionary<string, (int Mods, int Vk)> SavedLangKeys()
    {
        var map = new Dictionary<string, (int, int)>();
        foreach (var one in (Get("LangKeys") as string ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = one.IndexOf('=');
            if (eq <= 0) continue;
            var mv = one[(eq + 1)..].Split(':');
            map[one[..eq]] = mv.Length == 2 && int.TryParse(mv[0], out var m) && int.TryParse(mv[1], out var v) ? (m, v) : (0, 0);
        }
        return map;
    }

    /// 0.8.14：新分的翻译键 = Alt+数字（Mods 4）。排顺序时 Alt+数字、Ctrl+数字（改过键的老用户）一样按数字算
    public const int DefaultMods = 4;
    private static bool DigitKey((int Mods, int Vk) k) => k.Mods is 2 or 4 && k.Vk is >= '1' and <= '9';

    /// 打开的输入语言和它的键，按键排好：Alt+1…9 按数字，别的键其次，没有键最后（同一档按输入语言列表顺序）
    public static List<(string Tag, string Code, (int Mods, int Vk) Key)> LangKeyList()
    {
        var saved = SavedLangKeys();
        var on = InputModes;
        var used = new bool[10];
        foreach (var t in on)
            if (saved.TryGetValue(t, out var k) && DigitKey(k)) used[k.Vk - '0'] = true;
        var list = new List<(int Rank, (string, string, (int, int)) Item)>();
        int at = 0;
        foreach (var mode in InputLanguages.All)
        {
            if (!on.Contains(mode.Tag)) continue;
            if (!saved.TryGetValue(mode.Tag, out var key))
            {
                key = (0, 0);
                for (int n = 1; n <= 9; n++)
                    if (!used[n]) { used[n] = true; key = (DefaultMods, '0' + n); break; }
            }
            int rank = key.Vk == 0 ? 1000 + at : DigitKey(key) ? key.Vk - '0' : 100 + at;
            list.Add((rank, (mode.Tag, InputLanguages.Code(mode), key)));
            at++;
        }
        return list.OrderBy(x => x.Rank).Select(x => x.Item).ToList();
    }

    public static (int Mods, int Vk) LangKey(string tag) => LangKeyList().FirstOrDefault(x => x.Tag == tag).Key;

    /// 把现在算出来的键都记下来（打开、关掉一种语言之前先记：别的语言的号不变）
    public static void FixLangKeys(string? drop = null)
    {
        var saved = SavedLangKeys();
        foreach (var x in LangKeyList()) saved[x.Tag] = x.Key;
        if (drop != null) saved.Remove(drop);   // 关掉的语言把号让出来
        foreach (var t in saved.Keys.ToList())
            if (!InputModes.Contains(t) && t != drop) saved.Remove(t);
        Set("LangKeys", string.Join(",", saved.Select(kv => $"{kv.Key}={kv.Value.Mods}:{kv.Value.Vk}")), RegistryValueKind.String);
    }

    /// 改一种语言的键；别的语言、润色用了同一个键的改成不用（一个键只做一件事）
    public static void SetLangKey(string tag, (int Mods, int Vk) key)
    {
        FixLangKeys();
        var saved = SavedLangKeys();
        if (key.Vk != 0)
        {
            foreach (var t in saved.Keys.ToList())
                if (t != tag && saved[t] == key) saved[t] = (0, 0);
            var keys = Hotkeys;
            if (keys[9] == key) { keys[9] = (0, 0); Hotkeys = keys; }
            if (ScreenshotKey == key) SetScreenshotKey((0, 0));   // 0.9.3：一个键只做一件事
            VoiceKeyYield(key);
        }
        saved[tag] = key;
        Set("LangKeys", string.Join(",", saved.Select(kv => $"{kv.Key}={kv.Value.Mods}:{kv.Value.Vk}")), RegistryValueKind.String);
    }

    /// 从旧版升上来：以前在「译成」里勾过、但没打开为输入语言的，打开（只做一次），再把键记下来
    public static bool MigrateLangKeys()
    {
        if (Get("LangKeysMigrated") is int) return false;
        var old = (Get("Targets") as string ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var modes = InputModes.ToList();
        var added = new List<string>();
        foreach (var code in old)
        {
            var tag = InputLanguages.TagFor(code);
            if (tag != null && !modes.Contains(tag)) { modes.Add(tag); added.Add(tag); }
        }
        if (added.Count > 0) InputModes = InputLanguages.All.Select(m => m.Tag).Where(modes.Contains).ToArray();
        FixLangKeys();
        Set("LangKeysMigrated", 1, RegistryValueKind.DWord);
        Log.Write($"翻译键跟着语言走：打开了 {added.Count} 种以前勾过的译成语言，键 = {string.Join(" ", LangKeyList().Select(x => $"{x.Tag}:{HotkeyText(x.Key)}"))}");
        return true;
    }

    public static bool ChinesePunctuation { get => Flag("ChinesePunctuation", true); set => SetFlag("ChinesePunctuation", value); }
    public static bool ClipboardMeaning { get => Flag("ClipboardMeaning", true); set => SetFlag("ClipboardMeaning", value); }
    /// 划词翻译：用鼠标选中外文后，旁边出「译成中文」按钮
    // 候选条（输入法 DLL 读同样的值）：默认最小的一套
    public static bool BarTranslate { get => Flag("BarTranslate", true); set => SetFlag("BarTranslate", value); }
    public static bool BarPolish { get => Flag("BarPolish", true); set => SetFlag("BarPolish", value); }
    public static bool BarKeys { get => Flag("BarKeys", false); set => SetFlag("BarKeys", value); }
    public static bool BarModes { get => Flag("BarModes", true); set => SetFlag("BarModes", value); }
    public static bool Emoji { get => Flag("Emoji", true); set => SetFlag("Emoji", value); }
    /// 12-14 用户：翻译、润色以快捷键为主，候选条上的「译」「润」按钮默认不显示（输入法 DLL 读这一项）
    public static bool BarActions { get => Flag("BarActions", false); set => SetFlag("BarActions", value); }
    /// 0.8.6 翻译后显示母语意思：译文上屏后，光标旁浮条显示它翻回母语的意思（和「显示翻译按钮」无关）
    public static bool ShowMeaning { get => Flag("ShowMeaning", true); set => SetFlag("ShowMeaning", value); }
    /// 0.9.0 按住说话：开关、按住哪个键、说完让 AI 整理。0.9.5：键能自己选（Voice.Refuse 说哪些键不行）、两种识别方式
    public static bool VoiceOn { get => Flag("VoiceOn", true); set => SetFlag("VoiceOn", value); }
    public static int VoiceKey
    {
        get => Get("VoiceKey") is int v && Voice.Refuse(v) == null ? v : 0xA5;
        set => Set("VoiceKey", value, RegistryValueKind.DWord);
    }

    /// 改按住说话的键：翻译键、润色键、截图键里用了同一个键的改成不用（一个键只做一件事）
    public static void SetVoiceKey(int vk)
    {
        foreach (var x in LangKeyList().Where(x => x.Key.Vk == vk)) SetLangKey(x.Tag, (0, 0));
        var keys = Hotkeys;
        if (keys[9].Vk == vk) { keys[9] = (0, 0); Hotkeys = keys; }
        if (ScreenshotKey.Vk == vk) SetScreenshotKey((0, 0));
        VoiceKey = vk;
    }

    /// 别的快捷键用上了按住说话的键：按住说话换回右 Alt
    public static void VoiceKeyYield((int Mods, int Vk) key)
    {
        if (key.Vk != 0 && key.Vk == VoiceKey && VoiceKey != 0xA5) VoiceKey = 0xA5;
    }

    /// 0.9.10 识别方式：local = 本机语音模型（默认），online = Windows 联网识别（试用，和 Win+H 同一类）。
    /// 名字不用 0.9.5–0.9.8 的 VoiceEngine（升级清理每次启动都会删它）
    public static bool VoiceOnline
    {
        get => Get("VoiceRoute") as string == "online";
        set => Set("VoiceRoute", value ? "online" : "local", RegistryValueKind.String);
    }

    /// 说完让 AI 整理一遍（默认开）
    public static bool VoicePolish
    {
        get => Flag("VoicePolish", true);
        set => SetFlag("VoicePolish", value);
    }

    /// 「常用」：打哪种语言时候选条按钮、双击 Ctrl 先译成哪种。注册表 Favorites = "zh:ja,ja:zh"（输入法 DLL 读同一个值）
    public static Dictionary<string, string> Favorites
    {
        get
        {
            var map = new Dictionary<string, string>();
            foreach (var one in (Get("Favorites") as string ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = one.Split(':');
                if (kv.Length == 2 && kv[0] != "" && kv[1] != "") map[kv[0]] = kv[1];
            }
            return map;
        }
        set => Set("Favorites", string.Join(",", value.Select(kv => $"{kv.Key}:{kv.Value}")), RegistryValueKind.String);
    }

    /// 和输入法 DLL 的 favoriteFor 一样：键号最小、和 own 不是同一种语言的那个
    public static string FavoriteFor(string own)
    {
        bool zh = own.StartsWith("zh");
        foreach (var x in LangKeyList())
            if (x.Code != own && !(zh && x.Code.StartsWith("zh"))) return x.Code;
        return zh ? "" : MeaningLanguage;
    }

    /// 翻译、润色快捷键：0.7.7 起只用 9 = 润色（翻译键跟着语言走，见 LangKeys）。Mods：1 Shift 2 Ctrl 4 Alt；Vk 0 = 不用。
    /// 输入法 DLL 读同一个值 HotkeyKeys = "4:49,4:50,…,4:192"；没改过 = 润色 Alt+`（0.8.14 起，和翻译键一样用 Alt）
    public static (int Mods, int Vk)[] Hotkeys
    {
        get
        {
            var keys = Enumerable.Range(0, 10).Select(i => (DefaultMods, i < 9 ? '1' + i : (int)Keys.Oemtilde)).ToArray();   // 润色默认 Alt+`
            var parts = (Get("HotkeyKeys") as string ?? "").Split(',');
            if (parts.Length == 10)
                for (int i = 0; i < 10; i++)
                {
                    var mv = parts[i].Split(':');
                    keys[i] = mv.Length == 2 && int.TryParse(mv[0], out var m) && int.TryParse(mv[1], out var v) ? (m, v) : (0, 0);
                }
            return keys;
        }
        set => Set("HotkeyKeys", string.Join(",", value.Select(k => $"{k.Mods}:{k.Vk}")), RegistryValueKind.String);
    }

    /// 0.9.3 截图键（和 Mac 1.0.79 的 ⌃⌥A 对应；用户 12-15 选的 Ctrl+Shift+A：Alt+A 是微信的、Ctrl+Alt+A 是 QQ 的）。
    /// 没改过 = Ctrl+Shift+A；"0:0" = 不用。后台程序用 RegisterHotKey 注册，改了马上重新注册
    public static readonly (int Mods, int Vk) DefaultScreenshotKey = (3, 'A');
    public static (int Mods, int Vk) ScreenshotKey
    {
        get
        {
            var mv = (Get("ScreenshotKey") as string ?? "").Split(':');
            return mv.Length == 2 && int.TryParse(mv[0], out var m) && int.TryParse(mv[1], out var v) ? (m, v) : DefaultScreenshotKey;
        }
    }

    /// 设截图键：翻译键、润色键里用了同一个键的改成不用
    public static void SetScreenshotKey((int Mods, int Vk) key)
    {
        if (key.Vk != 0)
        {
            foreach (var x in LangKeyList().Where(x => x.Key == key)) SetLangKey(x.Tag, (0, 0));
            var keys = Hotkeys;
            if (keys[9] == key) { keys[9] = (0, 0); Hotkeys = keys; }
            VoiceKeyYield(key);
        }
        Set("ScreenshotKey", $"{key.Mods}:{key.Vk}", RegistryValueKind.String);
        Screenshot.Register();
    }

    /// 截图保存到哪（默认桌面）
    /// 0.9.5 截图开关（关了 = 截图快捷键不占用，任务栏「中」的菜单里照样能截）
    public static bool ScreenshotOn { get => Flag("ScreenshotOn", true); set => SetFlag("ScreenshotOn", value); }

    /// 0.9.5 设置面板左边的分类：记住上次停在哪一页
    public static readonly string[] SettingsPages = { "lang", "translate", "voice", "shot", "ai", "help" };
    public static string SettingsPage
    {
        get => Get("SettingsPage") is string v && Array.IndexOf(SettingsPages, v) >= 0 ? v : "lang";
        set => Set("SettingsPage", value, RegistryValueKind.String);
    }

    public static string ScreenshotFolder
    {
        get => Get("ScreenshotFolder") is string v && v.Length > 0 && Directory.Exists(v) ? v : Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        set => Set("ScreenshotFolder", value, RegistryValueKind.String);
    }

    public static (int Mods, int Vk) KeyOf(Keys keyData) => keyData == Keys.None ? (0, 0)
        : (((keyData & Keys.Shift) != 0 ? 1 : 0) | ((keyData & Keys.Control) != 0 ? 2 : 0) | ((keyData & Keys.Alt) != 0 ? 4 : 0), (int)(keyData & Keys.KeyCode));

    public static string HotkeyText((int Mods, int Vk) k)
    {
        if (k.Vk == 0) return L.T("不用");
        var s = ((k.Mods & 2) != 0 ? "Ctrl+" : "") + ((k.Mods & 4) != 0 ? "Alt+" : "") + ((k.Mods & 1) != 0 ? "Shift+" : "");
        var key = (Keys)k.Vk;
        return s + (k.Vk is >= '0' and <= '9' or >= 'A' and <= 'Z' ? ((char)k.Vk).ToString()
                    : key == Keys.Oemtilde ? "`"
                    : key is >= Keys.F1 and <= Keys.F24 ? key.ToString()
                    : key is >= Keys.NumPad0 and <= Keys.NumPad9 ? "Num" + (k.Vk - (int)Keys.NumPad0)
                    : key.ToString());
    }
    /// 英文打字出单词候选、空格纠正拼错（输入法 DLL 读这一项；关了字母直接打出去）
    public static bool EnglishWords { get => Flag("EnglishWords", true); set => SetFlag("EnglishWords", value); }
    public static bool SelectionReply { get => Flag("SelectionReply", true); set => SetFlag("SelectionReply", value); }
    /// 0 小 1 中 2 大
    public static int BarSize
    {
        get => Get("BarSize") is int v && v >= 0 && v <= 2 ? v : 0;
        set => Set("BarSize", Math.Clamp(value, 0, 2), RegistryValueKind.DWord);
    }
    /// 选中外文按右 Ctrl、连按两下 Ctrl+C 看意思时译成哪种中文：zh 简体 / zh-Hant 繁体（输入法 DLL 也读这一项）
    public static string MeaningLanguage
    {
        get => Get("MeaningLanguage") is string v && (v == "zh" || v == "zh-Hant") ? v : (Language.Native == "zh-Hant" ? "zh-Hant" : "zh");
        set => Set("MeaningLanguage", value, RegistryValueKind.String);
    }

    /// 0.8.1 说话风格（翻译、润色都按它；以前的「翻译语气」合进来了）。输入法 DLL 读同一个值（Ctrl+` 润色）。
    /// 选「自定义」但没贴过自己的话：当「通顺」
    public static WritingStyle Writing
    {
        get
        {
            var s = WritingStyle.Find(Get("WritingStyle") as string) ?? WritingStyle.Fallback(AppSettings.Shared.Tone);
            return s == WritingStyle.Mine && MyStyleSamples.Count == 0 ? WritingStyle.Standard : s;
        }
        set
        {
            Set("WritingStyle", value.Id, RegistryValueKind.String);
            var a = AppSettings.Shared;   // 只认语气的地方（客服回复以外的老代码）也跟着变
            if (a.Tone != value.Tone) { a.Tone = value.Tone; a.Save(); }
        }
    }

    /// 「自定义」：用户自己贴的几段话（只在这台电脑上；不自动学打过的字）
    public static List<string> MyStyleSamples
    {
        get => (Get("MyStyleSamples") as string[])?.ToList() ?? new List<string>();
        set => Set("MyStyleSamples", WritingStyle.CleanSamples(value).ToArray(), RegistryValueKind.MultiString);
    }

    /// 只做一次：以前选的「商务 · 敬语」→ 正式，「日常 · 礼貌」→ 通顺（和 Mac 的 WritingStyle.fallback 一样）；之后以新设置为准
    public static bool MigrateWritingStyle()
    {
        if (Get("WritingStyle") is string) return false;
        var s = WritingStyle.Fallback(AppSettings.Shared.Tone);
        Set("WritingStyle", s.Id, RegistryValueKind.String);
        Log.Write($"说话风格：按以前的翻译语气定成 {s.Id}");
        return true;
    }

    /// 0.8.13：意思、选中译文卡片拖到的位置（"显示器名|x,y,宽,高|左,上"，相对那块屏）；双击卡片回默认 = 删掉
    public static string? BubblePlace
    {
        get => Get("BubblePlace") as string;
        set
        {
            if (value != null) { Set("BubblePlace", value, RegistryValueKind.String); return; }
            try { using var k = Registry.CurrentUser.OpenSubKey(KeyPath, writable: true); k?.DeleteValue("BubblePlace", false); } catch { }
        }
    }

    /// 润色键怎么写（「Alt+`」；不用 = 空）：设置、帮助里的说明跟着实际的键写
    public static string PolishKeyText => Hotkeys[9].Vk == 0 ? "" : HotkeyText(Hotkeys[9]);
    public static string PolishKeyLabel => PolishKeyText is { Length: > 0 } t ? t : L.T("润色键");

    /// 翻译键总的怎么写：都是同一种「修饰键+数字」就写「Alt+数字」，键改得各不一样就写「语言键」
    public static string TranslateKeysText => KeysSummary(LangKeyList().Select(x => x.Key));

    internal static string KeysSummary(IEnumerable<(int Mods, int Vk)> all)
    {
        var keys = all.Where(k => k.Vk != 0).ToList();
        if (keys.Count > 0 && keys.All(k => k.Mods == keys[0].Mods && k.Mods != 0 && k.Vk is >= '0' and <= '9'))
            return HotkeyText((keys[0].Mods, 'X')).TrimEnd('X') + L.T("数字");
        return L.T("语言键");
    }

    /// 0.8.14（用户：Ctrl+1、2、3 在浏览器上被占用，改成 Alt）：一次性把还是老默认的键换成 Alt：
    /// LangKeys 里的 Ctrl+1…9 → Alt+1…9，润色 Ctrl+`（更早的老默认 Ctrl+0，和浏览器「恢复缩放」撞）→ Alt+`。
    /// 别的（用户自己改成的其他键）不动
    public static bool MigrateAltKeys()
    {
        try
        {
            if (Get("AltKeysMigrated") is int done && done == 1) return false;
            var (lang, hot, moved) = AltKeys(Get("LangKeys") as string, Get("HotkeyKeys") as string);
            if (lang != null) Set("LangKeys", lang, RegistryValueKind.String);
            if (hot != null) Set("HotkeyKeys", hot, RegistryValueKind.String);
            Set("AltKeysMigrated", 1, RegistryValueKind.DWord);
            Log.Write($"翻译、润色键从 Ctrl 换成 Alt：换了 {moved} 个（自己改过的键不动），键 = {string.Join(" ", LangKeyList().Select(x => $"{x.Tag}:{HotkeyText(x.Key)}"))} 润色:{PolishKeyText}");
            return true;
        }
        catch { return false; }
    }

    /// 换键的规则（不碰注册表，测试也用）：返回要写回的 LangKeys、HotkeyKeys（null = 不用改）和换了几个
    internal static (string? LangKeys, string? HotkeyKeys, int Moved) AltKeys(string? langKeys, string? hotkeyKeys)
    {
        int moved = 0;
        string? lang = null, hot = null;
        if (!string.IsNullOrEmpty(langKeys))
        {
            var parts = langKeys.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(one =>
            {
                var eq = one.IndexOf('=');
                if (eq > 0 && one[(eq + 1)..] is var mv && mv.StartsWith("2:") && int.TryParse(mv[2..], out var vk) && vk is >= '1' and <= '9')
                { moved++; return $"{one[..eq]}=4:{vk}"; }
                return one;
            }).ToList();
            if (moved > 0) lang = string.Join(",", parts);
        }
        if (hotkeyKeys?.Split(',') is { Length: 10 } list && list[9] is "2:192" or "2:48")
        {
            list[9] = "4:192";
            hot = string.Join(",", list);
            moved++;
        }
        return (lang, hot, moved);
    }

    /// 界面语言：auto / zh-Hans / zh-Hant / en / ja
    public static string UiLanguage { get => Get("UiLanguage") as string ?? "auto"; set => Set("UiLanguage", value, RegistryValueKind.String); }

    /// 最近拷贝的外文是哪种语言（3 小时内有效；15 分钟内按翻译键写成回复）
    public static string? PartnerLanguage
    {
        get
        {
            var at = Get("PartnerLanguageAt") is long t ? t : 0;
            if (DateTimeOffset.UtcNow.ToUnixTimeSeconds() - at > (PartnerFromSelection ? 15 * 60 : 3 * 3600)) return null;
            return Get("PartnerLanguage") as string;
        }
        set
        {
            Set("PartnerLanguage", value ?? "", RegistryValueKind.String);
            Set("PartnerLanguageAt", DateTimeOffset.UtcNow.ToUnixTimeSeconds(), RegistryValueKind.QWord);
            Set("PartnerSource", "copy", RegistryValueKind.String);
        }
    }

    /// 选中回复：在聊天窗口里选中了对方的话（任何语言，也可以是中文），15 分钟内打字时第一个按钮是「回复对方」，
    /// 回复用对方的语言、商务敬语。输入法 DLL 读同样的值（PartnerSource = selection 时 15 分钟有效）
    public static void SetSelectedPartner(string lang)
    {
        Set("PartnerLanguage", lang, RegistryValueKind.String);
        Set("PartnerLanguageAt", DateTimeOffset.UtcNow.ToUnixTimeSeconds(), RegistryValueKind.QWord);
        Set("PartnerSource", "selection", RegistryValueKind.String);
    }

    public static bool PartnerFromSelection => Get("PartnerSource") as string == "selection";
}

/// 打中文默认用哪个输入法（这台电脑可能还装着微信输入法、微软拼音，任务栏上也都显示「中」）
internal static class DefaultIme
{
    public const string OurClsid = "{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}";
    public const string OurTip = "0804:{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}{0D5DEE43-94B8-4925-A9ED-19D0E9D7BEED}";

    /// 默认输入法的编号；读不到返回 null
    public static string? CurrentClsid()
    {
        try
        {
            using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\CTF\Assemblies\0x00000804\{34745C63-B2F0-4784-8B67-5E12C8701A31}");
            return k?.GetValue("Default") as string;
        }
        catch { return null; }
    }

    public static bool IsOurs => string.Equals(CurrentClsid(), OurClsid, StringComparison.OrdinalIgnoreCase);

    /// 自由输入法 Typefly 已经加进了 Windows 的键盘列表（HKCU\Control Panel\International\User Profile\<语言>\0804:{CLSID}{…}）。
    /// 读不到这个列表（老系统）就当已经加了，不去催
    public static bool IsAdded()
    {
        try
        {
            using var root = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Control Panel\International\User Profile");
            if (root == null) return true;
            foreach (var lang in root.GetSubKeyNames())
            {
                using var k = root.OpenSubKey(lang);
                if (k?.GetValueNames().Any(n => n.Contains(OurClsid, StringComparison.OrdinalIgnoreCase)) == true) return true;
            }
            return false;
        }
        catch { return true; }
    }

    public static string CurrentName()
    {
        var id = CurrentClsid();
        if (id == null) return "";
        if (string.Equals(id, OurClsid, StringComparison.OrdinalIgnoreCase)) return L.T("自由输入法 Typefly");
        try
        {
            using var k = Microsoft.Win32.Registry.ClassesRoot.OpenSubKey($@"CLSID\{id}");
            return k?.GetValue("") as string ?? L.T("别的输入法");
        }
        catch { return L.T("别的输入法"); }
    }

    /// 设成默认（用户在设置面板里点的）：以后新打开的程序都用自由输入法
    public static async Task<bool> MakeOursAsync()
    {
        try
        {
            var psi = new System.Diagnostics.ProcessStartInfo("powershell.exe",
                $"-NoProfile -NonInteractive -Command \"Set-WinDefaultInputMethodOverride -InputTip '{OurTip}'\"")
            { CreateNoWindow = true, UseShellExecute = false };
            using var p = System.Diagnostics.Process.Start(psi);
            if (p == null) return false;
            await p.WaitForExitAsync();
            await Task.Delay(300);
            return IsOurs;
        }
        catch { return false; }
    }
}

/// 输入语言：只有一个键盘（和 iPhone 一样），在候选条左边的「中 日 英」、单按 Shift、任务栏图标右键菜单里换。
/// 设置里勾的几种 = 那排按钮里出现哪几个（只勾一种就不出按钮，Shift 在它和英文之间切）
internal static class InputLanguages
{
    internal sealed record Mode(string Tag, string Label);

    public static readonly Mode Hans = new("hans", "中文简体（拼音）");
    public static readonly Mode Hant = new("hant", "中文繁体（拼音）");
    public static readonly Mode Japanese = new("ja", "日文（罗马字）");
    public static readonly Mode English = new("en", "英文");
    // 一个词一个词打的：词表 + Windows 自带的拼写检查，打过的词排最前（和 Mac、iPhone 一样）
    public static readonly Mode Korean = new("ko", "韩文（两班式）");
    public static readonly Mode Russian = new("ru", "俄文（ЙЦУКЕН）");
    public static readonly Mode Vietnamese = new("vi", "越南文（Telex）");
    public static readonly Mode Thai = new("th", "泰文（Kedmanee）");
    public static readonly Mode Spanish = new("es", "西班牙文");
    public static readonly Mode French = new("fr", "法文");
    public static readonly Mode German = new("de", "德文");
    public static readonly Mode Portuguese = new("pt", "葡萄牙文");
    /// 按钮顺序：中 繁 日 英 韩 俄 越 泰 西 法 德 葡（和输入法 DLL 的 InputMode 一样）
    public static readonly Mode[] All = { Hans, Hant, Japanese, English, Korean, Russian, Vietnamese, Thai, Spanish, French, German, Portuguese };

    public static bool IsOn(Mode m) => ImePrefs.InputModes.Contains(m.Tag);
    /// 这种输入语言打出来的字是哪种语言（和译成的语言用同一套代码）
    public static string Code(Mode m) => m.Tag switch { "hans" => "zh", "hant" => "zh-Hant", var t => t };
    public static string? TagFor(string code) => code switch { "zh" => "hans", "zh-Hant" => "hant", var c => All.Any(m => m.Tag == c) ? c : null };

    /// 打开、关掉。最后一个开着的关不掉
    public static bool Set(Mode m, bool on)
    {
        var list = ImePrefs.InputModes.ToList();
        if (on && !list.Contains(m.Tag)) list.Add(m.Tag);
        if (!on)
        {
            if (list.Count <= 1 && list.Contains(m.Tag)) return false;
            list.Remove(m.Tag);
        }
        ImePrefs.InputModes = All.Select(x => x.Tag).Where(list.Contains).ToArray();
        return true;
    }
}
