namespace OsmoDive.Core;

/// <summary>
/// Small Windows rules with no Windows calls in them, so the tests can check them on any machine.
/// The app layer (Engine, Apps) calls these.
/// </summary>
public static class Settling
{
    /// <summary>How many controls from the top must agree when a read ran out of time.</summary>
    public const int Head = 60;

    /// <summary>
    /// Two reads after an action agree. Positions are ignored: a page that is still easing into place is settled for the AI.
    /// Complete reads must match in full. If either read stopped early (time or size), the first 60 controls must match.
    /// </summary>
    public static bool Same(bool samePlace, IReadOnlyList<Target> a, bool aComplete, IReadOnlyList<Target> b, bool bComplete)
    {
        if (!samePlace || a.Count == 0 || b.Count == 0) return false;
        if (aComplete && bComplete) return a.Count == b.Count && Match(a, b, a.Count);
        var n = Math.Min(Head, Math.Min(a.Count, b.Count));
        // A short read against a long one is not the same screen.
        if (n < Math.Min(Head, Math.Max(a.Count, b.Count))) return false;
        return Match(a, b, n);
    }

    /// <summary>Longest wait for the screen to settle after an action, in milliseconds.</summary>
    public const int Most = 1200;
    /// <summary>The first look after an action waits this long, and each quick check after it this long again.</summary>
    public const int FirstMs = 100, EveryMs = 50;

    /// <summary>How many agreeing pairs in a row mean settled: one for whole checks, two (three checks) when either hashed only a prefix.</summary>
    public static int Needed(Glance a, Glance b) => a.Whole && b.Whole ? 1 : 2;

    /// <summary>
    /// The quick checks between actions (<see cref="Glance"/>). Checks in a row that agree (<see cref="Needed"/>) mean the screen settled,
    /// and only then the full, slower read runs. Whole checks must match in full. A check that ran out of time is a
    /// prefix of the same breadth-first order, so the shorter one is compared against the start of the other, and it
    /// must hold at least 60 controls (or all of the longer one). Null means the check could not read the window.
    /// </summary>
    public static bool Steady(Glance? a, Glance? b)
    {
        if (a is null || b is null || a.Nodes.Count == 0 || b.Nodes.Count == 0) return false;
        if (a.Whole && b.Whole) return a.Nodes.SequenceEqual(b.Nodes);
        var n = Math.Min(a.Nodes.Count, b.Nodes.Count);
        if (n < Math.Min(Head, Math.Max(a.Nodes.Count, b.Nodes.Count))) return false;
        for (int i = 0; i < n; i++) if (a.Nodes[i] != b.Nodes[i]) return false;
        return true;
    }

    private static bool Match(IReadOnlyList<Target> a, IReadOnlyList<Target> b, int n)
    {
        for (int i = 0; i < n; i++)
            if (a[i].Role != b[i].Role || a[i].Label != b[i].Label) return false;
        return true;
    }
}

/// <summary>
/// One quick check of a window: a hash per control (type, name, visibility, field value, check mark) in breadth-first
/// order. Memory only, never stored or sent. <paramref name="Whole"/> is false when the time or the node limit cut the walk.
/// </summary>
public sealed record Glance(IReadOnlyList<int> Nodes, bool Whole);

/// <summary>When an app that open started counts as being in front.</summary>
public static class Launch
{
    /// <summary>
    /// Programs that only start the real app and then leave: Squirrel's Update.exe (Discord, Slack, Teams classic),
    /// and the Chrome and Edge helpers that start installed web apps. Their window never carries their name.
    /// </summary>
    private static readonly HashSet<string> Stubs = new(StringComparer.OrdinalIgnoreCase)
    {
        "update.exe", "chrome_proxy.exe", "msedge_proxy.exe",
    };

    public static bool IsStub(string? exe) => exe is not null && Stubs.Contains(FileName(exe));

    /// <summary>The last part of a Windows or URL path. Path.GetFileName does not split on backslashes off Windows, where the tests run.</summary>
    public static string FileName(string path) => path[(path.LastIndexOfAny(new[] { '\\', '/' }) + 1)..];

    /// <summary>The app is already the front app, so open has nothing to do.</summary>
    public static bool AlreadyFront(string kind, string? exe, string frontExe) =>
        kind is not ("folder" or "store" or "url") && exe is not null && exe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
        && !IsStub(exe) && !exe.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase)
        && frontExe.Equals(exe, StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// A new front window appeared after open. It is the app when:
    /// it belongs to the process open started or one of that process's children (the process tree);
    /// or its program has the expected name; or open could not know the program (stubs, Store and apps-folder ids, .url links).
    /// Folders count only for File Explorer.
    /// </summary>
    /// <param name="frontPids">The front window's process and app process, then their parents, nearest first.</param>
    public static bool Arrived(string kind, string? exe, int? startedPid, string frontExe, IReadOnlyCollection<int> frontPids)
    {
        if (kind == "folder") return frontExe.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase);
        if (startedPid is { } p && p > 0 && frontPids.Contains(p)) return true;
        if (exe is null || IsStub(exe) || (kind is "store" or "url" or "apps" && !exe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))) return true;
        if (exe.Contains('!') || exe.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) || exe.EndsWith(".url", StringComparison.OrdinalIgnoreCase)) return true;
        return frontExe.Equals(FileName(exe), StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Windows 11 (build 22000 and later) opens notifications with Win+N. On Windows 10, Win+A opens the Action Center that holds them.</summary>
    public static string[] NotificationKeys(int build) => build >= 22000 ? new[] { "win", "n" } : new[] { "win", "a" };
}

/// <summary>Internet shortcut files (.url), as Steam, Epic and some installers put in the Start menu.</summary>
public static class UrlShortcut
{
    /// <summary>The URL= line of the [InternetShortcut] section, or null when there is none or it is not an absolute address.</summary>
    public static Uri? Parse(string text)
    {
        var inSection = false;
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim().TrimEnd('\r');
            if (line.StartsWith('[') && line.EndsWith(']')) { inSection = line.Equals("[InternetShortcut]", StringComparison.OrdinalIgnoreCase); continue; }
            if (!inSection) continue;
            var eq = line.IndexOf('=');
            if (eq <= 0 || !line[..eq].Trim().Equals("URL", StringComparison.OrdinalIgnoreCase)) continue;
            var value = line[(eq + 1)..].Trim();
            if (!Uri.TryCreate(value, UriKind.Absolute, out var u)) return null;
            if (PolicySpec.BlockedShortcutSchemes.Contains(u.Scheme, StringComparer.OrdinalIgnoreCase)) return null;
            return u;
        }
        return null;
    }

    /// <summary>
    /// The program name Safety sees for a link. A file: link names its file (so scripts still ask first). A web or
    /// app scheme (steam:, https:) has no program of its own here.
    /// </summary>
    public static string? Program(Uri url) => url.IsFile ? Launch.FileName(Uri.UnescapeDataString(url.AbsolutePath)) : null;
}
