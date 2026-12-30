namespace OsmoDive.Core;

/// <summary>The speech engines on Windows. Parakeet is the default; Whisper is the fallback.</summary>
public enum SpeechEngine { Parakeet, Whisper }

/// <summary>
/// One downloadable speech model. <see cref="Size"/> and <see cref="Sha256"/> describe the download itself (the archive
/// for Parakeet), as published by its source. <see cref="Files"/> are what must exist after install.
/// </summary>
public sealed record SpeechModel(string Id, SpeechEngine Engine, string Url, long Size, string Sha256, bool Archive, string Folder, IReadOnlyList<string> Files)
{
    /// <summary>An older archive that is still good once unpacked: its SHA-256 and the one file it did not have.</summary>
    public (string Sha256, string Without)? Earlier { get; init; }

    public string SizeText => $"{Size / 1_000_000} MB";
}

/// <summary>The pinned models and the rules for installing them. No file or network calls, so they are tested anywhere.</summary>
public static class SpeechModels
{
    /// <summary>
    /// NVIDIA Parakeet TDT 0.6B v2 (English), the official sherpa-onnx int8 export. Release "asr-models" of k2-fsa/sherpa-onnx.
    /// Size and SHA-256 are the asset's own, from the GitHub release API (asset digest), read on 2026-12-30.
    /// The asset was replaced upstream on 2026-12-25; a stale pin makes every new install fail.
    /// </summary>
    public static readonly SpeechModel Parakeet = new(
        "parakeet-tdt-0.6b-v2-int8", SpeechEngine.Parakeet,
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
        482_423_982, "32138e576b4f074155bb3c51f3a7c242c741948b5fce2c6e670cfbf43ccd4775", true,
        "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8",
        new[] { "encoder.int8.onnx", "encoder.int8.weights", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt" })
    {
        // The archive published before 2026-12-25 kept the weights inside encoder.int8.onnx. Those installs still work.
        Earlier = ("6fc4426b54aa549a0019b8a75b8dea59164e71790a37ac56a045ad57f915f714", "encoder.int8.weights"),
    };

    // From https://huggingface.co/api/models/ggerganov/whisper.cpp/tree/main (lfs.oid is the file's SHA-256).
    public static readonly SpeechModel WhisperBase = new(
        "base.en", SpeechEngine.Whisper, "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin",
        147_964_211, "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002", false, "", new[] { "ggml-base.en.bin" });

    public static readonly SpeechModel WhisperSmall = new(
        "small.en", SpeechEngine.Whisper, "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin",
        487_614_201, "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d", false, "", new[] { "ggml-small.en.bin" });

    /// <summary>The model for an engine. Whisper takes "base.en" or "small.en"; anything else is base.en.</summary>
    public static SpeechModel For(SpeechEngine engine, string? whisper = null) =>
        engine == SpeechEngine.Parakeet ? Parakeet : whisper == "small.en" ? WhisperSmall : WhisperBase;

    /// <summary>The written mark that an archive model was unpacked in full. It holds the archive's SHA-256.</summary>
    public const string Marker = "installed.txt";

    /// <summary>The folder (relative to the models folder) that holds an installed model's files.</summary>
    public static string Home(SpeechModel m) => m.Archive ? m.Id : "";

    /// <summary>
    /// Installed: every file is there and not empty; a single-file model has exactly its published size; an archive model
    /// also has its marker with the right hash, so a half-unpacked folder never counts.
    /// </summary>
    /// <param name="sizeOf">File size by path relative to the models folder, or null when missing.</param>
    /// <param name="read">Text of a small file by relative path, or null.</param>
    public static bool Installed(SpeechModel m, Func<string, long?> sizeOf, Func<string, string?> read)
    {
        var mark = m.Archive ? read(Path.Combine(Home(m), Marker))?.Trim() : null;
        var earlier = m.Earlier is { } e && mark == e.Sha256 ? e.Without : null;
        foreach (var f in m.Files)
        {
            if (f == earlier) continue;
            var size = sizeOf(Path.Combine(Home(m), f));
            if (size is not > 0) return false;
            if (!m.Archive && size != m.Size) return false;
        }
        return !m.Archive || mark == m.Sha256 || earlier is not null;
    }

    /// <summary>Where a download goes on: the bytes already in the .part file, or 0 to start over.</summary>
    public static long ResumeFrom(long partLength, long expected) => partLength > 0 && partLength <= expected ? partLength : 0;

    public enum Next { Append, Restart, Complete, Fail }

    /// <summary>
    /// What to do with the answer to a ranged request. 206 from the asked byte: append. 200: the server sent the whole
    /// file, so start over. 416 with a full .part: it is all there. Anything else fails.
    /// </summary>
    public static Next AfterRange(int status, long askedFrom, long? rangeStart, long partLength, long expected) => status switch
    {
        206 when rangeStart == askedFrom => Next.Append,
        206 => Next.Restart,
        200 => Next.Restart,
        416 when partLength == expected => Next.Complete,
        416 => Next.Restart,
        _ => Next.Fail,
    };

    /// <summary>Null when the download is whole and right, else the reason for the owner.</summary>
    public static string? Check(SpeechModel m, long size, string sha256Hex) =>
        size != m.Size ? $"The speech model download has the wrong size ({size} of {m.Size} bytes). Try again."
        : !string.Equals(sha256Hex, m.Sha256, StringComparison.OrdinalIgnoreCase) ? "The speech model download was damaged. Try again."
        : null;

    /// <summary>
    /// The file name to unpack an archive entry to, or null to skip it. Only the expected files inside the expected top
    /// folder count, so an entry can never write outside the model folder ("../", absolute paths, extra files).
    /// </summary>
    public static string? Entry(SpeechModel m, string name)
    {
        var n = name.Replace('\\', '/');
        if (n.StartsWith("./", StringComparison.Ordinal)) n = n[2..];
        var parts = n.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length != 2 || parts[0] != m.Folder) return null;
        return m.Files.Contains(parts[1]) ? parts[1] : null;
    }

    /// <summary>Free space needed: the download, plus the unpacked files for an archive (about 1.37 times the archive here).</summary>
    public static long SpaceNeeded(SpeechModel m) => m.Archive ? m.Size + m.Size * 140 / 100 : m.Size;

    /// <summary>Whisper's initial prompt: the app names, so it spells them right. Kept short, since Whisper reads only the last 224 tokens.</summary>
    public static string Prompt(IEnumerable<string> names, int most = 600)
    {
        var picked = new List<string>();
        var length = 0;
        foreach (var raw in names)
        {
            var n = raw.Trim();
            if (n.Length == 0 || picked.Contains(n, StringComparer.OrdinalIgnoreCase)) continue;
            if (length + n.Length + 2 > most) break;
            picked.Add(n);
            length += n.Length + 2;
        }
        return string.Join(", ", picked);
    }

    /// <summary>
    /// A short, fixed name for a speech setup failure that carries only a message (the app's DiveError), for the setup step.
    /// The exception type alone said nothing: every one of these was "DiveError".
    /// </summary>
    public static string FailureKind(string message)
    {
        bool Has(string s) => message.Contains(s, StringComparison.OrdinalIgnoreCase);
        if (Has("free disk space")) return "disk_space";
        if (Has("library is missing") || Has("Visual C++")) return "runtime_missing";
        if (Has("wrong size") || Has("damaged") || Has("larger than expected")) return "bad_download";
        if (Has("missing files")) return "bad_archive";
        if (Has("Another speech download")) return "busy";
        if (Has("not set up yet")) return "not_installed";
        return "other";
    }
}
