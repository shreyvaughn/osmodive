using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text.Json;
using OsmoDive.Core;

namespace OsmoDive.App;

/// <summary>A failure the owner sees as it is. It ends the request.</summary>
/// <summary>A request that cannot go on. <see cref="Code"/> is a fixed word for usage data, picked at the throw site, never the message.</summary>
internal class DiveError(string message, string code = "dive_other") : Exception(message)
{
    public string Code { get; } = code;
}

/// <summary>A step that could not be done here. The plan may recover from it.</summary>
internal sealed class Miss(string text) : Exception(text)
{
    public string Text => Message;
}

internal enum Phase { Idle, Listening, Thinking, Acting, Asking }

/// <summary>
/// The request loop: look, plan, check, act (the Windows twin of Engine.swift). It runs on the UI thread; screen
/// reading runs on worker threads. One request runs at a time; later ones wait in a short queue.
/// Later: up to three requests at once, early plans while the owner is still talking, opening apps named early.
/// </summary>
internal sealed class Engine
{
    private sealed class Mark
    {
        public string Lane = "", Why = "", Code = "";
        public double Scan;
        public bool Asked, Failed, Stopped, Said, Read, Ignored;
        public int Rounds, Mismatched, Steps, Settles, Checks;
        public double? Brain, First, Speech, Tail;
        public double Settle;
    }

    private sealed class Job(int id, string text)
    {
        public int Id { get; } = id;
        public string Text { get; } = text;
        public string Line = text;
        public readonly CancellationTokenSource Cts = new();
        public CancellationToken Token => Cts.Token;
        public readonly Mark Mark = new();
        public readonly Stopwatch Clock = Stopwatch.StartNew();
        public Front? Home;
        public string? Start;
        public List<string> Trail = new();
        public bool Ended;
        public void Acted() { Mark.Steps++; Mark.First ??= Clock.Elapsed.TotalMilliseconds; }
    }

    public const string AdminText = "That app runs as administrator, so Windows blocks OsmoDive from controlling it.";
    public const string InstallText = "Claude Code for Windows is not installed. Open PowerShell and run: irm https://claude.ai/install.ps1 | iex. Then run claude and sign in.";
    public const string SignInText = "Open PowerShell, run claude and sign in, then try again.";

    public event Action? Changed;
    public string Status { get; private set; } = "";
    public string? Question { get; private set; }
    public bool Listening { get; private set; }
    public bool Visible { get; private set; }
    public Phase Phase { get; private set; }
    public bool Running => job is not null;
    /// <summary>What the settings window says about the AI in use.</summary>
    public string AiStatus { get; private set; } = "Checking the AI";
    public bool AiReady { get; private set; }
    /// <summary>The owner stopped everything. Speech listens for this to drop the microphone.</summary>
    public event Action? Halted;
    /// <summary>Counts every stop. Words that were still being transcribed when it changed are dropped.</summary>
    public int Generation { get; private set; }

    private readonly Settings settings;
    // Made on a worker (MTA) thread: UI Automation calls must never wait on the UI thread, which may be the one they read.
    private readonly Screen screen = Task.Run(() => new Screen()).GetAwaiter().GetResult();
    private Apps? apps;
    private IBrain? fast, spare, strong;
    private readonly Router router = new();
    /// <summary>The last eight requests, what came of them and where. Memory only, never on disk.</summary>
    private readonly List<(long At, Front? Home, Done Done)> talk = new();
    private readonly List<string> waiting = new();
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private Job? job;
    private int count;
    private TaskCompletionSource<bool>? answer;
    private CancellationTokenSource? hide;
    private long grace;
    private Task<Shot?>? early;
    /// <summary>The last app in front that was not OsmoDive.</summary>
    public nint LastApp { get; set; }

    private static readonly string BrainFolder = Path.Combine(Settings.LocalFolder, "brain");
    private static readonly HashSet<string> Browsers = new(StringComparer.OrdinalIgnoreCase)
    {
        "chrome.exe", "msedge.exe", "brave.exe", "firefox.exe", "opera.exe", "vivaldi.exe", "arc.exe", "comet.exe",
    };
    private static readonly string[] YesWords = { "yes", "yes please", "yeah", "yep", "do it", "go ahead", "confirm" };

    /// <summary>Raised on a worker thread when the installed app names are known.</summary>
    public event Action<IReadOnlyList<string>>? AppsLoaded;

    public Engine(Settings settings) { this.settings = settings; }

    /// <summary>Bumped when the AI sessions are replaced, so a check of old sessions does not report on the new ones.</summary>
    private int brainsVersion;

    /// <summary>
    /// Reads the installed apps (their names go in the AI's instructions), starts the AI and checks it.
    /// The app names of the last start are kept in a file (<see cref="AppNameCache"/>), so Claude Code can start and spend
    /// its slow first turn while the apps are still being read. When the apps on this PC changed, the sessions start again
    /// with the new names. On the first start there is no file, and the AI starts after the apps, as before.
    /// </summary>
    public async Task StartAsync()
    {
        try
        {
            var clock = Stopwatch.StartNew();
            var loading = Apps.LoadAsync();
            var cached = AppNameCache.Read(Path.Combine(BrainFolder, AppNameCache.FileName));
            if (cached.Count > 0) UseBrains(cached);
            var loaded = await loading;
            var appsMs = clock.Elapsed.TotalMilliseconds;
            var names = AppNameCache.Clean(loaded.Names);
            // Only the instructions matter: the same instructions mean the early sessions are the right ones.
            // Requests wait for apps (Handle), so no request can be using the early sessions when they are replaced here:
            // apps is set only after the swap. UseBrains marks the AI as checking (not ready) until the new check ends.
            var early = cached.Count > 0 && AppNameCache.SamePrompt(cached, names);
            if (!early && job is null) UseBrains(names);
            else if (!early) Native.Log("start", new InvalidOperationException("a request ran before the apps were read"));
            apps = loaded;
            AppsLoaded?.Invoke(loaded.Names.ToArray());
            AppNameCache.Write(Path.Combine(BrainFolder, AppNameCache.FileName), names);
            AppLog.Info("start", $"apps read in {(int)appsMs} ms ({names.Count}); AI started {(early ? "before" : "after")} the apps");
        }
        catch (BrainError e) { SetAi(e.Message, false); }
        catch (Exception e)
        {
            Native.Log("start", e);
            SetAi("OsmoDive could not start. Quit it from the tray and open it again.", false);
        }
    }

    public void Shutdown()
    {
        Stop();
        fast?.Stop(); spare?.Stop(); strong?.Stop();
        screen.Dispose();
    }

    // ---- the AI ------------------------------------------------------------------------------------------------

    private void SetAi(string text, bool ready) { AiStatus = text; AiReady = ready; Changed?.Invoke(); }

    /// <summary>The app names the AI was last started with. Null until they are known.</summary>
    private IReadOnlyList<string>? aiApps;

    private bool UsesClaude => settings.Model.Kind == ModelKind.Claude;

    /// <summary>The saved key of the API server. A local server never gets one.</summary>
    private string? Key() => settings.Model.Kind == ModelKind.Api && settings.Model.KeyName is { } name ? Secrets.Store.Get(name) : null;

    /// <summary>The owner chose another AI: stop what runs and start the new one.</summary>
    public void ApplyModel()
    {
        if (job is not null) Halt();
        if (aiApps is not null) UseBrains(aiApps);
    }

    /// <summary>Starts new AI sessions with these app names, stops any earlier ones, and checks the AI. A setup problem is shown, not thrown.</summary>
    private void UseBrains(IReadOnlyList<string> names)
    {
        aiApps = names;
        brainsVersion++;
        fast?.Stop(); spare?.Stop(); strong?.Stop();
        fast = spare = strong = null;
        var key = Key();
        if (settings.Model.Kind == ModelKind.Api && string.IsNullOrEmpty(key)) { SetAi(AiCheck.NoKeyText, false); return; }
        try { (fast, spare, strong) = settings.Model.Brains(BrainFolder, names, key); }
        catch (BrainError e) { SetAi(e.Message, false); return; }
        _ = CheckAi();
    }

    public Task CheckAi()
    {
        // With nothing started there is a setup problem, such as a missing key. Starting again reads it anew.
        if (fast is null) { if (aiApps is not null) UseBrains(aiApps); return Task.CompletedTask; }
        return UsesClaude ? CheckClaude() : CheckServer();
    }

    /// <summary>A server that was off may be on by now. The Claude check is left alone, as it spends a turn of the plan.</summary>
    public void RecheckServer() { if (!UsesClaude) _ = CheckAi(); }

    private async Task CheckServer()
    {
        var version = brainsVersion;
        SetAi("Checking the AI server", false);
        var (ready, text) = await AiCheck.Server(settings.Model, Key());
        if (version != brainsVersion) return;
        SetAi(text, ready);
        // Loads a local model into memory. An API server is never asked anything that costs.
        if (ready) fast?.Warm();
    }

    /// <summary>
    /// Finds claude.exe, then spends the slow first turn now (the Mac warms the same way). A failure here means not installed
    /// or not signed in. The second quick session warms at the same time, as on the Mac, instead of after the check.
    /// </summary>
    private async Task CheckClaude()
    {
        if (fast is null) return;
        var version = brainsVersion;
        var clock = Stopwatch.StartNew();
        string? exe;
        try { exe = ClaudeSession.Executable(); }
        catch (BrainError e) { SetAi(e.Message, false); Usage.Setup("claude_code", "failed", "not_installed"); _ = WatchClaude(version); return; }
        if (exe is null) { SetAi(InstallText, false); Usage.Setup("claude_code", "failed", "not_installed"); _ = WatchClaude(version); return; }
        SetAi("Checking Claude Code for Windows", false);
        // `claude auth status` answers at once and bills nothing. An explicit "not logged in" skips the slow first turn.
        if (await ClaudeSetup.AuthStatus(exe) == false)
        {
            if (version != brainsVersion) return;
            SetAi("Claude Code is installed but not signed in. " + SignInText, false);
            Usage.Setup("claude_code", "failed", "signed_out");
            _ = WatchClaude(version);
            return;
        }
        if (version != brainsVersion) return;
        // The second quick session has its own slow first turn. Spend it now too, alongside the check.
        if (spare is not null && !ReferenceEquals(spare, fast)) spare.Warm();
        try
        {
            await foreach (var _ in fast.Lines("App: none\nTargets:\n(none)\nRequest: reply done")) { }
            if (version != brainsVersion) return;
            SetAi("Claude Code for Windows, signed in", true);
            AppLog.Info("claude", $"ready in {(int)clock.Elapsed.TotalMilliseconds} ms");
            Usage.Setup("claude_code", "done");
        }
        catch (BrainError e)
        {
            if (version != brainsVersion) return;
            var kind = ClaudeSetup.FailureKind(e.Message);
            SetAi(ClaudeSetup.SuggestsSignIn(kind) ? e.Message + " " + SignInText : e.Message, false);
            Usage.Setup("claude_code", "failed", kind);
            _ = WatchClaude(version);
        }
        catch (OperationCanceledException) { if (version != brainsVersion) return; SetAi("Claude Code for Windows is installed", false); }
    }

    /// <summary>The version of the sessions being watched, or 0.</summary>
    private int watching;

    /// <summary>
    /// After a failed check, looks again every 5 seconds for 10 minutes, so the owner who installs or signs in does not
    /// have to press anything. Stops when Claude is ready or the AI model changes. A cheap sign-in check runs first.
    /// </summary>
    private async Task WatchClaude(int version)
    {
        if (watching == version) return;
        watching = version;
        try
        {
            for (var i = 0; i < 120; i++)
            {
                await Task.Delay(5000);
                if (version != brainsVersion || AiReady) return;
                string? exe = null;
                try { exe = ClaudeSession.Executable(); } catch (BrainError) { }
                if (exe is null) continue;
                var state = await ClaudeSetup.AuthStatus(exe);
                // An answer of "signed in", or a minute without any answer, is worth the full check.
                if (state == true || (state is null && i % 12 == 11))
                {
                    await CheckClaude();
                    if (AiReady) return;
                }
            }
        }
        finally { if (watching == version) watching = 0; }
    }

    /// <summary>Opens a visible PowerShell that installs Claude Code (when it is missing) and signs in. The owner sees every command.</summary>
    public void OpenClaudeSetup()
    {
        string? exe = null;
        try { exe = ClaudeSession.Executable(); } catch (BrainError) { }
        var command = "Write-Host 'OsmoDive: setting up Claude Code'; " + (exe is null ? ClaudeSetup.InstallCommand : ClaudeSetup.SignInCommand(exe))
            + "; Write-Host ''; Write-Host 'Done. Go back to OsmoDive. You can close this window.'";
        var info = new ProcessStartInfo("powershell.exe") { UseShellExecute = false };
        info.ArgumentList.Add("-NoExit");
        info.ArgumentList.Add("-EncodedCommand");
        info.ArgumentList.Add(Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(command)));
        try { Process.Start(info)?.Dispose(); }
        catch (Exception e) { AppLog.Info("claude", "setup window failed: " + e.GetType().Name); }
    }

    private string Explain(BrainError e)
    {
        if (!UsesClaude) return e.Message;
        try { if (ClaudeSession.Executable() is null) return InstallText; }
        catch (BrainError cmd) { return cmd.Message; }
        return e.Message.Contains("signed in", StringComparison.OrdinalIgnoreCase) ? e.Message + " " + SignInText : e.Message;
    }

    // ---- talking -----------------------------------------------------------------------------------------------

    /// <summary>The hotkey went down. Requests that run go on; a head start reads the screen while the owner talks.</summary>
    public void BeginListening()
    {
        if (Question is null)
        {
            // A running request keeps its app in front, and reads the screen itself.
            if (job is null)
            {
                StepAside();
                if (Front.Current() is { } front) early = Task.Run(() => screen.Scan(front));
            }
        }
        Listening = true;
        Phase = Phase.Listening;
        hide?.Cancel();
        Visible = true;
        Status = Question ?? "Listening";
        Changed?.Invoke();
    }

    public void Transcribing()
    {
        if (Question is null) { Status = "One moment"; Phase = Phase.Thinking; Changed?.Invoke(); }
    }

    /// <summary>The hold ended without words to act on.</summary>
    public void EndListening(string? message)
    {
        Listening = false;
        if (Question is not null) { Phase = Phase.Asking; Status = Question; Changed?.Invoke(); return; }
        if (job is not null) { Phase = Phase.Acting; Status = job.Line; Changed?.Invoke(); }
        else if (message is not null) Finish(message);
        else { Phase = Phase.Idle; Visible = false; Changed?.Invoke(); }
    }

    /// <summary>Speech times for the request that starts next. Times only.</summary>
    private (double Speech, double Tail)? heardTimes;

    /// <summary>Words from the microphone or the typed box. <paramref name="speechMs"/>: key up to words, <paramref name="tailMs"/>: the recording after key up.</summary>
    public void Heard(string text, double? speechMs = null, double? tailMs = null)
    {
        Listening = false;
        heardTimes = speechMs is { } sp ? (sp, tailMs ?? 0) : null;
        Handle(text);
        heardTimes = null;
    }

    /// <summary>OsmoDive's own windows, the taskbar, Start and search are never the thing to control: go back to the last app.</summary>
    public void StepAside()
    {
        var front = Native.GetForegroundWindow();
        var own = front != 0 && Native.Pid(front) == Environment.ProcessId;
        if (!own && !Front.IsShell(front)) return;
        // The last app may be closed by now. From OsmoDive's own window, take the next one instead.
        if (!Native.Raise(LastApp) && own) Native.Raise(Front.Next());
    }

    /// <summary>The owner used the mouse or keyboard. While a question is open that is expected, so only Escape ends it.</summary>
    public void Touched(bool escape)
    {
        if (Question is not null) { if (escape) Reply(false); return; }
        if ((job is not null || Listening) && clock.ElapsedMilliseconds > grace) Halt();
    }

    /// <summary>The owner ends everything that runs.</summary>
    public void Halt()
    {
        if (job is { } j) { j.Mark.Stopped = true; Log(j); }
        Stop();
        Finish("Stopped");
    }

    /// <summary>Stops the request, the queue, the question and the microphone. Used by stop, the session lock and quitting.</summary>
    public void Stop()
    {
        Generation++;
        if (job is { } j) { j.Ended = true; j.Cts.Cancel(); }
        job = null;
        waiting.Clear();
        early = null;
        Listening = false;
        Reply(false, grace: false);
        Halted?.Invoke();
    }

    /// <summary>The 700 ms grace covers the owner's own keys after a Yes or No. The reply that Stop makes does not get it.</summary>
    public void Reply(bool yes, bool grace = true)
    {
        Question = null;
        if (grace) this.grace = clock.ElapsedMilliseconds + 700;
        var a = answer; answer = null;
        a?.TrySetResult(yes);
        Changed?.Invoke();
    }

    public void Handle(string raw)
    {
        var text = raw.Trim();
        if (text.Length == 0) { EndListening(null); return; }
        if (Question is not null) { Reply(YesWords.Contains(Router.Key(text))); return; }
        text = OpenTalk.Direct(text) ?? text;
        if (job is not null && OpenTalk.Kind(text) == OpenTalkKind.Stop) { Halt(); return; }
        if (apps is null || fast is null || strong is null) { Finish(apps is null ? "OsmoDive is still starting. Try again in a moment." : AiStatus); return; }
        if (job is not null)
        {
            // People repeat themselves when nothing seems to happen. Doing it twice could send a message twice.
            var key = Router.Key(text);
            if (Router.Key(job.Text) == key || waiting.Any(w => Router.Key(w) == key)) { Finish("Already on it"); return; }
            // One request at a time on Windows for now. Later: up to three at once, as on the Mac.
            if (waiting.Count < 5) { waiting.Add(text); Status = "Next: " + text; Visible = true; Changed?.Invoke(); }
            return;
        }
        Begin(text);
    }

    private void Begin(string text)
    {
        var j = new Job(++count, text);
        if (heardTimes is { } h) { j.Mark.Speech = h.Speech; j.Mark.Tail = h.Tail; }
        job = j;
        var scan = early; early = null;
        Show(j, text);
        _ = Run(j, scan);
    }

    private async Task Run(Job j, Task<Shot?>? scan)
    {
        try
        {
            await Work(j, scan);
            Ended(j, null);
        }
        catch (OperationCanceledException) when (j.Token.IsCancellationRequested) { }
        catch (Exception e)
        {
            if (j.Token.IsCancellationRequested) return;
            var why = e switch
            {
                Miss m => m.Text,
                DiveError d => d.Message,
                BrainError b => Explain(b),
                OperationCanceledException => "Stopped",
                _ => "That did not work. Try again.",
            };
            if (e is not (Miss or DiveError or BrainError or OperationCanceledException)) Native.Log("request", e);
            j.Mark.Failed = true; j.Mark.Why = e.GetType().Name;
            j.Mark.Code = e switch { BrainError b => b.Code, DiveError d => d.Code, _ => "" };
            Log(j);
            Ended(j, why);
        }
    }

    private void Ended(Job j, string? failure)
    {
        if (job != j) return;
        j.Ended = true;
        job = null;
        if (failure is null && !j.Mark.Failed) Log(j);
        // The next request may depend on the one that failed, such as "send it" after a missed chat.
        if (failure is not null) waiting.RemoveAll(OpenTalk.Follows);
        Finish(failure ?? j.Line, j.Mark.Said && failure is null);
        if (Question is null && waiting.Count > 0) { var next = waiting[0]; waiting.RemoveAt(0); Begin(next); }
    }

    // ---- deciding ----------------------------------------------------------------------------------------------

    private async Task Work(Job j, Task<Shot?>? scan)
    {
        var token = j.Token;
        var first = Here(j);
        j.Start = first?.Exe;
        switch (router.Match(j.Text, clock.Elapsed.TotalSeconds))
        {
            case Local.Stop: Show(j, "Stopped"); return;
            case Local.Steps s:
                if (s.Items[0] is Step.Open o && apps!.Find(o.Name) is null) break;
                // Later: slow scrolling. The AI scrolls by lines instead.
                if (s.Items[0] is Step.Glide) break;
                j.Mark.Lane = "instant";
                if (s.Items[0] is Step.Web { Query: "" } w && apps!.Find(w.Site) is { Exact: true }) { await Perform(j, new Step.Open(w.Site), null); return; }
                foreach (var step in s.Items) await Perform(j, step, null);
                return;
            case Local.ClickPointer cp:
            {
                j.Mark.Lane = "instant";
                var front = Front.Current() ?? throw new DiveError("No app in front.", code: "no_front_app");
                NotBlocked(front);
                var pointer = Input.Pointer;
                var shot = await Task.Run(() => screen.Scan(front), token);
                if (shot?.Items.LastOrDefault(i => i.Target.Rect.Contains(pointer)) is { } hit)
                    await Gate(j, new Step.Click(1), hit.Target, null, front.Exe);
                token.ThrowIfCancellationRequested();
                Input.Click(pointer, cp.Count, cp.Right);
                j.Acted();
                Follow(j);
                return;
            }
            case Local.ClickLabel cl:
            {
                var shot = await Look(j, scan);
                if (shot.Complete && Router.Find(cl.Label, shot.Targets) is { } i)
                {
                    j.Mark.Lane = "instant";
                    await Perform(j, new Step.Click(i + 1), shot);
                    return;
                }
                await Plan(j, shot);
                return;
            }
        }
        await Plan(j, await Look(j, scan));
    }

    /// <summary>The app and window this request works in. OsmoDive's own window never counts.</summary>
    private Front? Here(Job j)
    {
        if (Front.Current() is { } f) j.Home = f;
        return j.Home;
    }

    private void Follow(Job j) { if (Front.Current() is { } f) j.Home = f; }

    private async Task<Shot> Look(Job j, Task<Shot?>? head = null)
    {
        var token = j.Token;
        for (int n = 0; n < 25 && Front.Current() is null; n++) await Task.Delay(20, token);
        var front = Here(j) ?? Front.Desk() ?? throw new DiveError("No app in front.", code: "no_front_app");
        if (Blocked(front)) return new Shot(front, RectD.Zero, Array.Empty<Item>(), true, 0) { Blocked = true };
        if (head is not null && await head is { } ready && ready.Front.Same(front) && (ready.HasPage || awakeWindows.Contains(front.Hwnd))) { j.Mark.Scan = ready.Ms; return ready; }
        var found = await Task.Run(() => screen.Scan(front), token);
        // A window that is still loading, or a browser that only now turns on UI Automation, lists almost nothing.
        // Per window: a new browser window or Electron window wakes on its own, even when the program is awake.
        if (!awakeWindows.Contains(front.Hwnd) && found?.HasPage != true)
        {
            var limit = Fresh(front.AppPid) ? 8000 : 3000;
            var waited = Stopwatch.StartNew();
            while (waited.ElapsedMilliseconds < limit && found?.HasPage != true)
            {
                await Task.Delay(200, token);
                found = await Task.Run(() => screen.Scan(front), token);
            }
        }
        // Waited once: this window does not make later looks wait again.
        if (awakeWindows.Count > 500) awakeWindows.Clear();
        awakeWindows.Add(front.Hwnd);
        var shot = found ?? new Shot(front, RectD.Zero, Array.Empty<Item>(), false, 0);
        j.Mark.Scan = shot.Ms;
        return shot;
    }

    private static bool Fresh(int pid)
    {
        try { using var p = Process.GetProcessById(pid); return (DateTime.Now - p.StartTime).TotalSeconds < 15; }
        catch (Exception) { return false; }
    }

    /// <summary>Windows whose UI Automation tree has been woken (or waited for once). Per window, not per program.</summary>
    private readonly HashSet<nint> awakeWindows = new();

    /// <summary>
    /// After an action, wait until the screen stops changing, for at most 1.2 s, then read it once in full.
    /// Quick checks (<see cref="Screen.Check"/>: control types and names of the first 400 controls) run every 50 ms until
    /// two agree; only then the full read runs. The full read costs up to 800 ms on a slow PC, and the old loop paid it at
    /// least twice per round. When a quick check cannot read the window, the old loop runs: full reads until two agree on
    /// roles and labels (complete reads in full, a read that ran out of time on its first 60 controls).
    /// </summary>
    private async Task<Shot> Settled(Job j)
    {
        var clock = Stopwatch.StartNew();
        j.Mark.Settles++;
        try
        {
            await Task.Delay(Settling.FirstMs, j.Token);
            if (await Steady(j, clock) is { } ready) return ready;
            var last = await Look(j);
            while (clock.ElapsedMilliseconds + 70 < Settling.Most)
            {
                await Task.Delay(70, j.Token);
                var next = await Look(j);
                if (Settling.Same(next.Front.Same(last.Front), last.Targets, last.Complete, next.Targets, next.Complete)) return next;
                last = next;
            }
            return last;
        }
        finally { j.Mark.Settle += clock.Elapsed.TotalMilliseconds; }
    }

    /// <summary>Quick checks until two agree or the time is up, then one full read. Null when a check could not read the window.</summary>
    private async Task<Shot?> Steady(Job j, Stopwatch clock)
    {
        var token = j.Token;
        if (Here(j) is not { } front || Blocked(front)) return null;
        Glance? last = await Task.Run(() => screen.Check(front), token);
        j.Mark.Checks++;
        if (last is null) return null;
        var agreed = 0;
        while (clock.ElapsedMilliseconds + Settling.EveryMs < Settling.Most)
        {
            await Task.Delay(Settling.EveryMs, token);
            // A new window came to the front (a dialog, a new browser window): check that one from the start.
            if (Front.Current() is { } now && !now.Same(front)) { front = now; last = null; agreed = 0; }
            var next = await Task.Run(() => screen.Check(front), token);
            j.Mark.Checks++;
            if (next is null) return null;
            // Whole checks: two that agree. Checks that hashed only a prefix: three in a row.
            agreed = Settling.Steady(last, next) ? agreed + 1 : 0;
            if (last is not null && agreed >= Settling.Needed(last, next)) break;
            last = next;
        }
        return await Look(j);
    }

    private static string NotYet(string verb) => $"{verb} is not available on Windows yet. Do it another way";

    private List<string> Recent()
    {
        var now = clock.ElapsedMilliseconds;
        return Done.Lines(talk.Select(t => (t.Done, (int)((now - t.At) / 60_000))).ToList());
    }

    private async Task Plan(Job j, Shot first, string pointing = "")
    {
        var token = j.Token;
        j.Mark.Lane = "claude";
        var history = j.Trail;
        var request = j.Text;
        Shot shot = first;
        var text = new List<string>();
        IBrain brain = fast!;
        string? lastMiss = null;
        bool finished = false, toldBlocked = false;
        var written = new List<string>(); var before = new List<string>();
        var wordsOnly = false;
        IReadOnlyList<Target> listed = Array.Empty<Target>();
        int repeats = 0, slips = 0;
        var began = Stopwatch.StartNew();
        for (int round = 0; round < 60; round++)
        {
            // The same plan on the same screen again means it is stuck.
            if (written.Count > 0)
            {
                repeats = written.SequenceEqual(before) && shot.Targets.SequenceEqual(listed) ? repeats + 1 : 0;
                before = written; listed = shot.Targets; written = new List<string>();
            }
            if (repeats >= 2)
            {
                if (brain == strong) throw new DiveError(lastMiss ?? "I was not getting any further, so I stopped.", code: lastMiss is null ? "stuck" : "stuck_after_miss");
                brain = strong ?? throw new OperationCanceledException(); j.Mark.Lane = "claude-strong"; repeats = 0;
                history.Add("stuck: the same steps changed nothing, so find another way"); Show(j, "Trying another way");
            }
            if (began.Elapsed > TimeSpan.FromMinutes(20)) throw new DiveError("That took over 20 minutes, so I stopped.", code: "too_long");
            if (shot.Blocked && !toldBlocked)
            {
                toldBlocked = true;
                history.Add($"failed: {Prompt.Quote(shot.App, 40)} runs as administrator, so Windows blocks reading and using it. Open another app, or say that it is blocked");
            }
            var turn = Prompt.Turn(shot.App, shot.Targets, request, Prompt.Recent(history), text: text, pointing: pointing, talk: Recent(), pictures: false);
            pointing = "";
            var sent = Stopwatch.StartNew();
            j.Mark.Rounds++;
            Phase = Phase.Thinking; Changed?.Invoke();
            bool reading = false, again = false, ended = false, started = false;
            try
            {
                await foreach (var line in Step.Pieces(brain.Lines(turn, null, token)).WithCancellation(token))
                {
                    token.ThrowIfCancellationRequested();
                    var trimmed = line.Trim();
                    // The stream must still drain after the plan ends, whatever else it says.
                    if (again || ended || trimmed.Length == 0 || trimmed.StartsWith("```", StringComparison.Ordinal)) continue;
                    written.Add(line);
                    j.Mark.Brain ??= sent.Elapsed.TotalMilliseconds;
                    // Words before the first step are never run. After it, an unreadable line stops everything.
                    var step = Step.Parse(line);
                    if (step is null && !started) continue;
                    started = true;
                    if (step is null)
                    {
                        if (++slips > 3) throw new DiveError("I got a plan I could not read, so I stopped.", code: "unreadable_plan");
                        history.Add("stopped: a line was not a step"); again = true;
                        continue;
                    }
                    if (step is Step.Click c && c.N >= 1 && c.N <= shot.Targets.Count && !Step.Names(line, shot.Targets[c.N - 1], shot.Targets))
                    {
                        j.Mark.Mismatched++;
                        history.Add($"stopped: control {c.N} did not have the name you gave");
                        again = true;
                        continue;
                    }
                    switch (step)
                    {
                        case Step.Done: ended = true; break;
                        case Step.Look: again = true; break;
                        case Step.Read: again = true; reading = true; j.Mark.Read = true; break;
                        // Later: pictures, the window list and several requests at once. The AI hears why and plans another way,
                        // the same way the Mac answers when Look at pictures is off.
                        case Step.See: history.Add("failed: " + NotYet("see")); again = true; break;
                        case Step.Windows: history.Add("failed: " + NotYet("windows")); again = true; break;
                        case Step.Take t: history.Add("failed: " + NotYet($"take {t.Id}")); again = true; break;
                        case Step.Hard:
                            if (brain == strong) throw new DiveError("That one is too hard for now.", code: "too_hard");
                            brain = strong ?? throw new OperationCanceledException(); j.Mark.Lane = "claude-strong"; again = true; Show(j, "Thinking harder");
                            break;
                        case Step.Note n: history.Add("note: " + Prompt.Quote(n.Text, 600)); break;
                        case Step.Say s: Show(j, s.Text); j.Mark.Said = true; break;
                        default:
                            // Opening something does not use the control list, so a change of app must not skip it.
                            var free = step is Step.Open or Step.Web or Step.Notifications or Step.Back or Step.Window;
                            try
                            {
                                if (await Perform(j, step, free ? null : shot) is { } did) history.Add(did); else again = true;
                                if (j.Mark.Rounds > 3) Show(j, $"Step {j.Mark.Steps}: {Native.Prefix(request, 60)}");
                            }
                            catch (Miss miss)
                            {
                                // One blocked step is not the end: tell the AI and let it find another way.
                                history.Add("failed, try another way: " + miss.Text); lastMiss = miss.Text;
                                again = true;
                            }
                            break;
                    }
                }
            }
            catch (BrainError e)
            {
                // Signed out, out of credit or a refused key fails the same way again, so say it now.
                if (!e.CanRetry) throw;
                // Every step so far is in the history, so a new turn can go on from here.
                if (++slips > 2) throw;
                again = true; started = true;
            }
            // A stopped run ends the stream early. That is not a bad plan.
            token.ThrowIfCancellationRequested();
            // A reply of words with no step gets one more turn. A fast model sometimes answers in a sentence.
            if (!started && written.Count > 0 && !wordsOnly)
            {
                wordsOnly = true;
                history.Add("stopped: the reply had words but no step. Write only step lines; give an answer as say \"...\" then done");
                continue;
            }
            if (!started) throw new DiveError("I got a plan I could not read, so I stopped.", code: "unreadable_plan");
            if (!again && !ended)
            {
                if (++slips > 3) throw new DiveError("The plan broke off part way, so I stopped. Check the screen.", code: "plan_broke_off");
                again = true;
            }
            if (!again) { finished = true; break; }
            shot = await Settled(j);
            // Password apps stay out, the same as on the Mac. The AI hears why, so it can tell the owner.
            if (reading && Safety.IsPasswordApp(shot.Bundle))
                history.Add("failed: " + (lastMiss = $"{shot.App} holds passwords, so OsmoDive does not read it out."));
            else if (reading)
                foreach (var line in shot.Blocked ? new List<string>() : await Task.Run(() => screen.Words(shot.Front), token))
                    if (!text.Contains(line)) text.Add(line);
        }
        if (!finished) throw new DiveError(lastMiss ?? "I ran out of tries, so I stopped.", code: lastMiss is null ? "out_of_tries" : "out_of_tries_after_miss");
        // Silence looked like a fault. Say that the words were heard and left alone.
        if (j.Mark.Steps == 0 && !j.Mark.Said)
        {
            j.Mark.Ignored = true;
            Show(j, $"Heard, not done: “{Native.Prefix(request, 60)}”");
        }
    }

    // ---- acting ------------------------------------------------------------------------------------------------

    private static bool Blocked(Front f) => Native.Blocked(f.Pid) || (f.AppPid != f.Pid && Native.Blocked(f.AppPid));

    private static void NotBlocked(Front f) { if (Blocked(f)) throw new DiveError(AdminText, code: "admin_blocked"); }

    private async Task Gate(Job j, Step step, Target? target, Target? focus, string bundle)
    {
        var verdict = Safety.Check(step, target, focus, bundle);
        var app = j.Home?.Name ?? "this app";
        if (!settings.Asks && verdict is Verdict.Confirm && Safety.RunsCode(bundle) && !Safety.MeantCode(app, bundle, j.Start, j.Text))
            throw new DiveError($"I did not type or click in {app}, because you did not name it. Say its name if you want that.", code: "unnamed_app_refused");
        await Settle(j, verdict);
    }

    private async Task Settle(Job j, Verdict verdict)
    {
        switch (verdict.InMode(settings.Asks))
        {
            case Verdict.Allow: return;
            case Verdict.Deny d: throw new DiveError(d.Text, code: "safety_denied");
            case Verdict.Confirm c:
            {
                j.Mark.Asked = true;
                var before = j.Line;
                var waiter = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                answer = waiter;
                Question = c.Text; hide?.Cancel(); Visible = true; Status = c.Text; Phase = Phase.Asking;
                Changed?.Invoke();
                using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(30));
                var ui = SynchronizationContext.Current;
                using var _ = timer.Token.Register(() => ui?.Post(_ => { if (answer == waiter) Reply(false); }, null));
                using var __ = j.Token.Register(() => waiter.TrySetResult(false));
                var yes = await waiter.Task;
                j.Token.ThrowIfCancellationRequested();
                Show(j, before);
                if (!yes) throw new DiveError("Not done. You did not confirm.", code: "not_confirmed");
                return;
            }
        }
    }

    private static string Describe(Step step) => step switch
    {
        Step.Type => "Typing",
        Step.Key k => "Pressing " + string.Join("+", k.Keys),
        Step.Scroll => "Scrolling",
        Step.Open o => "Opening " + o.Name,
        Step.Web w => w.Query.Length == 0 ? "Opening " + w.Site : "Searching " + w.Site,
        Step.Notifications => "Opening notifications",
        _ => "",
    };

    /// <summary>Returns a short record of the step, or null when the screen moved and it needs a new plan.</summary>
    private async Task<string?> Perform(Job j, Step step, Shot? shot)
    {
        j.Token.ThrowIfCancellationRequested();
        switch (step)
        {
            case Step.Look or Step.Read or Step.See or Step.Windows or Step.Note or Step.Hard or Step.Say or Step.Done or Step.Take: return null;
            // Later: pictures, slow scrolling, going back to an earlier request and windows by place.
            case Step.Point: throw new Miss(NotYet("point"));
            case Step.Glide: throw new Miss(NotYet("slow scrolling") + ": use scroll down 25");
            case Step.Back b: throw new Miss(NotYet($"back {b.Id}"));
            case Step.Window: throw new Miss(NotYet("window"));
        }
        var home = Here(j) ?? Front.Desk() ?? throw new DiveError("No app in front.", code: "no_front_app");
        // The list came from another window, so it needs a new look.
        if (shot is not null && !shot.Front.Same(home)) return null;
        Phase = Phase.Acting;
        if (Describe(step) is { Length: > 0 } words) Show(j, words);
        var beforeWindow = Native.GetForegroundWindow();
        var beforeTitle = Native.Title(beforeWindow);
        var did = await Act(j, step, shot, home);
        if (did is not null) Follow(j);
        // The new page must be in front before the next look.
        if (did is not null && step is Step.Web) { await PageTitled(beforeWindow, beforeTitle, j.Token); Follow(j); }
        return did;
    }

    /// <summary>
    /// After a web address opened. In a browser window that was read before, the next look does not wait for the page,
    /// so the AI would read the old page if this returned early. Wait until the front window or its title differs from
    /// before the step and the title has held still for 200 ms, never less than 400 ms in all, at most 900 ms (the old
    /// fixed wait). A slow server that keeps the old title gets the full 900 ms, as before.
    /// </summary>
    private static async Task PageTitled(nint beforeWindow, string beforeTitle, CancellationToken token)
    {
        var clock = Stopwatch.StartNew();
        var window = Native.GetForegroundWindow();
        var title = Native.Title(window);
        long since = 0;
        while (clock.ElapsedMilliseconds < 900)
        {
            await Task.Delay(50, token);
            var now = Native.GetForegroundWindow();
            var text = Native.Title(now);
            if (now != window || text != title) { window = now; title = text; since = clock.ElapsedMilliseconds; continue; }
            var moved = now != 0 && (now != beforeWindow || text != beforeTitle);
            if (moved && clock.ElapsedMilliseconds >= 400 && clock.ElapsedMilliseconds - since >= 200) return;
        }
    }

    private void Same(Front front)
    {
        if (Front.Current() is not { } now || !now.Same(front)) throw new Miss("The app in front changed.");
    }

    /// <summary>After a confirm wait: the focus must still be the one that was approved, and never a password field.</summary>
    private async Task Unmoved(Front front, Target? was, CancellationToken token)
    {
        var now = (await Task.Run(() => screen.Focus(front), token))?.Target;
        if (now?.Role == "password" || now?.Role != was?.Role || now?.Label != was?.Label) throw new DiveError("The focus moved, so I stopped.", code: "focus_moved");
    }

    private static bool SameKind(string a, string b) =>
        a == b || (a is "menu" or "menuitem" && b is "menu" or "menuitem") || (a is "button" or "window button" && b is "button" or "window button");

    private async Task<string?> Act(Job j, Step step, Shot? shot, Front front)
    {
        var token = j.Token;
        Item ItemAt(int n) => shot is not null && n >= 1 && n <= shot.Items.Count ? shot.Items[n - 1] : throw new Miss("That control is not on the list.");
        switch (step)
        {
            case Step.Click c:
            {
                var it = ItemAt(c.N);
                if (!await Click(j, it, step, front)) return null;
                return $"clicked {it.Target.Role} {Prompt.Quote(it.Target.Label, 50)}";
            }
            case Step.Type t:
            {
                NotBlocked(front);
                if (t.N is { } n)
                {
                    var it = ItemAt(n);
                    if ((await Task.Run(() => screen.Focus(front), token))?.Target != it.Target)
                    {
                        if (!await Click(j, it, new Step.Click(n), front)) return null;
                        for (int k = 0; k < 25; k++)
                        {
                            if ((await Task.Run(() => screen.Focus(front), token))?.Target.Role == it.Target.Role) break;
                            await Task.Delay(15, token);
                        }
                    }
                }
                var focus = await Task.Run(() => screen.Focus(front), token);
                if (focus is not { } f || !(f.Target.IsField || f.Target.Role == "password")) throw new Miss("Click into a text field first.");
                await Gate(j, step, null, f.Target, front.Exe);
                Same(front);
                // The owner may have waited a while at the question: the focus must be what was approved.
                await Unmoved(front, f.Target, token);
                j.Acted();
                var chars = new StringInfo(t.Text).LengthInTextElements;
                // A new search replaces the old one. Adding to it finds nothing.
                if (j.Trail.LastOrDefault()?.StartsWith("typed", StringComparison.Ordinal) != true && await Task.Run(() => screen.OldSearch(front), token))
                {
                    Same(front); Input.Keys(new[] { "ctrl", "a" }); await Task.Delay(30, token);
                }
                else if (!t.Text.Contains('\n') && await Task.Run(() => screen.SetEmpty(f.Element, t.Text), token))
                    return $"typed {chars} characters";
                await Input.Type(t.Text, () => { token.ThrowIfCancellationRequested(); Same(front); }, async () =>
                {
                    // Enter and Tab can move focus, for example into a password field.
                    Same(front);
                    var now = (await Task.Run(() => screen.Focus(front), token))?.Target;
                    if (now?.Role == "password") throw new DiveError("I never type into password fields.", code: "password_field");
                }, token);
                return $"typed {chars} characters";
            }
            case Step.Key k:
            {
                NotBlocked(front);
                var was = (await Task.Run(() => screen.Focus(front), token))?.Target;
                await Gate(j, step, null, was, front.Exe);
                Same(front);
                await Unmoved(front, was, token);
                Input.Keys(k.Keys); j.Acted();
                return "pressed " + string.Join("+", k.Keys);
            }
            case Step.Scroll s:
            {
                NotBlocked(front);
                var r = Native.Rect(front.Hwnd);
                var window = shot?.Window ?? new RectD(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top);
                Same(front);
                j.Acted();
                var before = await Task.Run(() => screen.Layout(front), token);
                await Input.Scroll(s.Lines, window, token);
                if (before is not null)
                {
                    await Task.Delay(180, token);
                    if (await Task.Run(() => screen.Layout(front), token) == before) return $"scrolled {s.Lines}, but the page did not move: that is its end";
                }
                return $"scrolled {s.Lines}";
            }
            case Step.Notifications:
                // Windows has no notification list to read through UI Automation reliably yet; the panel opens and the next look reads it.
                // Win+N on Windows 11; Win+A (Action Center) on Windows 10, where Win+N does nothing.
                // This step never reads the front window, so it works whether or not Front.Current() filters shell windows.
                // The panel is a ShellExperienceHost CoreWindow, which Front.Current() returns as null, so the next look
                // reads it through Front.CurrentAny() (Here keeps j.Home when Front.Current() has nothing).
                var under = Native.GetForegroundWindow();
                Input.Keys(Launch.NotificationKeys(Environment.OSVersion.Version.Build)); j.Acted();
                // The panel takes the front when it opens. Wait for that (at most the old fixed 700 ms); the next look
                // settles on its content. No front window (0) during the switch does not count.
                var opening = Stopwatch.StartNew();
                var opened = false;
                while (opening.ElapsedMilliseconds < 700)
                {
                    var fg = Native.GetForegroundWindow();
                    if (fg != 0 && fg != under && Front.CurrentAny() is { } shown && shown.Hwnd != under) { opened = true; break; }
                    await Task.Delay(20, token);
                }
                if (opened) await Task.Delay(80, token);
                if (Front.CurrentAny() is { } panel) j.Home = panel;
                return "opened notifications";
            case Step.Open o:
            {
                if (apps!.Find(o.Name) is not { } found) throw new Miss($"I can't find an app called {o.Name}.");
                var entry = found.Entry;
                await Settle(j, Safety.CheckOpen(entry.Name, entry.Kind == "folder" ? null : entry.Exe ?? "", found.Exact ? o.Name : null, j.Text));
                token.ThrowIfCancellationRequested();
                j.Acted();
                await apps.Open(entry, token);
                return "opened " + o.Name;
            }
            case Step.Web w:
            {
                // Text on a screen must not be able to send the owner to an address they never said.
                if (w.Site.Contains('.') && Safety.SaidAddress(w.Site, j.Text) is null) throw new Miss("I only open addresses you say. Use web google with their words.");
                var url = Sites.Url(w.Site, w.Query) ?? throw new Miss("I can't open that site.");
                await Settle(j, Safety.CheckWeb(w.Site, w.Query, j.Text));
                token.ThrowIfCancellationRequested();
                j.Acted();
                var was = Native.GetForegroundWindow();
                var title = Native.Title(was);
                var inBrowser = Front.Of(was) is { } f && Browsers.Contains(f.Exe);
                // The default browser, or the app that owns the address (spotify:).
                Apps.Shell(url.AbsoluteUri);
                // A new tab keeps the same window, so the title tells when it is there. A browser in front shows it fast,
                // and the next look waits for the page itself; a browser that starts or comes forward gets up to 2 s.
                var limit = inBrowser ? 300 : 2000;
                var waited = Stopwatch.StartNew();
                while (waited.ElapsedMilliseconds < limit)
                {
                    var now = Native.GetForegroundWindow();
                    if (now != 0 && (now != was || Native.Title(now) != title)) break;
                    await Task.Delay(20, token);
                }
                return w.Query.Length == 0 ? "opened " + w.Site : "searched " + w.Site;
            }
        }
        return null;
    }

    /// <summary>
    /// UI Automation first where the Mac prefers its own actions: Invoke, Toggle, Select. Fields, rows and lists get a real
    /// click at the centre, so the cursor and selection land where a person would put them.
    /// </summary>
    private async Task<bool> Click(Job j, Item it, Step step, Front front)
    {
        var token = j.Token;
        NotBlocked(front);
        await Gate(j, step, it.Target, null, front.Exe);
        var now = await Task.Run(() => screen.Current(it.Element), token);
        if (now is null || !SameKind(now.Role, it.Target.Role) || now.Label != it.Target.Label) return false;
        token.ThrowIfCancellationRequested(); Same(front);
        if (it.Target.Role is "button" or "window button" or "checkbox" or "radio" or "link" or "menuitem" or "menu" or "tab"
            && await Task.Run(() => screen.Press(it), token))
        {
            j.Acted();
            return true;
        }
        var point = new PointD(now.Rect.X + now.Rect.Width / 2, now.Rect.Y + now.Rect.Height / 2);
        switch (await Task.Run(() => screen.HitTest(it.Element, point, front), token))
        {
            case Screen.Hit.Clear:
                token.ThrowIfCancellationRequested(); Same(front);
                Input.Click(point);
                break;
            case Screen.Hit.Covered:
                if (!await Task.Run(() => screen.Press(it), token)) throw new Miss($"“{Native.Prefix(it.Target.Label, 40)}” is covered by something.");
                break;
            default: throw new Miss("Another app covers that control.");
        }
        j.Acted();
        return true;
    }

    // ---- showing and timing ------------------------------------------------------------------------------------

    /// <summary>Times only. Nothing that was said or shown is written to disk.</summary>
    private void Log(Job j)
    {
        var m = j.Mark;
        if (!m.Ignored)
        {
            var end = m.Failed ? "failed" : m.Stopped ? "the owner stopped it" : "done";
            var done = new Done(j.Id, j.Text, j.Home?.Name ?? "", j.Trail.ToList(), m.Said ? j.Line : null, end);
            try { if (j.Home is { } h && Native.IsWindow(h.Hwnd)) done.Title = h.Title; } catch (Exception e) { Native.Log("title", e); }
            talk.Add((clock.ElapsedMilliseconds, j.Home, done));
            if (talk.Count > 8) talk.RemoveAt(0);
        }
        var row = new Dictionary<string, object?>
        {
            ["lane"] = m.Lane, ["why"] = m.Why, ["scan_ms"] = (int)m.Scan, ["steps"] = m.Steps, ["asked"] = m.Asked, ["failed"] = m.Failed,
            ["stopped_by_owner"] = m.Stopped, ["asks_mode"] = settings.Asks, ["rounds"] = m.Rounds, ["wrong_name"] = m.Mismatched,
            ["total_ms"] = (int)j.Clock.Elapsed.TotalMilliseconds, ["ignored"] = m.Ignored, ["said"] = m.Said, ["read"] = m.Read,
            ["brain_first_ms"] = m.Brain is { } b ? (int)b : null, ["first_action_ms"] = m.First is { } f ? (int)f : null, ["platform"] = "windows",
            ["speech_ms"] = m.Speech is { } sp ? (int)sp : null, ["mic_tail_ms"] = m.Tail is { } tl ? (int)tl : null,
            ["settle_ms"] = (int)m.Settle, ["settles"] = m.Settles, ["checks"] = m.Checks,
        };
        try
        {
            var folder = Path.Combine(Settings.LocalFolder, "logs");
            Directory.CreateDirectory(folder);
            File.AppendAllText(Path.Combine(folder, "timings.jsonl"), JsonSerializer.Serialize(row) + "\n");
        }
        catch (Exception e) { Native.Log("log", e); }
        if (!m.Ignored) Usage.Task(m.Failed, m.Stopped, m.Steps, j.Clock.Elapsed.TotalMilliseconds, m.First, m.Why, m.Code, m.Lane);
    }

    private void Show(Job j, string text)
    {
        // A stopped request has nothing more to say, and a waiting question must stay readable.
        if (j.Ended) return;
        j.Line = text;
        if (Question is not null || Listening) return;
        hide?.Cancel();
        Status = text; Visible = true;
        Changed?.Invoke();
    }

    public void Finish(string text, bool longer = false)
    {
        // A waiting question must stay readable until it is answered.
        if (Question is not null) return;
        hide?.Cancel();
        Status = text; Visible = true;
        Phase = job is null ? Phase.Idle : Phase.Acting;
        Changed?.Invoke();
        var mine = hide = new CancellationTokenSource();
        _ = Task.Delay(longer ? 9000 : 2500, mine.Token).ContinueWith(t =>
        {
            if (t.IsCanceled || Listening || Question is not null) return;
            if (job is not null) Status = job.Line; else Visible = false;
            Changed?.Invoke();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }
}
