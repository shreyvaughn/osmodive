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

    private static readonly Regex Risky = new(@"(?i)\b(send|reply all|forward|delete|remove|erase|trash|discard|don['’]?t save|pay|buy|purchase|order|checkout|check out|subscribe|unsubscribe|transfer|withdraw|donate|submit|post|publish|tweet|share|invite|confirm|approve|accept|agree|authorize|allow|grant|install|uninstall|reset|format|sign out|log out|shut down|restart|deploy|merge|overwrite|replace|clear all|refund(?!\s+polic)|revoke|destroy|terminate|deactivate|force push|drop\s+(the\s+)?(database|table)|empty\s+(the\s+)?(recycle\s+)?bin|wire\s+(funds|money)|(close|cancel)\s+(my\s+|your\s+)?(account|subscription|membership|plan)|sign\s+(the\s+)?(contract|document|agreement))\b", O);

    // Mac original: the first line below (rm -rf, sudo, mkfs, dd, fork bomb, curl or wget piped to a shell, the Mac disk tools).
    // The second line adds PowerShell and cmd patterns for Windows.
    private static readonly Regex Shell = new(
        @"(?i)(rm\s+-[a-z]*r[a-z]*f|rm\s+-[a-z]*f[a-z]*r|\bsudo\b|\bmkfs\b|\bdd\s+if=|:\(\)\s*\{|curl[^|]*\|\s*(ba|z)?sh|wget[^|]*\|\s*(ba|z)?sh|\bdiskutil\s+erase|csrutil\s+disable" +
        @"|\biex\b|invoke-expression|(invoke-webrequest|iwr)[^|]*\|\s*iex|remove-item\b[^\n]*-recurse|\brd\s+/s|\brmdir\s+/s|\bdel\s+(/[a-z]\s+)*/[sq]\b|\bformat\s+[a-z]:|\breg\s+delete|set-executionpolicy|\bbcdedit|\bvssadmin\s+delete|\bcipher\s+/w" +
        @"|\b(ri|rm|del|erase|rmdir|rd|remove-item)\s[^\n]*\s-r(ecurse)?\b|\bicm\b|invoke-command|scriptblock\]?::create|start-process\b[^\n]*-verb\s+runas" +
        @"|\bdiskpart\b|\bmshta\b|-encodedcommand\b|\s-enc?\s|downloadstring|frombase64string|\bcertutil\b[^\n]*-urlcache|\bbitsadmin\b" +
        // Disks, accounts, scheduled tasks, ownership, the registry and loading code into system hosts.
        @"|\bformat-volume\b|\bclear-disk\b|\bremove-partition\b|\bshutdown(\.exe)?\b[^\n]*\s[/-][srpf]\b|\bnet(\.exe)?\s+(user|localgroup)\b|\bschtasks(\.exe)?\b[^\n]*[/-]create\b" +
        @"|\bwmic\b|\btakeown\b|\bicacls\b|\breg(\.exe)?\s+(add|import|load|restore)\b|\brundll32\b|\bregsvr32\b)", O);

    /// <summary>
    /// Other ways to write the same commands: split flags, a download that is saved and then run, and a shell handed to the network.
    /// Kept narrow, because a refusal holds in both modes. Anything broader typed in a code app still gets a question.
    /// </summary>
    private static readonly Regex ShellMore = new(@"(?i)(\brm\s+(-\S+\s+){0,8}(-[a-z]*r[a-z]*|--recursive)\s+(-\S+\s+){0,8}(-[a-z]*f[a-z]*|--force)(?!\S)|\brm\s+(-\S+\s+){0,8}(-[a-z]*f[a-z]*|--force)\s+(-\S+\s+){0,8}(-[a-z]*r[a-z]*|--recursive)(?!\S)|\b(curl|wget)\b[^|]*\|\s*(da|k)sh\b|\b(?:curl|wget)\b[^\n]{0,300}?\s(?:-[a-z]*o|--output|--output-document|>)[\s=]*(?<saved>[^\s;&|]+)[^\n]{0,300}?(?:&&|;)\s*(?:ba|z|da|k)?sh\s+(?:\./)?\k<saved>(?![^\s;&|])|/dev/tcp/|\b(nc|ncat|netcat)\s[^\n|;]{0,120}?-[a-z]*e\s+\S*(sh|cmd|powershell)(\.exe)?(?!\S)|\bchmod\s+(-\S+\s+){0,8}-R\s+0?777\s+/(?!\S))", O);

    /// <summary>Labels of plain fields that hold a secret: a password that is shown, a code or a key. A wrong match only costs a question.</summary>
    private static readonly Regex SecretLabels = new(@"(?i)(?<!\w)(password|passcode|passphrase|(api|secret|private|recovery) key|(api|access|auth) token|client secret|(verification|security|authentication|one[- ]time|two[- ]factor|2fa|recovery|backup) code|otp|totp|cvv2?|cvc2?|ssn|social security number|(recovery|seed) phrase|passwort|kennwort|mot de passe|contrase[nñ]a|wachtwoord|senha|has[lł]o|heslo)(?!\w)|^\W*((enter|your|card|new|confirm)\s+)*pin(\s+(code|number))?\W*$", O);

    private static readonly Regex Runs = new(@"(?i)\b(run|execute|debug|paste|play|start|launch|continue)\b", O);

    // Mac original: bundle IDs (com.apple.dt., iterm, raycast, xcode, automator, shortcuts, keyboardmaestro...). Windows matches executable names.
    /// <summary>Apps where typed or pasted text can run as code. Matched broadly: a wrong match only costs a question.</summary>
    private static readonly Regex CodeApps = new(
        @"(?i)(windowsterminal|\bwt\.exe|cmd\.exe|powershell|pwsh|\bwsl|bash|conhost|mintty|wezterm|alacritty|hyper|tabby|warp|kitty|ghostty|" +
        @"\bpythonw?\b|\bpy\.exe|\bnode\.exe|\bssh\.exe|diskpart|cscript|wscript|mshta|\bruby|\birb\b|perl|\bphp|sqlcmd|\bpsql|\bmysql|" +
        @"\bcode\b|vscode|vscodium|cursor|windsurf|devenv|rider|idea|pycharm|webstorm|sublime_text|notepad\+\+|\bzed\b|" +
        @"claude|chatgpt|codex|autohotkey|powertoys|powerautomate|pad\.console|taskscheduler|taskschd|regedit|\bmmc\b|jupyter|rstudio|docker|putty|mobaxterm|dbeaver|datagrip|tableplus|pgadmin|opencode|antigravity|" +
        // Start and Windows search: typed words plus Return run a program, like the Run box.
        @"searchhost|searchapp|searchui|startmenuexperiencehost)", O);

    private static readonly Regex GuardedApps = new(
        @"(?i)\b(terminal|command prompt|powershell|windows powershell|cmd|registry editor|task scheduler|settings|credential manager|disk management|computer management|group policy|local group policy|services|warp|wezterm|alacritty|hyper|mintty|console|script editor|autohotkey)", O);

    private static readonly Regex PasswordApps = new(@"(?i)(1password|agilebits|bitwarden|keepassxc|keepass|dashlane|lastpass|enpass|nordpass|proton ?pass|roboform|keeper|credential manager|credentialuibroker|strongbox|authy|authenticator|yubico)", O);

    /// <summary>Apps that hold passwords. A picture of one is never taken.</summary>
    public static bool IsPasswordApp(string nameOrExe) => PasswordApps.IsMatch(nameOrExe);

    /// <summary>A one-line field whose name says it holds a secret. Messages, documents and searches never count.</summary>
    internal static bool SecretField(Target? field) => field is { Role: "field" } && SecretLabels.IsMatch(Compatible(field.Label));

    /// <summary>Wide letters and digits made plain. Broken text, which cannot be converted, stays as it is.</summary>
    private static string Compatible(string text)
    {
        try { return text.Normalize(NormalizationForm.FormKC); }
        catch (ArgumentException) { return text; }
    }

    /// <summary>Text the way a shell could end up reading it: wide letters made plain, invisible marks, quotes and escapes taken out.</summary>
    internal static string ShellText(string text)
    {
        var sb = new StringBuilder();
        foreach (var r in Compatible(text).EnumerateRunes())
        {
            if (Rune.GetUnicodeCategory(r) == UnicodeCategory.Format) continue;
            // PowerShell reads the longer dashes as a plain one.
            sb.Append(r.Value is >= 0x2013 and <= 0x2015 ? "-" : r.ToString());
        }
        var plain = Regex.Replace(sb.ToString(), @"\\\r?\n", "", O);
        plain = Regex.Replace(plain, @"\$\{?IFS\}?(\$[0-9])?", " ", O);
        plain = Regex.Replace(plain, @"[\\'""`]", "", O);
        return plain.Replace("^", ""); // cmd escapes such as r^m^d^i^r
    }

    /// <summary>Typed text reaches a shell in these apps, so every entry is shown and asked.</summary>
    public static bool RunsCode(string bundle) => bundle.Length == 0 || CodeApps.IsMatch(bundle);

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
        var said = new HashSet<string>(Core.Text.Split(Router.Key(request.ToLowerInvariant().Replace(" dot ", ".")), ' '));
        bool named;
        if (site.Contains('.'))
        {
            // Only a plain address: no other scheme, no hidden characters and no letters that look like others.
            if (Sites.Name(site) is null || SaidAddress(site, request) is not { } exact) return new Verdict.Deny("I only open addresses you say.");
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
                var ask = Risky.IsMatch(target.Label) || (RunsCode(bundle) && Runs.IsMatch(target.Label));
                return ask ? new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(target.Label, 60))}”?") : new Verdict.Allow();
            }
            case Step.Point p:
            {
                // The AI chose the name from a picture, so what Windows knows about that place counts as well.
                var names = new[] { p.Name, target?.Label ?? "" };
                if (names.Any(n => Risky.IsMatch(n) || (RunsCode(bundle) && Runs.IsMatch(n)))) return new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(p.Name, 60))}”?");
                // A real name that shares no word with the AI's name belongs to something around the place.
                var words = new HashSet<string>(Core.Text.Split(Router.Key(p.Name), ' '));
                if (!words.Overlaps(Core.Text.Split(Router.Key(target?.Label ?? ""), ' '))) return new Verdict.Confirm($"Click “{Shown(Core.Text.Prefix(p.Name, 60))}”? Only the AI can name it, from the picture.");
                return new Verdict.Allow();
            }
            case Step.Type t:
            {
                if ((target ?? focus)?.Role == "password") return new Verdict.Deny("I never type into password fields.");
                // A backslash is an escape in one shell and part of a path in another, so the text is read both ways.
                var readings = new[] { ShellText(t.Text), ShellText(t.Text.Replace('\\', '/')) };
                if (readings.Any(r => Shell.IsMatch(r) || ShellMore.IsMatch(r))) return new Verdict.Deny("That text is a dangerous shell command.");
                if (RunsCode(bundle))
                {
                    if (Core.Text.Count(t.Text) > 300) return new Verdict.Deny("That is too much text to check for this app.");
                    if (t.Text.EnumerateRunes().Any(Hidden)) return new Verdict.Deny("I only type one plain line at a time in this app.");
                    return new Verdict.Confirm($"Type this here? {t.Text}");
                }
                if ((target ?? focus) is { } field && SecretField(field))
                    return new Verdict.Confirm($"Type into “{Shown(Core.Text.Prefix(field.Label, 60))}”? It looks like a field for a password or code.");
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
