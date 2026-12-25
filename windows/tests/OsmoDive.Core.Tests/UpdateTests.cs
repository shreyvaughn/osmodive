using System.IO.Compression;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace OsmoDive.Core.Tests;

public class UpdateTests
{
    private static SemVer V(string s) => SemVer.Parse(s)!;

    [Fact]
    public void ComparesVersions()
    {
        Assert.True(V("0.6.0") < V("0.6.1"));
        Assert.True(V("0.6.9") < V("0.10.0"));
        Assert.Equal(V("v1.2.3"), V("1.2.3"));
        Assert.Equal(V("1.2"), V("1.2.0"));
        Assert.Equal(V("1.2.3+abc123"), V("1.2.3"));
        Assert.True(V("1.0.0-beta.2") < V("1.0.0-beta.10"));
        Assert.True(V("1.0.0-beta") < V("1.0.0"));
        Assert.True(V("1.0.0-alpha") < V("1.0.0-alpha.1"));
        Assert.True(V("1.0.0-1") < V("1.0.0-alpha"));
        Assert.False(V("2.0.0") < V("1.9.9"));
        foreach (var bad in new[] { "", "v", "1.2.3.4", "1..2", "a.b.c", "1.2.x", "1.2.3-", "-1.2.3", "1.2.3-a..b", null })
            Assert.Null(SemVer.Parse(bad));
    }

    private const string Sample = """
        {"tag_name": "v0.7.0", "html_url": "https://github.com/shreyvaughn/osmodive/releases/tag/v0.7.0", "assets": [
         {"name": "OsmoDive-win-x64.zip", "size": 1000, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-win-x64.zip", "digest": "sha256:ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789"},
         {"name": "OsmoDive-win-arm64.zip", "size": 0, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-win-arm64.zip"},
         {"name": "OsmoDive-win-arm64.zip.bak", "size": 5, "browser_download_url": "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-win-arm64.zip.bak"},
         {"name": "OsmoDive-win-x86.zip", "size": 5, "browser_download_url": "https://evil.example/OsmoDive-win-x86.zip"}
        ]}
        """;

    [Fact]
    public void ReadsTheLatestRelease()
    {
        var r = Updates.ParseRelease(Sample)!;
        Assert.Equal(V("0.7.0"), r.Version);
        Assert.NotNull(Updates.Newer(r, "0.6.0"));
        Assert.NotNull(Updates.Newer(r, "0.6.0+3f2a1b"));
        Assert.Null(Updates.Newer(r, "0.7.0"));
        Assert.Null(Updates.Newer(r, "0.8.0"));
        Assert.Null(Updates.Newer(r, "not a version"));
        Assert.Null(Updates.ParseRelease("{\"message\": \"Not Found\"}"));
        Assert.Null(Updates.ParseRelease("not json"));
    }

    [Fact]
    public void PicksOnlyTheExpectedAsset()
    {
        var r = Updates.ParseRelease(Sample)!;
        var x64 = Updates.AssetFor(r, Architecture.X64)!;
        Assert.Equal("OsmoDive-win-x64.zip", x64.Name);
        Assert.Equal(1000, x64.Size);
        Assert.Equal("abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789", Release.Sha256(x64));
        // A zero size, a near-miss name, another host or another processor are refused.
        Assert.Null(Updates.AssetFor(r, Architecture.Arm64));
        Assert.Null(r.Asset("OsmoDive-win-x86.zip"));
        Assert.Null(Updates.AssetFor(r, Architecture.X86));
        Assert.Equal("OsmoDive-win-arm64.zip", Updates.AssetName(Architecture.Arm64));
    }

    [Fact]
    public void BuildsTheHelperCommandLine()
    {
        var args = UpdateStage.HelperArguments(@"C:\Users\A B\AppData\Local\OsmoDive\update\Update.cmd", 42, @"C:\Users\A B\AppData\Local\OsmoDive\update\staging", @"C:\Tools\OsmoDive & Co\");
        Assert.Equal("/d /s /c \"\"C:\\Users\\A B\\AppData\\Local\\OsmoDive\\update\\Update.cmd\" 42 \"C:\\Users\\A B\\AppData\\Local\\OsmoDive\\update\\staging\" \"C:\\Tools\\OsmoDive & Co\"\"", args);
        Assert.Throws<ArgumentException>(() => UpdateStage.HelperArguments("h", 1, "s", @"C:\100%done"));
        Assert.Throws<ArgumentException>(() => UpdateStage.HelperArguments("h", 1, "s", "C:\\a\"b"));
    }

    private sealed class Serve(byte[] body, long? length = null) : HttpMessageHandler
    {
        public Uri? Asked;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Asked = request.RequestUri;
            var content = new ByteArrayContent(body);
            if (length is { } l) content.Headers.ContentLength = l;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = content });
        }
    }

    private static byte[] Zip(params string[] names)
    {
        using var ms = new MemoryStream();
        using (var z = new ZipArchive(ms, ZipArchiveMode.Create, true))
            foreach (var n in names) { using var w = new StreamWriter(z.CreateEntry(n).Open()); w.Write("x"); }
        return ms.ToArray();
    }

    private static ReleaseAsset Asset(byte[] body, string? digest = null) =>
        new("OsmoDive-win-x64.zip", body.Length, "https://github.com/shreyvaughn/osmodive/releases/download/v0.7.0/OsmoDive-win-x64.zip", digest);

    private static string Temp() => Directory.CreateTempSubdirectory("osmodive-update-test-").FullName;

    [Fact]
    public async Task StagesAGoodZip()
    {
        var body = Zip("OsmoDive.exe", "OsmoDive.dll", "runtimes/win-x64/native/a.dll");
        var folder = Temp();
        var serve = new Serve(body);
        var staging = await UpdateStage.StageAsync(Asset(body, "sha256:" + Convert.ToHexStringLower(SHA256.HashData(body))), folder, serve);
        Assert.Equal(Path.Combine(folder, "staging"), staging);
        Assert.True(File.Exists(Path.Combine(staging, "OsmoDive.exe")));
        Assert.True(File.Exists(Path.Combine(staging, "runtimes", "win-x64", "native", "a.dll")));
        Assert.False(File.Exists(Path.Combine(folder, "OsmoDive-win-x64.zip")));
        Assert.Equal("github.com", serve.Asked?.Host);
        Directory.Delete(folder, true);
    }

    [Fact]
    public async Task RefusesABadDownload()
    {
        var good = Zip("OsmoDive.exe");
        var goodSha = "sha256:" + Convert.ToHexStringLower(SHA256.HashData(good));
        var folder = Temp();
        // Wrong size, missing checksum, malformed checksum, wrong checksum, no OsmoDive.exe at the top, and a download from elsewhere.
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(good, goodSha) with { Size = good.Length + 1 }, folder, new Serve(good)));
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(good, goodSha) with { Size = good.Length - 1 }, folder, new Serve(good, good.Length - 1)));
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(good, null), folder, new Serve(good)));
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(good, "md5:d41d8cd98f00b204e9800998ecf8427e"), folder, new Serve(good)));
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(good, "sha256:" + new string('0', 64)), folder, new Serve(good)));
        var nested = Zip("OsmoDive/OsmoDive.exe");
        var nestedSha = "sha256:" + Convert.ToHexStringLower(SHA256.HashData(nested));
        await Assert.ThrowsAsync<InvalidDataException>(() => UpdateStage.StageAsync(Asset(nested, nestedSha), folder, new Serve(nested)));
        await Assert.ThrowsAsync<InvalidOperationException>(() => UpdateStage.StageAsync(Asset(good, goodSha) with { Url = "https://evil.example/OsmoDive-win-x64.zip" }, folder, new Serve(good)));
        Assert.False(Directory.Exists(Path.Combine(folder, "staging")));
        Assert.False(File.Exists(Path.Combine(folder, "OsmoDive-win-x64.zip")));
        Directory.Delete(folder, true);
    }
}
