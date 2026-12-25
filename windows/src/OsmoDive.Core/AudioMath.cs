namespace OsmoDive.Core;

/// <summary>Sample layouts a Windows capture device can hand over.</summary>
public enum SampleKind { Float32, Int16, Int24, Int32 }

/// <summary>Turns capture buffers into 16 kHz mono float audio for the speech models. No Windows calls, so it is tested anywhere.</summary>
public static class AudioMath
{
    public const int SpeechRate = 16000;

    public static int BytesPerSample(SampleKind k) => k switch { SampleKind.Int16 => 2, SampleKind.Int24 => 3, _ => 4 };

    /// <summary>Averages the channels of each frame into one sample in -1..1 and appends it. A partial frame at the end is dropped.</summary>
    /// <returns>The loudest absolute sample appended.</returns>
    public static float AppendMono(ReadOnlySpan<byte> data, SampleKind kind, int channels, List<float> into)
    {
        channels = Math.Max(1, channels);
        var size = BytesPerSample(kind);
        var frame = size * channels;
        float loudest = 0;
        for (int at = 0; at + frame <= data.Length; at += frame)
        {
            float sum = 0;
            for (int c = 0; c < channels; c++) sum += Sample(data.Slice(at + c * size, size), kind);
            var v = Math.Clamp(sum / channels, -1f, 1f);
            if (float.IsNaN(v)) v = 0;
            into.Add(v);
            var abs = Math.Abs(v);
            if (abs > loudest) loudest = abs;
        }
        return loudest;
    }

    private static float Sample(ReadOnlySpan<byte> b, SampleKind kind) => kind switch
    {
        SampleKind.Float32 => BitConverter.ToSingle(b),
        SampleKind.Int16 => BitConverter.ToInt16(b) / 32768f,
        SampleKind.Int24 => ((b[0] | (b[1] << 8) | (b[2] << 16)) << 8 >> 8) / 8388608f,
        _ => BitConverter.ToInt32(b) / 2147483648f,
    };

    /// <summary>
    /// Band-limited resampling with a Blackman-windowed sinc. When going down in rate the filter cuts at 0.95 of the new
    /// Nyquist frequency, so sound above 8 kHz in a 48 kHz recording does not fold back into the speech band.
    /// </summary>
    public static float[] Resample(IReadOnlyList<float> input, int fromRate, int toRate = SpeechRate, int zeroCrossings = 16)
    {
        if (fromRate <= 0 || toRate <= 0) throw new ArgumentOutOfRangeException(nameof(fromRate));
        if (input.Count == 0) return Array.Empty<float>();
        if (fromRate == toRate) return input.ToArray();
        var g = Gcd(fromRate, toRate);
        long up = toRate / g, down = fromRate / g;          // output i sits at input position i * down / up
        var cutoff = Math.Min(1.0, (double)toRate / fromRate) * 0.95;   // as a share of the input Nyquist frequency
        var half = zeroCrossings / cutoff;                  // filter half width in input samples
        var reach = (int)Math.Ceiling(half);
        var taps = 2 * reach + 1;
        var outCount = (int)Math.Round(input.Count * (double)toRate / fromRate);
        var output = new float[outCount];
        // The fractional position repeats every "up" outputs (once for 48 to 16 kHz, 160 times for 44.1 kHz), so the
        // weights are worked out once per phase instead of once per sample.
        var phases = up <= 4096 ? new double[up][] : null;
        for (int i = 0; i < outCount; i++)
        {
            var whole = i * down / up;
            var phase = i * down % up;
            var frac = (double)phase / up;
            double[]? w = phases?[phase];
            if (w is null)
            {
                w = new double[taps];
                for (int t = 0; t < taps; t++)
                {
                    var x = t - reach - frac;
                    w[t] = cutoff * Sinc(cutoff * x) * Blackman(x / half);
                }
                if (phases is not null) phases[phase] = w;
            }
            double sum = 0, weight = 0;
            for (int t = 0; t < taps; t++)
            {
                var k = whole - reach + t;
                if (k < 0 || k >= input.Count) continue;
                var sample = input[(int)k];
                if (!float.IsFinite(sample)) sample = 0f;
                sum += sample * w[t];
                weight += w[t];
            }
            // Normalising by the taps used keeps the level right at the start and end, where the filter is cut short.
            var value = weight > 1e-9 ? (float)(sum / weight) : 0f;
            output[i] = float.IsFinite(value) ? value : 0f;
        }
        return output;
    }

    private static int Gcd(int a, int b) { while (b != 0) (a, b) = (b, a % b); return a; }

    private static double Sinc(double x) => Math.Abs(x) < 1e-12 ? 1 : Math.Sin(Math.PI * x) / (Math.PI * x);

    /// <summary>t runs from -1 to 1 across the window.</summary>
    private static double Blackman(double t) => Math.Abs(t) >= 1 ? 0 : 0.42 + 0.5 * Math.Cos(Math.PI * t) + 0.08 * Math.Cos(2 * Math.PI * t);

    /// <summary>Speech thread count: all cores but one, at least 2 and at most 8.</summary>
    public static int Threads(int processors) => Math.Clamp(processors - 1, 2, 8);

    /// <summary>The newest audio that <see cref="TailQuiet"/> looks at.</summary>
    public const int QuietWindowMs = 150;
    /// <summary>Share of the spoken peak below which the end counts as quiet.</summary>
    public const float QuietShare = 0.03f;
    /// <summary>Left out of the spoken peak at the start and just before key up: the key's own click lands there.</summary>
    public const int ClickMs = 100, ReleaseClickMs = 50;

    /// <summary>
    /// The loudest sample of the speech in a take, without the first 100 ms (the key press click) and the last 50 ms
    /// before key up (the release click). Falls back to the whole take when it is too short to cut.
    /// </summary>
    public static float SpeechPeak(IReadOnlyList<float> mono, int rate, int keyUp)
    {
        keyUp = Math.Clamp(keyUp, 0, mono.Count);
        int from = rate * ClickMs / 1000, to = keyUp - rate * ReleaseClickMs / 1000;
        if (rate <= 0 || to <= from) { from = 0; to = keyUp; }
        float peak = 0;
        for (int i = from; i < to; i++)
        {
            var s = mono[i];
            if (float.IsFinite(s)) peak = Math.Max(peak, Math.Abs(s));
        }
        return peak;
    }

    /// <summary>
    /// After the talk key comes up: the last 150 ms are quiet next to the spoken peak (<see cref="SpeechPeak"/>), so the
    /// last word is over and the tail may end early. Soft endings such as "s" or "f" stay above 3 % of a spoken peak, so
    /// they keep the tail going. A take that was never loud counts as quiet: it is dropped as silence anyway.
    /// </summary>
    public static bool TailQuiet(IReadOnlyList<float> mono, int rate, float peak)
    {
        if (!float.IsFinite(peak)) return false;
        if (peak < 0.01f) return true;
        var window = rate * QuietWindowMs / 1000;
        if (rate <= 0 || mono.Count < window) return false;
        var limit = Math.Max(0.003f, peak * QuietShare);
        for (int i = mono.Count - window; i < mono.Count; i++)
            if (!float.IsFinite(mono[i]) || Math.Abs(mono[i]) > limit) return false;
        return true;
    }
}
