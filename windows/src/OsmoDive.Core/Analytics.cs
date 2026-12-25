using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace OsmoDive.Core;

/// <summary>
/// Anonymous usage data, sent to PostHog so we can see what breaks and what is slow (the twin of Analytics.swift).
/// It never holds what the owner said, typed or saw. Only the keys and values in <see cref="Rules"/> leave the PC,
/// and only while the owner allows it. The README lists every event ("Privacy and analytics").
/// </summary>
public static class Analytics
{
    /// <summary>The PostHog project key. A public ingestion key by PostHog's design: it can only add events, never read them.
    /// A build can set its own with the MSBuild property OsmoDivePostHogKey.</summary>
    public const string ProjectKey = "phc_DoNxPSLsPmXtzX4HbZ7Z4LE4P37P7AKyo6HbkRoKbcz8";
    public static readonly Uri Endpoint = new("https://us.i.posthog.com/batch/");
    public const string PrivacyLink = "https://github.com/shreyvaughn/osmodive#privacy-and-analytics";
    public const string ToggleTitle = "Share anonymous usage data";
    public const string ToggleNote = "Sends timings, errors and which features you use. Never your words, speech, screen, app names or files.";
    public const string Notice = "OsmoDive sends anonymous usage data to help us improve it. No prompts, speech or screen content. Turn off in Settings.";
    /// <summary>Most events kept while offline. Older ones are dropped first.</summary>
    public const int MostQueued = 500;
    public const int BatchSize = 100;

    public enum Kind { Int, Bool, OneOf, Token, Frames }
    public sealed record Rule(Kind Kind, int Most = 0, IReadOnlySet<string>? Values = null);

    private static Rule One(params string[] v) => new(Kind.OneOf, 0, new HashSet<string>(v, StringComparer.Ordinal));
    private static Rule Token(int most) => new(Kind.Token, most);
    private static readonly Rule Int = new(Kind.Int), Bool = new(Kind.Bool);

    /// <summary>Every property any event may carry, and what its value may look like.</summary>
    public static readonly IReadOnlyDictionary<string, Rule> Rules = new Dictionary<string, Rule>
    {
        ["app"] = One("osmodive"),
        ["platform"] = One("macos", "windows"),
        ["version"] = Token(32),
        ["os"] = One("macos", "windows"),
        ["os_version"] = Token(24),
        ["arch"] = One("arm64", "x86_64", "x64", "x86", "arm"),
        ["engine"] = One("parakeet", "whisper", "apple", "none"),
        ["ai_provider"] = One("claude", "chatgpt", "local", "api"),
        ["language"] = Token(3),
        ["step"] = One("claude_code", "speech", "mic", "permissions"),
        ["status"] = One("started", "done", "failed"),
        ["error_kind"] = Token(64),
        ["seconds"] = Int,
        ["install_seconds"] = Int,
        ["load_ms"] = Int,
        ["outcome"] = One("finished", "failed", "cancelled"),
        ["steps"] = Int,
        ["total_ms"] = Int,
        ["first_response_ms"] = Int,
        ["lane"] = One("instant", "live", "plan", "strong"),
        ["error_type"] = Token(80),
        ["frames"] = new(Kind.Frames),
        ["source"] = One("crash", "ui", "task", "unclean_exit", "exception"),
        ["fatal"] = Bool,
        ["setting"] = One("asks", "hands_free", "name_only", "pictures", "eyes", "show_eyes", "ai_provider", "talk_key", "type_hotkey",
                          "engine", "whisper_model", "microphone", "analytics"),
        ["value"] = Token(32),
    };

    /// <summary>Sent with every event.</summary>
    public static readonly IReadOnlySet<string> Common = new HashSet<string> { "app", "platform", "version" };

    /// <summary>The events and the properties each may carry besides <see cref="Common"/>.</summary>
    public static readonly IReadOnlyDictionary<string, IReadOnlySet<string>> Events = new Dictionary<string, IReadOnlySet<string>>
    {
        ["osmodive_app_started"] = new HashSet<string> { "os", "os_version", "arch", "engine", "ai_provider", "language" },
        ["osmodive_setup_step"] = new HashSet<string> { "step", "status", "error_kind", "seconds" },
        ["osmodive_speech_engine"] = new HashSet<string> { "engine", "install_seconds", "load_ms" },
        ["osmodive_task"] = new HashSet<string> { "outcome", "steps", "total_ms", "first_response_ms", "error_kind", "lane" },
        ["osmodive_error"] = new HashSet<string> { "error_type", "frames", "source", "fatal" },
        ["osmodive_settings_changed"] = new HashSet<string> { "setting", "value" },
        ["osmodive_daily_active"] = new HashSet<string>(),
    };

    /// <summary>PostHog's own keys: no person profile, no IP address, no place from the IP.</summary>
    public static readonly IReadOnlySet<string> Fixed = new HashSet<string> { "$ip", "$geoip_disable", "$process_person_profile" };

    /// <summary>Every property key a payload may hold.</summary>
    public static IReadOnlySet<string> AllKeys => Rules.Keys.Concat(Fixed).Append("distinct_id").ToHashSet();

    /// <summary>False when the owner switched it off, or OSMODIVE_NO_ANALYTICS or DO_NOT_TRACK is set.</summary>
    public static bool Allowed(bool optedIn, IReadOnlyDictionary<string, string?>? environment = null)
    {
        if (!optedIn) return false;
        foreach (var name in new[] { "OSMODIVE_NO_ANALYTICS", "DO_NOT_TRACK" })
        {
            var v = environment is null ? Environment.GetEnvironmentVariable(name) : environment.GetValueOrDefault(name);
            if (v?.Trim().ToLowerInvariant() is "1" or "true" or "yes" or "on") return false;
        }
        return true;
    }

    private static bool TokenChar(char c) => c is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '_' or '.' or '+' or '-';
    private static bool FrameChar(char c) => c is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9') or '_' or '.' or '$' or '<' or '>';

    /// <summary>The value if the rule allows it, else null.</summary>
    public static object? Clean(string key, object? value)
    {
        if (!Rules.TryGetValue(key, out var rule) || value is null) return null;
        switch (rule.Kind)
        {
            case Kind.Int:
            {
                int max = key == "steps" ? 10_000 : int.MaxValue;
                return value switch
                {
                    int i => Math.Clamp(i, 0, max),
                    long l => Math.Clamp(l, 0L, max),
                    double d when double.IsFinite(d) => (long)Math.Clamp(d, 0d, max),
                    _ => null,
                };
            }
            case Kind.Bool: return value as bool?;
            case Kind.OneOf: return value is string s && rule.Values!.Contains(s) ? s : null;
            case Kind.Token:
                return value is string t && t.Length > 0 && t.Length <= rule.Most && t.All(TokenChar) ? t : null;
            case Kind.Frames:
                return value is string f && f.Length > 0 && f.Length <= 600 && f.All(c => FrameChar(c) || c is '|' or ' ') ? f : null;
        }
        return null;
    }

    /// <summary>One PostHog event, or null for an unknown event. Keys outside the allowlist and values that break their rule are left out.</summary>
    public static JsonObject? Payload(string ev, IReadOnlyDictionary<string, object?> properties, string installId, string platform, string version,
                                      DateTimeOffset? at = null, Guid? uuid = null)
    {
        if (!Events.TryGetValue(ev, out var keys)) return null;
        var props = new JsonObject
        {
            ["$ip"] = null, ["$geoip_disable"] = true, ["$process_person_profile"] = false, ["distinct_id"] = installId,
        };
        var all = new Dictionary<string, object?>(properties) { ["app"] = "osmodive", ["platform"] = platform, ["version"] = version };
        foreach (var (k, v) in all)
        {
            if (!keys.Contains(k) && !Common.Contains(k)) continue;
            switch (Clean(k, v))
            {
                case int i: props[k] = i; break;
                case long l: props[k] = l; break;
                case bool b: props[k] = b; break;
                case string s: props[k] = s; break;
            }
        }
        return new JsonObject
        {
            ["event"] = ev,
            ["uuid"] = (uuid ?? Guid.NewGuid()).ToString(),
            ["timestamp"] = (at ?? DateTimeOffset.UtcNow).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'"),
            ["properties"] = props,
        };
    }

    /// <summary>How a request was handled, without the AI's name: instant (no AI), live, plan, or strong (the slower AI).</summary>
    public static string Lane(string raw) => raw is "instant" or "live" ? raw : raw.EndsWith("-strong", StringComparison.Ordinal) ? "strong" : "plan";

    /// <summary>Type and method names from stack lines, without file paths or line numbers. Top <paramref name="most"/> frames.</summary>
    public static string Frames(IEnumerable<string> lines, int most = 6)
    {
        var output = new List<string>();
        foreach (var line in lines)
        {
            var s = line;
            // Windows: "   at Name.Space.Type.Method(Args) in C:\path\file.cs:line 12"
            var cut = s.IndexOf(" in ", StringComparison.Ordinal);
            if (cut >= 0) s = s[..cut];
            s = s.Trim();
            if (s.StartsWith("at ", StringComparison.Ordinal)) s = s[3..];
            var paren = s.IndexOf('(');
            if (paren >= 0) s = s[..paren];
            // Mac: "3   Dive   0x0000000100a2c3d4 $s4Dive6EngineC4workyyF + 52"
            var parts = s.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length >= 4 && parts[2].StartsWith("0x", StringComparison.Ordinal)) s = parts[3];
            else if (parts.Length > 0) s = parts[0];
            // A frame that still holds a path could hold a user name. Leave it out.
            if (s.Contains('/') || s.Contains('\\') || s.Contains(':')) continue;
            s = new string(s.Where(FrameChar).ToArray());
            if (s.Length == 0 || s.StartsWith("0x", StringComparison.Ordinal)) continue;
            output.Add(s.Length > 90 ? s[..90] : s);
            if (output.Count == most) break;
        }
        var joined = string.Join(" | ", output);
        return joined.Length > 600 ? joined[..600] : joined;
    }
}

/// <summary>
/// Queues events in memory and in a small file, and sends them in batches. Every call returns at once: the file and the
/// network are handled on worker threads, so the UI and the input hooks never wait. Failures are silent.
/// </summary>
public sealed class AnalyticsRecorder : IDisposable
{
    /// <summary>Sends one batch body. True only for HTTP 200.</summary>
    public delegate Task<bool> Transport(byte[] body, CancellationToken token);

    private readonly object gate = new();
    private readonly object fileGate = new();
    private readonly string folder, key, platform, version;
    private readonly IReadOnlyDictionary<string, string?>? environment;
    private readonly Transport transport;
    private bool optedIn, sending;
    private List<JsonObject> queue = new();
    private Timer? timer;
    private string? id;

    private string QueueFile => Path.Combine(folder, "queue.jsonl");
    private string IdFile => Path.Combine(folder, "install-id");
    private string DayFile => Path.Combine(folder, "last-active");

    public AnalyticsRecorder(string folder, string platform, string version, bool optedIn, string key = Analytics.ProjectKey,
                             IReadOnlyDictionary<string, string?>? environment = null, Transport? transport = null)
    {
        this.folder = folder; this.key = key; this.platform = platform; this.version = version;
        this.optedIn = optedIn; this.environment = environment;
        this.transport = transport ?? Post;
        lock (gate) { if (Enabled) Load(); else Drop(); }
    }

    private bool Enabled => key.Length > 0 && !key.StartsWith("__", StringComparison.Ordinal) && Analytics.Allowed(optedIn, environment);

    /// <summary>Allowed by the owner and the environment, with a project key.</summary>
    public bool IsEnabled { get { lock (gate) return Enabled; } }

    /// <summary>Events waiting to be sent. For tests.</summary>
    public int Pending { get { lock (gate) return queue.Count; } }

    /// <summary>The settings switch. Off drops everything queued and sends nothing more.</summary>
    public void SetOptedIn(bool on)
    {
        lock (gate)
        {
            optedIn = on;
            if (!Enabled) Drop();
        }
    }

    public void Track(string ev, IReadOnlyDictionary<string, object?>? properties = null)
    {
        lock (gate)
        {
            if (!Enabled || Analytics.Payload(ev, properties ?? new Dictionary<string, object?>(), InstallId(), platform, version) is not { } p) return;
            Add(p);
        }
        SaveLater();
    }

    /// <summary>For a crash: writes the event to the file at once, so the next start sends it.</summary>
    public void RecordNow(string ev, IReadOnlyDictionary<string, object?> properties)
    {
        lock (gate)
        {
            if (!Enabled || Analytics.Payload(ev, properties, InstallId(), platform, version) is not { } p) return;
            Add(p);
        }
        Save();
    }

    /// <summary>osmodive_daily_active, at most once per local calendar day.</summary>
    public void DailyActive(DateTime? now = null)
    {
        var today = (now ?? DateTime.Now).ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);
        lock (gate)
        {
            if (!Enabled) return;
            try
            {
                if (File.Exists(DayFile) && File.ReadAllText(DayFile).Trim() == today) return;
                Directory.CreateDirectory(folder);
                File.WriteAllText(DayFile, today);
            }
            catch (Exception) { return; }
            if (Analytics.Payload("osmodive_daily_active", new Dictionary<string, object?>(), InstallId(), platform, version) is { } p) Add(p);
        }
        SaveLater();
    }

    /// <summary>Sends every <paramref name="seconds"/>, and checks the daily event at the same time.</summary>
    public void Start(double seconds = 60)
    {
        lock (gate)
        {
            timer ??= new Timer(_ => { DailyActive(); _ = FlushAsync(); }, null, TimeSpan.FromSeconds(seconds), TimeSpan.FromSeconds(seconds));
        }
    }

    public Task FlushAsync()
    {
        JsonObject[] batch;
        lock (gate)
        {
            if (!Enabled || sending || queue.Count == 0) return Task.CompletedTask;
            sending = true;
            batch = queue.Take(Analytics.BatchSize).ToArray();
        }
        return Task.Run(() => SendAsync(batch));
    }

    /// <summary>At exit: saves the queue, then tries one send and waits at most <paramref name="wait"/>. What is not sent goes next time.</summary>
    public void Finish(TimeSpan? wait = null)
    {
        lock (gate) { timer?.Dispose(); timer = null; }
        Save();
        try { FlushAsync().Wait(wait ?? TimeSpan.FromSeconds(2)); } catch (Exception) { }
    }

    public void Dispose() { lock (gate) { timer?.Dispose(); timer = null; } }

    // ---- inside -------------------------------------------------------------------------------------------------

    private void Add(JsonObject p)
    {
        queue.Add(p);
        if (queue.Count > Analytics.MostQueued) queue.RemoveRange(0, queue.Count - Analytics.MostQueued);
    }

    private string InstallId()
    {
        if (id is not null) return id;
        try
        {
            if (File.Exists(IdFile))
            {
                var saved = File.ReadAllText(IdFile).Trim();
                if (Guid.TryParse(saved, out _) || Analytics.Clean("version", saved) is not null) return id = saved;
            }
            Directory.CreateDirectory(folder);
            var fresh = Guid.NewGuid().ToString();
            File.WriteAllText(IdFile, fresh);
            return id = fresh;
        }
        catch (Exception) { return id = Guid.NewGuid().ToString(); }
    }

    private async Task SendAsync(JsonObject[] batch)
    {
        var ok = false;
        try
        {
            var body = new JsonObject { ["api_key"] = key, ["batch"] = new JsonArray(batch.Select(b => (JsonNode)b.DeepClone()).ToArray()) };
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            ok = await transport(Encoding.UTF8.GetBytes(body.ToJsonString()), cts.Token).ConfigureAwait(false);
        }
        catch (Exception) { }
        lock (gate)
        {
            sending = false;
            if (ok) queue.RemoveAll(p => batch.Contains(p));
        }
        if (ok) Save();
    }

    private int saveScheduled;
    private void SaveLater()
    {
        if (Interlocked.Exchange(ref saveScheduled, 1) == 1) return;
        ThreadPool.QueueUserWorkItem(_ => { Interlocked.Exchange(ref saveScheduled, 0); Save(); });
    }

    private void Save()
    {
        string[] lines;
        bool on;
        lock (gate) { on = Enabled; lines = queue.Select(p => p.ToJsonString()).ToArray(); }
        lock (fileGate)
        {
            try
            {
                if (!on || lines.Length == 0) { if (File.Exists(QueueFile)) File.Delete(QueueFile); return; }
                Directory.CreateDirectory(folder);
                var temp = QueueFile + ".tmp";
                File.WriteAllText(temp, string.Join("\n", lines) + "\n");
                File.Move(temp, QueueFile, true);
            }
            catch (Exception) { }
        }
    }

    private void Load()
    {
        try
        {
            if (!File.Exists(QueueFile)) return;
            queue = File.ReadAllLines(QueueFile)
                .Select(l => { try { return JsonNode.Parse(l) as JsonObject; } catch (JsonException) { return null; } })
                .OfType<JsonObject>().TakeLast(Analytics.MostQueued).ToList();
        }
        catch (Exception) { }
    }

    private void Drop()
    {
        queue = new();
        lock (fileGate) { try { if (File.Exists(QueueFile)) File.Delete(QueueFile); } catch (Exception) { } }
    }

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(5) };

    /// <summary>POST to PostHog with a 5 second limit. Any failure is false and the batch stays queued.</summary>
    public static async Task<bool> Post(byte[] body, CancellationToken token)
    {
        using var content = new ByteArrayContent(body);
        content.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("application/json");
        using var response = await Http.PostAsync(Analytics.Endpoint, content, token).ConfigureAwait(false);
        return (int)response.StatusCode == 200;
    }
}
