using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
namespace Kestrel;

/// <summary>Files that are fetched once and then work on this PC alone. Each has to be exactly the one
/// Kestrel was made with.</summary>
sealed class Pack(string folder, IReadOnlyList<Pack.Part> parts)
{
    public sealed record Part(string Name, string Url, string Sha256, long Size);
    public enum State { None, Loading, Ready, Failed }
    static readonly HttpClient web = new(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5), ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = Timeout.InfiniteTimeSpan };
    readonly SynchronizationContext? home = SynchronizationContext.Current;
    public string Folder => folder;
    public long Bytes => parts.Sum(p => p.Size);
    public State Now { get; private set; } = parts.All(p => new FileInfo(Path.Combine(folder, p.Name)) is { Exists: true } f && f.Length == p.Size) ? State.Ready : State.None;
    public double Share { get; private set; }
    public bool Ready => Now == State.Ready;
    public event Action? Changed;
    void Tell(State now, double share) { void set() { Now = now; Share = share; Changed?.Invoke(); } if (home is null || SynchronizationContext.Current == home) set(); else home.Post(_ => set(), null); }

    /// <summary>Safe to call any time. Files that are already here stay.</summary>
    public async void Get()
    {
        if (Now is State.Ready or State.Loading) return;
        Tell(State.Loading, 0);
        try { await Task.Run(Fetch); Tell(State.Ready, 1); }
        catch (Exception e) when (e is HttpRequestException or IOException or UnauthorizedAccessException or OperationCanceledException or InvalidDataException) { Tell(State.Failed, 0); }
    }
    async Task Fetch()
    {
        long done = 0; double told = 0;
        foreach (var part in parts)
        {
            var file = Path.Combine(folder, part.Name); Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            if (new FileInfo(file) is { Exists: true } old && old.Length == part.Size) { done += part.Size; continue; }
            var fresh = file + ".part"; using var sum = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            using (var answer = await web.GetAsync(part.Url, HttpCompletionOption.ResponseHeadersRead))
            {
                answer.EnsureSuccessStatusCode();
                await using var from = await answer.Content.ReadAsStreamAsync(); await using var to = File.Create(fresh); var buffer = new byte[1 << 17];
                while (true)
                {
                    using var late = new CancellationTokenSource(TimeSpan.FromSeconds(60));
                    int n = await from.ReadAsync(buffer, late.Token); if (n == 0) break;
                    await to.WriteAsync(buffer.AsMemory(0, n)); sum.AppendData(buffer, 0, n); done += n;
                    if ((double)done / Bytes - told >= 0.01) { told = (double)done / Bytes; Tell(State.Loading, told); }
                }
            }
            if (!Convert.ToHexStringLower(sum.GetHashAndReset()).Equals(part.Sha256)) { File.Delete(fresh); throw new InvalidDataException(); }
            File.Move(fresh, file, true);
        }
    }
}

sealed class ModelStore(string root)
{
    /// <summary>It is a big download and needs memory while it works, so it isn't fetched over a connection that costs money or for a small PC.</summary>
    public static bool Roomy
    {
        get
        {
            if (GC.GetGCMemoryInfo().TotalAvailableMemoryBytes < 7L << 30) return false;
            try { return Windows.Networking.Connectivity.NetworkInformation.GetInternetConnectionProfile()?.GetConnectionCost().NetworkCostType == Windows.Networking.Connectivity.NetworkCostType.Unrestricted; } catch (System.Runtime.InteropServices.COMException) { return false; }
        }
    }
    /// <summary>Kroko's community model for English, CC BY-SA.</summary>
    public Pack Hearing { get; } = new(Path.Combine(root, "Hearing"),
    [
        new("encoder.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/resolve/572aaf4e2e0c603c3fc2a574d096e755a178faa1/encoder.onnx", "d4881c57449d581e0770fd53fa66c2fdc6cd167d92ece7c715e603defc96d9d4", 70092599),
        new("decoder.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/resolve/572aaf4e2e0c603c3fc2a574d096e755a178faa1/decoder.onnx", "455ba38466fce8d5a57e7db68a323b684079ca4d9e1dd93a740d9b2429aae3b1", 617488),
        new("joiner.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/resolve/572aaf4e2e0c603c3fc2a574d096e755a178faa1/joiner.onnx", "d406f616736350e2a7df3e39398b78eb2fc1a2ca6973a19d3853fa3227e25b52", 336817),
        new("tokens.txt", "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/resolve/572aaf4e2e0c603c3fc2a574d096e755a178faa1/tokens.txt", "396dbeb5f4858875690716084f54e90d339679d0ba3e6b5b584f3d7589254d2d", 6310),
    ]);
    /// <summary>NVIDIA's Parakeet, CC BY 4.0. It hears each sentence a second time and gets more words right.</summary>
    public Pack Careful { get; } = new(Path.Combine(root, "Careful"),
    [
        new("encoder.int8.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/1b9656b62082e659d631466eedad15e7fa75b2e0/encoder.int8.onnx", "75746d7d8c3c386eb12e4a853f97bc821c577f2635aba078777ed3466c5dfd2f", 653312901),
        new("decoder.int8.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/1b9656b62082e659d631466eedad15e7fa75b2e0/decoder.int8.onnx", "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5", 11845274),
        new("joiner.int8.onnx", "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/1b9656b62082e659d631466eedad15e7fa75b2e0/joiner.int8.onnx", "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98", 6355277),
        new("tokens.txt", "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/1b9656b62082e659d631466eedad15e7fa75b2e0/tokens.txt", "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d", 93939),
    ]);
    /// <summary>Gradium's Phonon and eight of its voices, Apache 2.0.</summary>
    public Pack Voices { get; } = new(Path.Combine(root, "Voices"),
    [
        new("flow_lm_q4.onnx", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/4f0cda7c60dddb4862d0e68ff9ff60c32ffdc9f4/onnx/flow_lm_q4.onnx", "84b113376e3a768f833a0fcd1fc596af3fa5b9f33aed62ee4a40e0f1c21862be", 84132),
        new("flow_lm_q4.onnx_data", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/4f0cda7c60dddb4862d0e68ff9ff60c32ffdc9f4/onnx/flow_lm_q4.onnx_data", "77420b5f392d2573d61b7cafcde2ec2a1a36ebe3d62be8ca3b3ef3b3ad73a6c5", 26073088),
        new("mimi_decoder.onnx", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/4f0cda7c60dddb4862d0e68ff9ff60c32ffdc9f4/onnx/mimi_decoder.onnx", "842ba85dc849f9ed19d2a34dfaed2985fde729de75c7647f6033707454ec1d3d", 41267821),
        new("tokenizer.json", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/4f0cda7c60dddb4862d0e68ff9ff60c32ffdc9f4/tokenizer.json", "401de2690406fccc33f139921ba2d4fc22784b5c32f52c7b6db33ff0f635bf4a", 303009),
        new("voices/4SZHfMpw-p46Ywgs.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/4SZHfMpw-p46Ywgs.bin", "331b969dbe31746edfdff9937fa8c27029d21c1fb3f41a6aa3dee6def0d17ce2", 256000),
        new("voices/6PWnV0Nq4wu7RVBT.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/6PWnV0Nq4wu7RVBT.bin", "f00756d86bcd873c0ab3c240a52a7470ac7f02e8cb12718e86d7563ecd9fa932", 256000),
        new("voices/LMDIYE0Oa377Qh6Z.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/LMDIYE0Oa377Qh6Z.bin", "6467e69cb22525b9a2784f661a543c0b018cba655ccc30be2e153ed2ac0f30ef", 256000),
        new("voices/NIWIOv5vTi5eRMj8.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/NIWIOv5vTi5eRMj8.bin", "762de2a472be583d3e358ad1c1e3fca0e16e7d0be7c96c70ff5116ce7437e633", 256000),
        new("voices/NbpkqMVS3CJeq2j8.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/NbpkqMVS3CJeq2j8.bin", "2023c0fddede488a609b911803345ebc333b406fbfb39d3444fae5c7459000db", 256000),
        new("voices/YyKcxPG7iIgS3jsK.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/YyKcxPG7iIgS3jsK.bin", "f73e14157996adc0b4269acbe3d5b6d7d069e814452edd811686aaa913090af4", 256000),
        new("voices/d9XCyhjo4JhkHF1d.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/d9XCyhjo4JhkHF1d.bin", "ab542932f553e16be04d530ea2cddf1fbfc655d13074343d416bb76efaee86ae", 256000),
        new("voices/gDT1nz7Ie36ZhL-C.bin", "https://huggingface.co/onnx-community/phonon-31m-en-ONNX/resolve/56191e76bdb2564dc2e3eef862504172abf748a4/voices/gDT1nz7Ie36ZhL-C.bin", "3158772a170e412789815f86182f953c8b55abf1d657817b7d0c4fa80498a06c", 256000),
    ]);
}
