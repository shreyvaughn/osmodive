using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace OsmoDive.Core;

public abstract record Verdict
{
    public sealed record Allow : Verdict;
    public sealed record Confirm(string Text) : Verdict;
    public sealed record Deny(string Text) : Verdict;

    /// <summary>The "Never ask" mode runs what would have been asked. It never unlocks a refusal.</summary>
    public Verdict InMode(bool asks) => !asks && this is Confirm ? new Allow() : this;
}

/// <summary>
/// Every step from every lane passes here right before it runs.
/// Rules follow Freefall's gate.py (MIT), with label checks added.
/// On Windows the "bundle" argument is the process executable name, such as WindowsTerminal.exe.
/// </summary>
public static class Safety
{
    private const RegexOptions O = RegexOptions.CultureInvariant;

    private static readonly Regex Risky = new(PolicySpec.RiskyEnPattern, O);

    private static readonly Regex RiskyAbroad = new(BuildWordPattern(PolicySpec.RiskyAbroad), O);

    private static readonly Regex Shell = new(PolicySpec.ShellWindowsPattern, O);

    private static readonly Regex Runs = new(PolicySpec.RunsEnPattern, O);

    private static readonly Regex RunsAbroad = new(BuildWordPattern(PolicySpec.RunsAbroad), O);

    private static readonly Regex SecretField = new(BuildWordPattern(PolicySpec.SecretFieldLabels), O);

    private static readonly Regex CodeApps = new(PolicySpec.CodeAppsWindowsPattern, O);

    private static readonly Regex GuardedApps = new(
        @"(?i)\b(terminal|command prompt|powershell|windows powershell|cmd|registry editor|task scheduler|settings|credential manager|disk management|computer management|group policy|local group policy|services|warp|wezterm|alacritty|hyper|mintty|console|script editor|autohotkey)", O);

    private static readonly Regex PasswordApps = new("(?i)(" + string.Join("|", PolicySpec.SecretApps.Select(Regex.Escape)) + ")", O);

    /// <summary>Folds case and combining diacritics so accented buttons match policy terms (mirroring Swift Words.fold).</summary>
    internal static string Fold(string s)
    {
        var decomposed = s.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(decomposed.Length);
        foreach (var ch in decomposed)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
                sb.Append(ch == '’' ? '\'' : char.ToLowerInvariant(ch));
        }
        return sb.ToString();
    }

    private static string BuildWordPattern(IEnumerable<string> entries)
    {
        var parts = entries.Select(entry =>
        {
            var stem = entry.EndsWith('*');
            var word = Fold(stem ? entry[..^1] : entry);
            var escaped = Regex.Escape(word).Replace("\\ ", "\\s+");
            return stem ? escaped + "\\w*" : escaped;
        });
        return @"(?<!\w)(?:" + string.Join("|", parts) + @")(?!\w)";
    }

    internal static bool IsRisky(string label) => Risky.IsMatch(label) || RiskyAbroad.IsMatch(Fold(label));
    internal static bool IsRuns(string label) => Runs.IsMatch(label) || RunsAbroad.IsMatch(Fold(label));

    /// <summary>Apps that hold passwords or 2FA secrets. A picture of one is never taken.</summary>
    public static bool IsPasswordApp(string nameOrExe) => PasswordApps.IsMatch(nameOrExe);

    /// <summary>Typed text reaches a shell or code surface in these apps, so every entry is shown and asked.</summary>
    public static bool RunsCode(string bundle) => bundle.Length == 0 || CodeApps.IsMatch(bundle);

    /// <summary>True if target is a password role or a text field whose label indicates a secret or credential.</summary>
    public static bool IsSensitiveField(Target? target) =>
        target is not null && (target.Role == "password" || (target.IsField && SecretField.IsMatch(Fold(target.Label))));

    private static bool HasHidden(string text) => text.EnumerateRunes().Any(Hidden);

    /// <summary>Letters from more than one script (e.g., Latin + Cyrillic homoglyph spoof).</summary>
    internal static bool MixedScripts(string s)
    {
        var seen = new HashSet<int>();
        foreach (var r in s.EnumerateRunes())
        {
            if (!Rune.IsLetter(r)) continue;
            var v = r.Value;
            seen.Add(v switch
            {
                (>= 0x41 and <= 0x5A) or (>= 0x61 and <= 0x7A) or (>= 0xC0 and <= 0x24F) => 0,
                >= 0x370 and <= 0x3FF => 1,
                >= 0x400 and <= 0x52F => 2,
                _ => 3,
            });
        }
        return seen.Count > 1;
    }

    /// <summary>Normalizes text before shell inspection: NFKC fold, strip hidden/format chars, collapse IFS/quotes/carets.</summary>
    internal static string NormalizeForShell(string text)
    {
        var nfkc = text.Normalize(NormalizationForm.FormKC);
        var sb = new StringBuilder(nfkc.Length);
        foreach (var r in nfkc.EnumerateRunes())
        {
            if (r.Value is '\r' or '\n') { sb.Append(' '); continue; }
            if (Hidden(r)) continue;
            sb.Append(r.ToString());
        }
        var plain = Regex.Replace(sb.ToString(), @"\$\{?IFS\}?", " ", O);
        plain = Regex.Replace(plain, @"[\\'""`]", "", O);
        return plain.Replace("^", ""); // cmd escapes such as r^m^d^i^r
    }

    /// <summary>Characters that a question cannot show truthfully: line breaks, controls, invisible and text-direction marks.</summary>
    private static bool Hidden(Rune c) => Rune.GetUnicodeCategory(c) is UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.LineSeparator
        or UnicodeCategory.ParagraphSeparator or UnicodeCategory.PrivateUse or UnicodeCategory.Surrogate or UnicodeCategory.OtherNotAssigned;

    private static string Shown(string text)
    {
        var sb = new StringBuilder();
        foreach (var r in text.EnumerateRunes()) sb.Append(Hidden(r) ? "·" : r.ToString());
        return sb.ToString();
    }

    /// <summary>
    /// <paramref name="app"/> and <paramref name="bundle"/> describe what was found; bundle is null for a folder.
    /// <paramref name="alias"/> is set only for an exact match in the fixed name table, never for a guess from part of a name.
    /// </summary>
    public static Verdict CheckOpen(string app, string? bundle, string? alias, string request)
    {
        var label = Shown(app);
        if (GuardedApps.IsMatch(app) || (bundle is not null && RunsCode(bundle))) return new Verdict.Confirm($"Open {label}?");
        var said = " " + Router.Key(request) + " ";
        var named = new[] { app, alias ?? "" }.Select(Router.Key).Any(k => k.Length > 0 && said.Contains(" " + k + " ", StringComparison.Ordinal));
        return named ? new Verdict.Allow() : new Verdict.Confirm($"Open {label}? You did not name it.");
    }

    /// <summary>Going to an open window. Words that point at one window count as naming it, since the AI works out which one that is.</summary>
    public static Verdict CheckWindow(string app, string bundle, string request) =>
        CheckOpen(app, bundle, null, Place.Pointed(request) ? app : request);

    /// <summary>
    /// Text on a screen must not be able to pick an address. The owner said it exactly, or asked to go to its name: "open example" for example.com.
    /// Other words never count, and only .com is guessed. Null means not said, false means only the name was said.
    /// </summary>
    public static bool? SaidAddress(string site, string request)
    {
        static string Bare(string w) => w.StartsWith("www.", StringComparison.Ordinal) ? w[4..] : w;
        site = Bare(site.ToLowerInvariant());
        var edge = ".,!?;:\"'()“”‘’".ToCharArray();
        var words = request.ToLowerInvariant().Replace(" dot ", ".").Split((char[]?)null).Select(w => Bare(w.Trim(edge))).Where(w => w.Length > 0).ToList();
        if (words.Contains(site)) return true;
        var parts = site.Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length != 2 || parts[1] != "com") return null;
        for (int start = 1; start < words.Count; start++)
        {
            if (!new[] { "open", "visit", "to", "launch" }.Contains(words[start - 1])) continue;
            var joined = "";
            foreach (var w in words.Skip(start).Take(4)) { joined += w; if (joined == parts[0]) return false; }
        }
        return null;
    }

    /// <summary>Without questions, code apps get keys only when the owner's words or the app in front at the start point there.</summary>
    public static bool MeantCode(string app, string bundle, string? start, string request)
    {
        if (bundle == start) return true;
        var said = new HashSet<string>(Core.Text.Split(Router.Key(request), ' '));
        // Mac original: terminal, shell, command, code, script. powershell and cmd are added for Windows.
        return said.Overlaps(new[] { "terminal", "shell", "command", "code", "script", "powershell", "cmd" })
            || Core.Text.Split(Router.Key(app), ' ').Any(w => Core.Text.Count(w) > 2 && said.Contains(w));
    }

    /// <summary>A web address can carry text off this PC, so words the owner did not say are shown first.</summary>
    public static Verdict CheckWeb(string site, string query, string request)
    {
        if (HasHidden(site) || MixedScripts(site))
            return new Verdict.Deny("That web address contains unsafe characters.");
        var schemeMatch = Regex.Match(site, @"^\s*([a-zA-Z][a-zA-Z0-9+.\-]*):", O);
        if (schemeMatch.Success)
        {
            var scheme = schemeMatch.Groups[1].Value.ToLowerInvariant();
            if (!PolicySpec.AllowedWebSchemes.Contains(scheme, StringComparer.OrdinalIgnoreCase))
                return new Verdict.Deny("That web address scheme is not allowed.");
            if (!Uri.TryCreate(site.Trim(), UriKind.Absolute, out var parsed) || string.IsNullOrEmpty(parsed.Host))
                return new Verdict.Deny("That web address is invalid.");
            site = parsed.Host;
        }
        var said = new HashSet<string>(Core.Text.Split(Router.Key(request.ToLowerInvariant().Replace(" dot ", ".")), ' '));
        bool named;
        if (site.Contains('.'))
        {
            if (SaidAddress(site, request) is not { } exact) return new Verdict.Deny("I only open addresses you say.");
            named = exact;
        }
        else named = said.Contains(site) || (site == "google" && query.Length > 0) || (site == "x" && said.Contains("twitter"));
        var spoken = Core.Text.Split(Router.Key(query), ' ').All(said.Contains);
        if (named && spoken) return new Verdict.Allow();
        return new Verdict.Confirm(query.Length == 0 ? $"Open {site}?" : $"Search {site} for “{Shown(query)}”?");
    }

    // Mac original: cmd+l/t/f/c/a/z/shift+z/s/n/r/[/]/=/-, ctrl+tab, ctrl+shift+tab, shift+tab, cmd+tab.
    // cmd becomes ctrl, the app switcher becomes alt+tab, and redo ctrl+y is added.
    private static readonly HashSet<string> SafeCombos = new()
    {
        "ctrl+l", "ctrl+t", "ctrl+f", "ctrl+c", "ctrl+a", "ctrl+z", "ctrl+y", "ctrl+shift+z", "ctrl+s", "ctrl+n", "ctrl+r", "ctrl+[", "ctrl+]", "ctrl+=", "ctrl+-",
        "ctrl+tab", "ctrl+shift+tab", "shift+tab", "alt+tab",
    };
    private static readonly HashSet<string> SafeKeys = new() { "up", "down", "left", "right", "tab", "escape", "pageup", "pagedown", "home", "end" };

    /// <summary>Combos that open a system door. They are always shown first, whatever app is in front.</summary>
    /// <summary>Keys that reach a shell in one step. Refused in both modes; the open step starts apps instead.</summary>
    private static readonly Dictionary<string, string> Shut = new()
    {
        ["win+r"] = "I never open the Run box. Ask me to open the app instead.",
        ["win+x"] = "I never open the power user menu. It reaches the terminal.",
    };

    private static readonly Dictionary<string, string> Doors = new()
    {
        ["ctrl+alt+delete"] = "Open the security screen? It can sign out or shut down.",
        ["ctrl+shift+escape"] = "Open Task Manager? It can end programs.",
    };

    /// <summary><paramref name="focus"/> is the field that has the keyboard, when known.</summary>
    public static Verdict Check(Step step, Target? target, Target? focus, string bundle)
    {
        switch (step)
        {
            case Step.Click:
            {
                if (target is null) return new Verdict.Deny("That control is gone.");
                if (target.Label.Length == 0) return new Verdict.Confirm($"Click a {target.Role} with no name?");
                var ask = IsRisky(target.Label) || (RunsCode(bundle) && IsRuns(target.Label));
                return ask ? new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(target.Label, 60))}”?") : new Verdict.Allow();
            }
            case Step.Point p:
            {
                // The AI chose the name from a picture, so what Windows knows about that place counts as well.
                var names = new[] { p.Name, target?.Label ?? "" };
                if (names.Any(n => IsRisky(n) || (RunsCode(bundle) && IsRuns(n)))) return new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(p.Name, 60))}”?");
                // A real name that shares no word with the AI's name belongs to something around the place.
                var words = new HashSet<string>(Core.Text.Split(Router.Key(p.Name), ' '));
                if (!words.Overlaps(Core.Text.Split(Router.Key(target?.Label ?? ""), ' '))) return new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(p.Name, 60))}”? Only the AI can name it, from the picture.");
                return new Verdict.Allow();
            }
            case Step.Type t:
            {
                if (IsSensitiveField(target ?? focus)) return new Verdict.Deny("I never type into password fields.");
                if (Shell.IsMatch(NormalizeForShell(t.Text))) return new Verdict.Deny("That text is a dangerous shell command.");
                if (RunsCode(bundle))
                {
                    if (Core.Text.Count(t.Text) > 300) return new Verdict.Deny("That is too much text to check for this app.");
                    if (HasHidden(t.Text)) return new Verdict.Deny("I only type one plain line at a time in this app.");
                    return new Verdict.Confirm($"Type this here? {t.Text}");
                }
                // A tab moves focus to the next control, so it counts like a line break.
                if (t.Text.Any(Core.Text.IsNewline) || t.Text.Contains('\t')) return new Verdict.Confirm("Type several lines? Line breaks can send a message.");
                return new Verdict.Allow();
            }
            case Step.Key k:
            {
                var keys = k.Keys;
                var combo = string.Join("+", Keys.Modifiers.Where(keys.Contains).Concat(keys.Where(x => !Keys.Modifiers.Contains(x))));
                if (Shut.TryGetValue(combo, out var shut)) return new Verdict.Deny(shut);
                if (Doors.TryGetValue(combo, out var door)) return new Verdict.Confirm(door);
                if (combo == "ctrl+v")
                    return !RunsCode(bundle) && focus?.IsField == true ? new Verdict.Allow() : new Verdict.Confirm("Paste here? It can run or send something.");
                // Ctrl+R runs the program in code apps.
                if ((SafeCombos.Contains(combo) && !(combo == "ctrl+r" && RunsCode(bundle))) || keys.All(SafeKeys.Contains)) return new Verdict.Allow();
                if (combo == "return")
                {
                    // The role comes from the search subrole. Labels are app text and never decide.
                    if (!RunsCode(bundle) && focus?.Role == "search") return new Verdict.Allow();
                    return new Verdict.Confirm("Press Return? It can send or submit.");
                }
                // Outside a text field a single key can be an app shortcut.
                if (keys.Count == 1 && combo != "forwarddelete" && !RunsCode(bundle) && focus?.IsField == true) return new Verdict.Allow();
                return new Verdict.Confirm($"Press {combo}?");
            }
            case Step.Open o: return CheckOpen(o.Name, "", null, "");
            case Step.Web w: return CheckWeb(w.Site, w.Query, "");
            default: return new Verdict.Allow();
        }
    }
}
