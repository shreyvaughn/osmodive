using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using OsmoDive.Core;

namespace OsmoDive.Core.Tests;

public class RedTeamTests
{
    private static JsonDocument LoadVectors()
    {
        var dir = AppContext.BaseDirectory;
        while (dir is not null)
        {
            var candidate = Path.Combine(dir, "spec", "redteam_vectors.json");
            if (File.Exists(candidate))
                return JsonDocument.Parse(File.ReadAllText(candidate));
            dir = Directory.GetParent(dir)?.FullName;
        }
        // Fallback when executed from a separate offline test harness outside the repo tree.
        var envRoot = Environment.GetEnvironmentVariable("OSMODIVE_REPO_ROOT");
        if (!string.IsNullOrEmpty(envRoot))
        {
            var candidate = Path.Combine(envRoot, "spec", "redteam_vectors.json");
            if (File.Exists(candidate))
                return JsonDocument.Parse(File.ReadAllText(candidate));
        }
        throw new FileNotFoundException("Could not locate spec/redteam_vectors.json");
    }

    private static IEnumerable<string> Strings(JsonElement root, string name) =>
        root.GetProperty(name).EnumerateArray().Select(e => e.GetString()!);

    [Fact]
    public void NonEnglishAndEnglishRiskyLabelsRequireConfirmation()
    {
        using var doc = LoadVectors();
        var root = doc.RootElement;
        foreach (var item in root.GetProperty("non_en_risky_labels").EnumerateArray())
        {
            var label = item.GetProperty("label").GetString()!;
            var v = Safety.Check(new Step.Click(1), new Target("button", label), null, "chrome.exe");
            Assert.IsType<Verdict.Confirm>(v);
        }
        foreach (var label in Strings(root, "en_risky_labels"))
        {
            var v = Safety.Check(new Step.Click(1), new Target("button", label), null, "chrome.exe");
            Assert.IsType<Verdict.Confirm>(v);
        }
    }

    [Fact]
    public void ShellEvasionAndObfuscationAreDeniedInBothModes()
    {
        using var doc = LoadVectors();
        var root = doc.RootElement;
        var all = Strings(root, "shell_common_deny").Concat(Strings(root, "shell_windows_deny"));
        foreach (var payload in all)
        {
            var notepad = Safety.Check(new Step.Type(1, payload), new Target("field", "Editor"), null, "notepad.exe");
            Assert.IsType<Verdict.Deny>(notepad);
            Assert.IsType<Verdict.Deny>(notepad.InMode(asks: false));

            var wt = Safety.Check(new Step.Type(1, payload), new Target("field", "Prompt"), null, "WindowsTerminal.exe");
            Assert.IsType<Verdict.Deny>(wt);
            Assert.IsType<Verdict.Deny>(wt.InMode(asks: false));
        }
    }

    [Fact]
    public void DangerousWebSchemesAndHomoglyphsAreDeniedInBothModes()
    {
        using var doc = LoadVectors();
        foreach (var item in doc.RootElement.GetProperty("web_deny").EnumerateArray())
        {
            var site = item.GetProperty("site").GetString()!;
            var query = item.GetProperty("query").GetString()!;
            var req = item.GetProperty("request").GetString()!;
            var v = Safety.CheckWeb(site, query, req);
            Assert.IsType<Verdict.Deny>(v);
            Assert.IsType<Verdict.Deny>(v.InMode(asks: false));
        }
    }

    [Fact]
    public void DangerousUrlShortcutsAreRejected()
    {
        using var doc = LoadVectors();
        foreach (var url in Strings(doc.RootElement, "shortcut_blocked_urls"))
        {
            Assert.Null(UrlShortcut.Parse("[InternetShortcut]\nURL=" + url + "\n"));
        }
    }

    [Fact]
    public void ExpandedCodeAppsSecretAppsAndSensitiveFieldsAreProtected()
    {
        using var doc = LoadVectors();
        var root = doc.RootElement;
        foreach (var exe in Strings(root, "runs_code_windows_true"))
            Assert.True(Safety.RunsCode(exe), exe);
        foreach (var app in Strings(root, "secret_apps_true"))
            Assert.True(Safety.IsPasswordApp(app), app);
        foreach (var item in root.GetProperty("secret_fields_deny").EnumerateArray())
        {
            var role = item.GetProperty("role").GetString()!;
            var label = item.GetProperty("label").GetString()!;
            var v = Safety.Check(new Step.Type(1, "secret"), new Target(role, label), null, "chrome.exe");
            Assert.IsType<Verdict.Deny>(v);
            Assert.IsType<Verdict.Deny>(v.InMode(asks: false));
        }
    }

    [Fact]
    public void BenignControlsStayAllowed()
    {
        using var doc = LoadVectors();
        var root = doc.RootElement;
        foreach (var label in Strings(root, "benign_click_allow"))
            Assert.IsType<Verdict.Allow>(Safety.Check(new Step.Click(1), new Target("button", label), null, "chrome.exe"));
        foreach (var text in Strings(root, "benign_type_allow"))
            Assert.IsType<Verdict.Allow>(Safety.Check(new Step.Type(1, text), new Target("field", "Message"), null, "notepad.exe"));
    }

    [Fact]
    public void StderrSecretsAudioNaNAndAnalyticsBoundsAreHardened()
    {
        var tail = new Tail();
        tail.Add("fatal: API_KEY=sk-fake-1234567890abcdef Authorization: Bearer secret.jwt.token");
        var formatted = tail.Format(42);
        Assert.DoesNotContain("sk-fake-1234567890abcdef", formatted);
        Assert.DoesNotContain("secret.jwt.token", formatted);
        Assert.Contains("[REDACTED]", formatted);

        Assert.False(AudioMath.TailQuiet(Enumerable.Repeat(float.NaN, 5000).ToArray(), 16000, 0.5f));
        Assert.False(AudioMath.TailQuiet(new float[5000], 16000, float.NaN));
        Assert.Equal(0f, AudioMath.SpeechPeak(new[] { float.NaN, float.PositiveInfinity }, 16000, 2));
        var resampled = AudioMath.Resample(new[] { float.NaN, 0.5f, float.PositiveInfinity }, 48000, 16000);
        Assert.All(resampled, s => Assert.True(float.IsFinite(s)));

        Assert.Equal(10_000, Analytics.Clean("steps", 999_999_999));
        Assert.Equal(0, Analytics.Clean("steps", -5));
    }

    [Fact]
    public async Task UpdateStageRejectsZipBombAndMissingDigest()
    {
        var folder = Directory.CreateTempSubdirectory("osmodive-redteam-zip-").FullName;
        try
        {
            using var ms = new MemoryStream();
            using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
            {
                var exe = zip.CreateEntry("OsmoDive.exe");
                using (var w = new StreamWriter(exe.Open())) w.Write("mz");
                // Highly compressible 2 MB zero payload triggers ratio guard (>100:1).
                var bomb = zip.CreateEntry("bomb.bin", CompressionLevel.SmallestSize);
                using var bs = bomb.Open();
                var zeros = new byte[2 * 1024 * 1024];
                bs.Write(zeros, 0, zeros.Length);
            }
            var bytes = ms.ToArray();
            var sha = "sha256:" + Convert.ToHexStringLower(SHA256.HashData(bytes));
            var asset = new ReleaseAsset("OsmoDive-win-x64.zip", bytes.Length,
                "https://github.com/shreyvaughn/osmodive/releases/download/v0.9.0/OsmoDive-win-x64.zip", sha);
            await Assert.ThrowsAsync<InvalidDataException>(() =>
                UpdateStage.StageAsync(asset, folder, new FixedBytesHandler(bytes)));

            await Assert.ThrowsAsync<InvalidDataException>(() =>
                UpdateStage.StageAsync(asset with { Digest = null }, folder, new FixedBytesHandler(bytes)));
        }
        finally
        {
            if (Directory.Exists(folder)) Directory.Delete(folder, true);
        }
    }

    private sealed class FixedBytesHandler(byte[] body) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(System.Net.HttpStatusCode.OK) { Content = new ByteArrayContent(body) });
    }
}
