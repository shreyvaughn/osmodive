namespace OsmoDive.Core.Tests;

// Pure rules behind the Windows quality fixes: settling, launch matching, .url links, audio and the speech model store.
public class WindowsQualityTests
{
    private static Target T(string role, string label, double x = 0) => new(role, label, null, new RectD(x, 0, 10, 10));

    [Fact]
    public void SettledIgnoresPositionsWhenBothReadsAreComplete()
    {
        var a = new[] { T("button", "OK", 0), T("field", "Name", 0) };
        var b = new[] { T("button", "OK", 40), T("field", "Name", 90) };
        Assert.True(Settling.Same(true, a, true, b, true));
        Assert.False(Settling.Same(false, a, true, b, true));
        Assert.False(Settling.Same(true, a, true, new[] { T("button", "OK") }, true));
        Assert.False(Settling.Same(true, a, true, new[] { T("button", "OK"), T("field", "Email") }, true));
        Assert.False(Settling.Same(true, Array.Empty<Target>(), true, Array.Empty<Target>(), true));
    }

    [Fact]
    public void SettledComparesTheFirstSixtyWhenAReadIsCut()
    {
        var a = Enumerable.Range(0, 80).Select(i => T("listitem", "row " + i)).ToList();
        var b = Enumerable.Range(0, 70).Select(i => T("listitem", "row " + i)).ToList();
        Assert.True(Settling.Same(true, a, false, b, false));
        b[59] = T("listitem", "changed");
        Assert.False(Settling.Same(true, a, false, b, false));
        // A short read against a long cut one is a different screen.
        Assert.False(Settling.Same(true, a, false, a.Take(10).ToList(), true));
        // Short and both incomplete but equal: fine.
        Assert.True(Settling.Same(true, a.Take(10).ToList(), false, a.Take(10).ToList(), false));
    }

    [Fact]
    public void LaunchMatching()
    {
        var none = Array.Empty<int>();
        Assert.True(Launch.AlreadyFront("lnk", "notepad.exe", "Notepad.exe"));
        Assert.False(Launch.AlreadyFront("folder", null, "explorer.exe"));
        Assert.False(Launch.AlreadyFront("lnk", "explorer.exe", "explorer.exe"));
        Assert.False(Launch.AlreadyFront("lnk", "Update.exe", "Update.exe"));
        Assert.False(Launch.AlreadyFront("store", "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App", "CalculatorApp.exe"));

        // Process tree: the window belongs to a child of the started process.
        Assert.True(Launch.Arrived("lnk", "launcher.exe", 100, "game.exe", new[] { 300, 200, 100 }));
        Assert.False(Launch.Arrived("lnk", "launcher.exe", 100, "game.exe", new[] { 300, 200 }));
        // Squirrel and installed web apps: any new front window.
        Assert.True(Launch.Arrived("lnk", "Update.exe", null, "Discord.exe", none));
        Assert.True(Launch.Arrived("lnk", "chrome_proxy.exe", 55, "chrome.exe", new[] { 9 }));
        Assert.True(Launch.Arrived("lnk", "notepad.exe", null, "notepad.exe", none));
        Assert.False(Launch.Arrived("lnk", "notepad.exe", null, "chrome.exe", none));
        Assert.True(Launch.Arrived("apps", "Chrome._crx_abc", null, "chrome.exe", none));
        Assert.True(Launch.Arrived("url", null, null, "steam.exe", none));
        Assert.True(Launch.Arrived("folder", null, null, "explorer.exe", none));
        Assert.False(Launch.Arrived("folder", null, null, "notepad.exe", none));
        Assert.True(Launch.Arrived("apps", @"C:\Tools\tool.exe", null, "tool.exe", none));
    }

    [Fact]
    public void NotificationsKeyByBuild()
    {
        Assert.Equal(new[] { "win", "n" }, Launch.NotificationKeys(22631));
        Assert.Equal(new[] { "win", "n" }, Launch.NotificationKeys(22000));
        Assert.Equal(new[] { "win", "a" }, Launch.NotificationKeys(19045));
    }

    [Fact]
    public void UrlShortcuts()
    {
        var steam = "[{000214A0-0000-0000-C000-000000000046}]\r\nProp3=19,0\r\n[InternetShortcut]\r\nIDList=\r\nIconIndex=0\r\nURL=steam://rungameid/570\r\nIconFile=C:\\Steam\\dota.ico\r\n";
        Assert.Equal("steam://rungameid/570", UrlShortcut.Parse(steam)?.OriginalString);
        Assert.Null(UrlShortcut.Program(UrlShortcut.Parse(steam)!));
        Assert.Equal("https://example.com/", UrlShortcut.Parse("[InternetShortcut]\nurl = https://example.com/\n")?.AbsoluteUri);
        Assert.Null(UrlShortcut.Parse("[Other]\nURL=https://example.com/\n"));
        Assert.Null(UrlShortcut.Parse("[InternetShortcut]\nURL=not a url\n"));
        var file = UrlShortcut.Parse("[InternetShortcut]\nURL=file:///C:/scripts/run.bat\n")!;
        Assert.Equal("run.bat", UrlShortcut.Program(file));
    }

    [Fact]
    public void AudioDecodeAndDownmix()
    {
        var into = new List<float>();
        // Two stereo float frames: (1, -1) and (0.5, 0.5).
        var bytes = new[] { 1f, -1f, 0.5f, 0.5f }.SelectMany(BitConverter.GetBytes).ToArray();
        var loud = AudioMath.AppendMono(bytes, SampleKind.Float32, 2, into);
        Assert.Equal(new[] { 0f, 0.5f }, into);
        Assert.Equal(0.5f, loud);

        into.Clear();
        AudioMath.AppendMono(BitConverter.GetBytes((short)-16384), SampleKind.Int16, 1, into);
        Assert.Equal(-0.5f, into[0], 4);

        into.Clear();
        // 24-bit little endian: 0x400000 is +0.5, 0xC00000 is -0.5.
        AudioMath.AppendMono(new byte[] { 0, 0, 0x40, 0, 0, 0xC0 }, SampleKind.Int24, 1, into);
        Assert.Equal(0.5f, into[0], 4);
        Assert.Equal(-0.5f, into[1], 4);

        into.Clear();
        AudioMath.AppendMono(new byte[] { 1, 2, 3 }, SampleKind.Int16, 2, into);   // partial frame
        Assert.Empty(into);
    }

    private static float[] Sine(double hz, int rate, double seconds) =>
        Enumerable.Range(0, (int)(rate * seconds)).Select(i => (float)Math.Sin(2 * Math.PI * hz * i / rate)).ToArray();

    private static double Rms(float[] x, int skip) => Math.Sqrt(x.Skip(skip).Take(x.Length - 2 * skip).Average(v => (double)v * v));

    [Theory]
    [InlineData(48000)]
    [InlineData(44100)]
    [InlineData(16000)]
    [InlineData(8000)]
    public void ResampleKeepsSpeechAndLength(int rate)
    {
        var output = AudioMath.Resample(Sine(1000, rate, 0.5), rate);
        Assert.Equal(8000, output.Length);
        // A 1 kHz tone keeps its level (RMS of a unit sine is 0.707).
        Assert.InRange(Rms(output, 200), 0.68, 0.73);
        // And its pitch: about 2 zero crossings per period, 1000 periods a second, half a second.
        var crossings = 0;
        for (int i = 201; i < output.Length - 200; i++) if (Math.Sign(output[i]) != Math.Sign(output[i - 1])) crossings++;
        Assert.InRange(crossings, (int)(0.95 * 2 * 1000 * (output.Length - 400) / 16000.0), (int)(1.05 * 2 * 1000 * (output.Length - 400) / 16000.0));
    }

    [Fact]
    public void ResampleRemovesSoundAboveTheNewNyquist()
    {
        // 11 kHz would fold back to 5 kHz at 16 kHz without the filter.
        var output = AudioMath.Resample(Sine(11000, 48000, 0.5), 48000);
        Assert.True(Rms(output, 200) < 0.02, $"rms {Rms(output, 200)}");
        Assert.Empty(AudioMath.Resample(Array.Empty<float>(), 48000));
    }

    [Fact]
    public void SpeechThreads()
    {
        Assert.Equal(2, AudioMath.Threads(1));
        Assert.Equal(2, AudioMath.Threads(2));
        Assert.Equal(7, AudioMath.Threads(8));
        Assert.Equal(8, AudioMath.Threads(32));
    }

    [Fact]
    public void ParakeetIsPinned()
    {
        var m = SpeechModels.Parakeet;
        Assert.StartsWith("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/", m.Url);
        Assert.Equal(482_423_982, m.Size);
        Assert.Equal(64, m.Sha256.Length);
        Assert.True(m.Archive);
        Assert.Same(SpeechModels.Parakeet, SpeechModels.For(SpeechEngine.Parakeet, "small.en"));
        Assert.Same(SpeechModels.WhisperSmall, SpeechModels.For(SpeechEngine.Whisper, "small.en"));
        Assert.Same(SpeechModels.WhisperBase, SpeechModels.For(SpeechEngine.Whisper, "anything"));
    }

    [Fact]
    public void InstalledNeedsEveryFileAndTheMarker()
    {
        var m = SpeechModels.Parakeet;
        var files = m.Files.ToDictionary(f => Path.Combine(m.Id, f), _ => (long?)1000);
        string? marker = m.Sha256;
        bool Check() => SpeechModels.Installed(m, p => files.TryGetValue(p, out var s) ? s : null, p => p == Path.Combine(m.Id, SpeechModels.Marker) ? marker : null);
        Assert.True(Check());
        marker = null;
        Assert.False(Check());
        marker = m.Sha256;
        files.Remove(Path.Combine(m.Id, "joiner.int8.onnx"));
        Assert.False(Check());

        // An install from the earlier archive has no weights file and keeps its old mark. A new one must have the file.
        files[Path.Combine(m.Id, "joiner.int8.onnx")] = 1000;
        files.Remove(Path.Combine(m.Id, "encoder.int8.weights"));
        Assert.False(Check());
        marker = m.Earlier!.Value.Sha256;
        Assert.True(Check());

        var w = SpeechModels.WhisperBase;
        Assert.True(SpeechModels.Installed(w, p => p == "ggml-base.en.bin" ? w.Size : null, _ => null));
        Assert.False(SpeechModels.Installed(w, p => p == "ggml-base.en.bin" ? w.Size - 1 : null, _ => null));
    }

    [Fact]
    public void ResumeRules()
    {
        Assert.Equal(0, SpeechModels.ResumeFrom(0, 100));
        Assert.Equal(40, SpeechModels.ResumeFrom(40, 100));
        Assert.Equal(100, SpeechModels.ResumeFrom(100, 100));
        Assert.Equal(0, SpeechModels.ResumeFrom(140, 100));

        Assert.Equal(SpeechModels.Next.Append, SpeechModels.AfterRange(206, 40, 40, 40, 100));
        Assert.Equal(SpeechModels.Next.Restart, SpeechModels.AfterRange(206, 40, 0, 40, 100));
        Assert.Equal(SpeechModels.Next.Restart, SpeechModels.AfterRange(200, 40, null, 40, 100));
        Assert.Equal(SpeechModels.Next.Complete, SpeechModels.AfterRange(416, 100, null, 100, 100));
        Assert.Equal(SpeechModels.Next.Restart, SpeechModels.AfterRange(416, 60, null, 60, 100));
        Assert.Equal(SpeechModels.Next.Fail, SpeechModels.AfterRange(404, 40, null, 40, 100));
    }

    [Fact]
    public void ChecksumAndArchiveEntries()
    {
        var m = SpeechModels.Parakeet;
        Assert.Null(SpeechModels.Check(m, m.Size, m.Sha256.ToUpperInvariant()));
        Assert.NotNull(SpeechModels.Check(m, m.Size - 1, m.Sha256));
        Assert.NotNull(SpeechModels.Check(m, m.Size, new string('0', 64)));

        Assert.Equal("encoder.int8.onnx", SpeechModels.Entry(m, m.Folder + "/encoder.int8.onnx"));
        Assert.Equal("tokens.txt", SpeechModels.Entry(m, "./" + m.Folder + "/tokens.txt"));
        Assert.Null(SpeechModels.Entry(m, m.Folder + "/test_wavs/0.wav"));
        Assert.Null(SpeechModels.Entry(m, "../" + m.Folder + "/tokens.txt"));
        Assert.Null(SpeechModels.Entry(m, m.Folder + "/../tokens.txt"));
        Assert.Null(SpeechModels.Entry(m, "/etc/tokens.txt"));
        Assert.Null(SpeechModels.Entry(m, "other/tokens.txt"));
        Assert.True(SpeechModels.SpaceNeeded(m) > m.Size * 2);
    }

    [Fact]
    public void WhisperPromptIsShortAndUnique()
    {
        var p = SpeechModels.Prompt(new[] { "Notepad", "notepad", " ", "Google Chrome", "Visual Studio Code" });
        Assert.Equal("Notepad, Google Chrome, Visual Studio Code", p);
        Assert.True(SpeechModels.Prompt(Enumerable.Range(0, 500).Select(i => "App number " + i)).Length <= 600);
    }
}
