using System.Diagnostics;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using System.Runtime.CompilerServices;

namespace OsmoDive.Core;

/// <summary>Swap this to use another brain.</summary>
public interface IBrain
{
    /// <summary>
    /// Plans one turn and yields one step line at a time. Cancelling the token stops waiting for the answer.
    /// The sequence throws a <see cref="BrainError"/> for a failure the owner should hear about.
    /// </summary>
    IAsyncEnumerable<string> Lines(string turn, Glimpse? picture = null, CancellationToken cancellationToken = default);
    void Warm();
    void Stop();
    /// <summary>Drops a picture that is still part of the conversation.</summary>
    void Forget() { }
}

public sealed class BrainError : Exception
{
    public BrainError(string message) : base(message) { }
}

/// <summary>
/// A warm <c>claude.exe</c> process on the owner's own Claude Code login. It gets no
/// tools, no MCP servers and no settings: it can only return text.
/// </summary>
public sealed class ClaudeSession : IBrain, IDisposable
{
    private sealed class Request
    {
        public required string Turn { get; init; }
        public Glimpse? Picture { get; init; }
        public required ChannelWriter<string> Out { get; init; }
        public bool Finish(Exception? error = null) => error is null ? Out.TryComplete() : Out.TryComplete(error);
    }

    private readonly object gate = new();
    private readonly string model;
    private readonly bool quick;
    private readonly string folder;
    private readonly string system;
    private readonly string? executableOverride;
    private readonly List<Request> waiting = new();
    private Process? process;
    private StreamWriter? input;
    private string text = "";
    private int turns, turnId, answers;
    private long lastWord = Environment.TickCount64;
    private Request? reply;
    private bool busy, pictured, stale;
    private Tail errors = new();

    public ClaudeSession(string model, bool quick, string folder, IEnumerable<string>? apps = null, string? executable = null)
    {
        this.model = model; this.quick = quick; this.folder = folder; executableOverride = executable;
        system = Prompt.Instructions(apps ?? Array.Empty<string>());
    }

    // ---- Finding claude.exe -------------------------------------------------------------------------------------

    /// <summary>
    /// The places to look for claude.exe, in order: the native installer's folder under the home folder, the WinGet links
    /// folder, then each PATH entry (with %VARS% expanded). Pure, so tests can run it on any system. claude.cmd is never a
    /// candidate: cmd.exe cuts a command line at 8,191 characters and quoting through it is unsafe.
    /// </summary>
    public static List<string> Candidates(string home, string? pathVar, char separator = ';', string? localAppData = null, Func<string, string?>? env = null)
    {
        var list = new List<string>();
        if (!string.IsNullOrEmpty(home)) list.Add(Path.Combine(home, ".local", "bin", "claude.exe"));
        if (!string.IsNullOrEmpty(localAppData)) list.Add(Path.Combine(localAppData, "Microsoft", "WinGet", "Links", "claude.exe"));
        foreach (var dir in PathDirs(pathVar, separator, env)) list.Add(Path.Combine(dir, "claude.exe"));
        return list.Distinct().ToList();
    }

    /// <summary>PATH entries, trimmed, unquoted and with %NAME% expanded. Windows stores some entries unexpanded.</summary>
    internal static IEnumerable<string> PathDirs(string? pathVar, char separator, Func<string, string?>? env)
    {
        foreach (var raw in (pathVar ?? "").Split(separator, StringSplitOptions.RemoveEmptyEntries))
        {
            var dir = Expand(raw.Trim().Trim('"'), env);
            if (dir.Length > 0) yield return dir;
        }
    }

    /// <summary>Replaces %NAME% with its value. Unknown names stay as written, as cmd.exe does.</summary>
    public static string Expand(string text, Func<string, string?>? env)
    {
        if (env is null || !text.Contains('%')) return text;
        var sb = new StringBuilder();
        int i = 0;
        while (i < text.Length)
        {
            var start = text.IndexOf('%', i);
            var end = start < 0 ? -1 : text.IndexOf('%', start + 1);
            if (start < 0 || end < 0) { sb.Append(text, i, text.Length - i); break; }
            sb.Append(text, i, start - i);
            var name = text[(start + 1)..end];
            if (name.Length > 0 && env(name) is { } value) { sb.Append(value); i = end + 1; }
            else { sb.Append('%').Append(name); i = end; }
        }
        return sb.ToString();
    }

    /// <summary>The same folders, looking for the npm .cmd shim.</summary>
    internal static List<string> CmdCandidates(string home, string? pathVar, char separator = ';', string? localAppData = null, Func<string, string?>? env = null) =>
        Candidates(home, pathVar, separator, localAppData, env).Select(p => Path.ChangeExtension(p, ".cmd")).ToList();

    /// <summary>
    /// Where an npm install keeps a native claude.exe next to its claude.cmd shim. The shim itself is never run:
    /// it goes through cmd.exe, which cuts long command lines and re-reads quotes.
    /// </summary>
    public static List<string> NativeBesideShim(string shim)
    {
        var dir = Path.GetDirectoryName(shim) ?? "";
        var package = Path.Combine(dir, "node_modules", "@anthropic-ai", "claude-code");
        var list = new List<string>
        {
            Path.Combine(package, "bin", "claude.exe"),
            Path.Combine(package, "claude.exe"),
        };
        foreach (var arch in new[] { "win32-x64", "win32-arm64" })
        {
            var native = "claude-code-" + arch;
            list.Add(Path.Combine(dir, "node_modules", "@anthropic-ai", native, "claude.exe"));
            list.Add(Path.Combine(dir, "node_modules", "@anthropic-ai", native, "bin", "claude.exe"));
            list.Add(Path.Combine(package, "node_modules", "@anthropic-ai", native, "claude.exe"));
            list.Add(Path.Combine(package, "node_modules", "@anthropic-ai", native, "bin", "claude.exe"));
        }
        return list;
    }

    public const string ShimOnlyText = "Only the npm claude.cmd was found, without a native claude.exe. OsmoDive needs the native Claude Code for Windows (claude.exe): in PowerShell run irm https://claude.ai/install.ps1 | iex, sign in, then try again.";

    /// <summary>
    /// The first claude.exe that exists, or null. An npm install counts when its package holds a native claude.exe.
    /// Throws a <see cref="BrainError"/> when only a claude.cmd shim exists.
    /// </summary>
    public static string? Locate(string home, string? pathVar, Func<string, bool> exists, char separator = ';', string? localAppData = null, Func<string, string?>? env = null)
    {
        var exe = Candidates(home, pathVar, separator, localAppData, env).FirstOrDefault(exists);
        if (exe is not null) return exe;
        var shims = CmdCandidates(home, pathVar, separator, localAppData, env).Where(exists).ToList();
        foreach (var shim in shims)
            if (NativeBesideShim(shim).FirstOrDefault(exists) is { } native) return native;
        if (shims.Count > 0) throw new BrainError(ShimOnlyText);
        return null;
    }

    public static string? Executable()
    {
        var home = Environment.GetEnvironmentVariable("USERPROFILE");
        if (string.IsNullOrEmpty(home)) home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var local = Environment.GetEnvironmentVariable("LOCALAPPDATA");
        if (string.IsNullOrEmpty(local)) local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Locate(home, Environment.GetEnvironmentVariable("PATH"), File.Exists, Path.PathSeparator, local, Environment.GetEnvironmentVariable);
    }

    // ---- The child's environment ---------------------------------------------------------------------------------

    /// <summary>Claude Code reads these two to find Git Bash and its login folder. Every other CLAUDE* and ANTHROPIC* variable is dropped.</summary>
    private static readonly HashSet<string> KeptClaudeVars = new(StringComparer.OrdinalIgnoreCase) { "CLAUDE_CODE_GIT_BASH_PATH", "CLAUDE_CONFIG_DIR" };

    /// <summary>True for a variable the child must not inherit (it could point Claude Code at another account, key or setting).</summary>
    public static bool Drops(string key) =>
        (key.StartsWith("CLAUDE", StringComparison.OrdinalIgnoreCase) || key.StartsWith("ANTHROPIC", StringComparison.OrdinalIgnoreCase)) && !KeptClaudeVars.Contains(key);

    /// <summary>Git Bash in its usual places. Claude Code for Windows looks for it at start; the first that exists wins.</summary>
    public static string? GitBash(Func<string, bool> exists, string? programFiles, string? programFilesX86, string? localAppData)
    {
        var list = new List<string>();
        foreach (var pf in new[] { programFiles, @"C:\Program Files" })
            if (!string.IsNullOrEmpty(pf)) list.Add(Path.Combine(pf, "Git", "bin", "bash.exe"));
        foreach (var pf in new[] { programFilesX86, @"C:\Program Files (x86)" })
            if (!string.IsNullOrEmpty(pf)) list.Add(Path.Combine(pf, "Git", "bin", "bash.exe"));
        if (!string.IsNullOrEmpty(localAppData)) list.Add(Path.Combine(localAppData, "Programs", "Git", "bin", "bash.exe"));
        return list.Distinct().FirstOrDefault(exists);
    }

    // ---- Timing --------------------------------------------------------------------------------------------------

    /// <summary>
    /// How long a turn may go without a new word. The first turn of a fresh process loads Claude Code and is slow on
    /// Windows, so it gets 40 s; later quick turns 10 s. The strong model thinks, so it gets a minute.
    /// </summary>
    public static int Limit(bool quick, int turns, bool picture) => quick ? (turns <= 1 || picture ? 40_000 : 10_000) : 60_000;

    /// <summary>Where the system prompt is written for --system-prompt-file: one file per process and prompt.</summary>
    public static string PromptFile(string folder, int pid, string system)
    {
        var hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(system)))[..12].ToLowerInvariant();
        return Path.Combine(folder, "prompts", $"system-{pid}-{hash}.txt");
    }

    /// <summary>Set by the app to write short diagnostics (never the owner's words) to its log.</summary>
    public static Action<string>? Diagnostics { get; set; }

    // ---- IBrain --------------------------------------------------------------------------------------------------

    /// <summary>The first turn of a session is slow, so spend it before it is needed.</summary>
    public void Warm()
    {
        _ = Task.Run(async () =>
        {
            try { await foreach (var _ in Lines("App: none\nTargets:\n(none)\nRequest: reply done")) { } }
            catch { }
        });
    }

    public async IAsyncEnumerable<string> Lines(string turn, Glimpse? picture = null, [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var channel = Channel.CreateUnbounded<string>();
        var request = new Request { Turn = turn, Picture = picture, Out = channel.Writer };
        lock (gate) { waiting.Add(request); Next(); }
        using var registration = cancellationToken.Register(() => Cancel(request, cancellationToken));
        await foreach (var line in channel.Reader.ReadAllAsync(CancellationToken.None)) yield return line;
    }

    /// <summary>
    /// A cancelled request leaves the queue. When it is the one Claude is answering, that turn is torn down and a fresh
    /// process warms up, so the next request never waits behind a reply nobody reads.
    /// </summary>
    private void Cancel(Request request, CancellationToken token)
    {
        var rewarm = false;
        lock (gate)
        {
            if (!waiting.Remove(request) && ReferenceEquals(reply, request))
            {
                var old = process;
                process = null; input = null; busy = false; reply = null;
                Kill(old);
                Next();
                rewarm = !busy && waiting.Count == 0;
            }
        }
        request.Finish(new OperationCanceledException(token));
        if (rewarm) Warm();
    }

    public void Stop() { lock (gate) Teardown(null); }

    public void Dispose() => Stop();

    /// <summary>A conversation keeps its pictures. Once the request that needed them ends, start a clean one.</summary>
    public void Forget()
    {
        lock (gate)
        {
            if (!pictured) return;
            stale = true;
            if (!busy) Renew();
        }
    }

    // ---- Internals (all called with the gate held) ---------------------------------------------------------------

    private void Renew()
    {
        var old = process;
        process = null; input = null;
        Kill(old);
        if (waiting.Count == 0) Warm();
    }

    private static void Kill(Process? p)
    {
        if (p is null) return;
        try { if (!p.HasExited) p.Kill(true); } catch { }
    }

    private void Next()
    {
        if (busy || waiting.Count == 0) return;
        var req = waiting[0]; waiting.RemoveAt(0);
        try { Start(); }
        catch (Exception e) { req.Finish(e); Next(); return; }
        busy = true; text = ""; turns++; reply = req;
        turnId++; answers = 0; lastWord = Environment.TickCount64;
        if (req.Picture is not null) pictured = true;
        Watch(turnId, req.Picture is not null);
        JsonNode content = req.Picture is { } g
            ? new JsonArray(
                new JsonObject { ["type"] = "image", ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = "image/jpeg", ["data"] = g.Base64 } },
                new JsonObject { ["type"] = "text", ["text"] = req.Turn })
            : JsonValue.Create(req.Turn)!;
        var message = new JsonObject { ["type"] = "user", ["message"] = new JsonObject { ["role"] = "user", ["content"] = content } };
        try
        {
            input!.Write(message.ToJsonString(new JsonSerializerOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }) + "\n");
            input.Flush();
        }
        catch (Exception) { Teardown(new BrainError("Claude stopped. Try again.")); }
    }

    /// <summary>A stalled reply ends the request. Late steps must never run on a changed screen.</summary>
    private void Watch(int id, bool slow)
    {
        _ = Task.Run(async () =>
        {
            while (true)
            {
                await Task.Delay(1000).ConfigureAwait(false);
                lock (gate)
                {
                    if (!busy || turnId != id) return;
                    // The first turn of a fresh process is slower.
                    var limit = Limit(quick, turns, slow);
                    if (Environment.TickCount64 - lastWord < limit) continue;
                    Teardown(new BrainError("Claude took too long, so I stopped. Try again."));
                    if (!busy && waiting.Count == 0) Warm();
                    return;
                }
            }
        });
    }

    private void Start()
    {
        if (process is { HasExited: false }) return;
        var path = executableOverride ?? Executable()
            ?? throw new BrainError("Claude Code is not installed. Install it and sign in, or choose another AI model in the OsmoDive window.");
        Directory.CreateDirectory(folder);
        // The prompt goes in a file: a long command line is fragile on Windows, and the file keeps quotes and line breaks exact.
        var promptFile = PromptFile(folder, Environment.ProcessId, system);
        try { WritePrompt(promptFile, system); }
        catch (Exception e) { throw new BrainError("OsmoDive could not write its instructions file: " + e.GetType().Name); }
        var info = new ProcessStartInfo(path)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = folder,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        foreach (var a in new[] { "-p", "--model", model, "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                  "--include-partial-messages", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                                  "--disable-slash-commands", "--no-session-persistence", "--system-prompt-file", promptFile })
            info.ArgumentList.Add(a);
        if (!quick) { info.ArgumentList.Add("--effort"); info.ArgumentList.Add("low"); }
        foreach (var key in info.Environment.Keys.ToList())
            if (Drops(key)) info.Environment.Remove(key);
        if (OperatingSystem.IsWindows() && !info.Environment.Keys.Any(k => k.Equals("CLAUDE_CODE_GIT_BASH_PATH", StringComparison.OrdinalIgnoreCase))
            && GitBash(File.Exists, Environment.GetEnvironmentVariable("ProgramFiles"), Environment.GetEnvironmentVariable("ProgramFiles(x86)"),
                       Environment.GetEnvironmentVariable("LOCALAPPDATA")) is { } bash)
            info.Environment["CLAUDE_CODE_GIT_BASH_PATH"] = bash;
        if (quick) info.Environment["MAX_THINKING_TOKENS"] = "0";
        var dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir))
        {
            var pathKey = info.Environment.Keys.FirstOrDefault(k => k.Equals("PATH", StringComparison.OrdinalIgnoreCase)) ?? "PATH";
            info.Environment[pathKey] = dir + Path.PathSeparator + (info.Environment.TryGetValue(pathKey, out var old) ? old : "");
        }
        var p = new Process { StartInfo = info };
        text = ""; turns = 0; pictured = false; stale = false;
        var tail = errors = new Tail();
        p.ErrorDataReceived += (_, e) => { if (e.Data is { } line) tail.Add(line); };
        try { p.Start(); }
        catch (Exception e)
        {
            Diagnostics?.Invoke("claude start failed: " + e.GetType().Name + ": " + e.Message);
            throw new BrainError("Claude Code could not start: " + Core.Text.Prefix(e.Message, 120));
        }
        process = p; input = p.StandardInput;
        input.AutoFlush = false;
        p.BeginErrorReadLine();
        _ = Task.Run(() => ReadLoop(p));
    }

    private static readonly object PromptGate = new();

    /// <summary>
    /// Writes the prompt once per process and content. The quick and strong sessions share one file and may start at the same
    /// moment, so writes are serialised and a file that is already there is left alone (a running claude.exe may be reading it).
    /// Files older than a week, from earlier runs, are removed.
    /// </summary>
    private static void WritePrompt(string file, string system)
    {
        lock (PromptGate)
        {
            var dir = Path.GetDirectoryName(file)!;
            Directory.CreateDirectory(dir);
            if (File.Exists(file)) return;
            foreach (var old in Directory.EnumerateFiles(dir, "system-*.txt"))
            {
                try { if (File.GetLastWriteTimeUtc(old) < DateTime.UtcNow.AddDays(-7)) File.Delete(old); }
                catch (Exception) { }
            }
            var temp = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(temp, system, new UTF8Encoding(false));
            File.Move(temp, file, true);
        }
    }

    private async Task ReadLoop(Process p)
    {
        try
        {
            string? line;
            while ((line = await p.StandardOutput.ReadLineAsync().ConfigureAwait(false)) is not null)
            {
                lock (gate)
                {
                    if (!ReferenceEquals(p, process)) return;
                    Read(line);
                }
            }
        }
        catch (Exception) { }
        lock (gate) { if (!ReferenceEquals(p, process)) return; }
        // The output ended. Give the process a moment to exit and its error stream to drain, so the owner hears the real reason.
        int? code = null;
        try
        {
            if (await Task.Run(() => p.WaitForExit(2000)).ConfigureAwait(false))
            {
                await Task.WhenAny(Task.Run(() => p.WaitForExit()), Task.Delay(500)).ConfigureAwait(false);
                code = p.ExitCode;
            }
        }
        catch (Exception) { }
        Tail tail;
        lock (gate) tail = errors;
        var said = tail.Format(code);
        Diagnostics?.Invoke("claude exited" + (code is { } c ? $" with code {c}" : "") + (tail.Lines.Count > 0 ? ": " + string.Join(" | ", tail.Lines) : ""));
        lock (gate)
        {
            if (ReferenceEquals(p, process)) Teardown(new BrainError(said));
        }
    }

    private void Teardown(Exception? error)
    {
        var old = process;
        process = null; input = null; busy = false;
        Kill(old);
        var r = reply; reply = null;
        r?.Finish(error ?? new OperationCanceledException());
        if (error is null)
        {
            foreach (var w in waiting) w.Finish(new OperationCanceledException());
            waiting.Clear();
        }
        else Next();
    }

    private void Read(string raw)
    {
        JsonNode? node;
        try { node = JsonNode.Parse(raw); } catch (JsonException) { return; }
        if (node is not JsonObject ev) return;
        switch ((string?)ev["type"])
        {
            case "stream_event":
            {
                var inner = ev["event"] as JsonObject;
                // A second answer in one turn is a retry. Its steps may already have run.
                if ((string?)inner?["type"] == "message_start")
                {
                    answers++;
                    if (answers > 1) { Teardown(new BrainError("Claude's reply broke off, so I stopped. Try again.")); return; }
                }
                if (inner?["delta"] is not JsonObject delta || (string?)delta["type"] != "text_delta" || (string?)delta["text"] is not { } more) return;
                text += more; lastWord = Environment.TickCount64;
                int cut;
                while ((cut = text.IndexOf('\n')) >= 0)
                {
                    reply?.Out.TryWrite(text[..cut]);
                    text = text[(cut + 1)..];
                }
                return;
            }
            case "result":
            {
                if (ev["is_error"] is JsonValue v && v.TryGetValue<bool>(out var bad) && bad)
                {
                    var why = (string?)ev["result"] ?? "request failed";
                    reply?.Finish(new BrainError("Claude: " + Core.Text.Prefix(why, 160)));
                }
                else
                {
                    if (text.Length > 0) reply?.Out.TryWrite(text);
                    reply?.Finish();
                }
                reply = null; busy = false;
                // Old target lists only add delay and cost. Start clean.
                if (turns >= 16 || stale) Renew();
                Next();
                return;
            }
        }
    }
}

/// <summary>The last lines Claude Code wrote to its error stream, so a failed start can say why.</summary>
public sealed class Tail
{
    private readonly object gate = new();
    private readonly Queue<string> lines = new();
    public const int Most = 10;

    private static readonly System.Text.RegularExpressions.Regex SecretToken = new(
        @"(?i)\b(?:sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9_]{8,}|AIza[A-Za-z0-9_-]{12,}|xox[baprs]-[A-Za-z0-9-]+)",
        System.Text.RegularExpressions.RegexOptions.CultureInvariant);
    private static readonly System.Text.RegularExpressions.Regex SecretBearer = new(
        @"(?i)\b(bearer|authorization)\s*[:=]?\s*\S+(?:\s+\S+)?",
        System.Text.RegularExpressions.RegexOptions.CultureInvariant);
    private static readonly System.Text.RegularExpressions.Regex SecretPair = new(
        @"(?i)\b([A-Z0-9_]*(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|SECRET|PASSWORD|PRIVATE_KEY))\s*[:=]\s*\S+",
        System.Text.RegularExpressions.RegexOptions.CultureInvariant);

    /// <summary>Redacts common API keys, bearer tokens, and secret env assignments from stderr lines.</summary>
    public static string Redact(string line)
    {
        var s = SecretPair.Replace(line, "$1=[REDACTED]");
        s = SecretBearer.Replace(s, "$1 [REDACTED]");
        return SecretToken.Replace(s, "[REDACTED]");
    }

    public void Add(string line)
    {
        var t = Redact(line.Trim());
        if (t.Length == 0) return;
        lock (gate)
        {
            lines.Enqueue(Text.Prefix(t, 300));
            while (lines.Count > Most) lines.Dequeue();
        }
    }

    public IReadOnlyList<string> Lines { get { lock (gate) return lines.ToList(); } }

    /// <summary>
    /// What the owner sees when the process ended: the exit code and the last error lines, short. Without any error
    /// text a signed-out login is the usual reason.
    /// </summary>
    public string Format(int? exitCode)
    {
        var last = Lines.Skip(Math.Max(0, Lines.Count - 2)).ToList();
        var code = exitCode is { } c ? $" (exit code {c})" : "";
        if (last.Count == 0) return $"Claude stopped{code}. Open Claude Code and check you are signed in.";
        var why = Text.Prefix(string.Join(" | ", last), 220);
        var login = last.Any(l => l.Contains("login", StringComparison.OrdinalIgnoreCase) || l.Contains("log in", StringComparison.OrdinalIgnoreCase)
                                  || l.Contains("sign in", StringComparison.OrdinalIgnoreCase) || l.Contains("signed in", StringComparison.OrdinalIgnoreCase)
                                  || l.Contains("auth", StringComparison.OrdinalIgnoreCase) || l.Contains("api key", StringComparison.OrdinalIgnoreCase));
        return $"Claude stopped{code}: {why}" + (login ? " Check you are signed in." : "");
    }
}
