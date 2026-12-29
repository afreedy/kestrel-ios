using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
namespace Kestrel;

/// <summary>The newest Kestrel, as its release says in update.json. The Mac and iPhone read the same file in
/// NewRelease.swift. It is signed with a key that only whoever makes the releases has, so nobody else can offer an update.</summary>
public sealed record NewRelease(int Build, string Version, NewRelease.File? Windows)
{
    public sealed record File(Uri Url, string Sha256, long Size);
    sealed record Sealed(string Release, byte[] Signature);
    public const string Feed = "https://github.com/afreedy/kestrel-ios/releases/latest/download/update.json", Page = "https://github.com/afreedy/kestrel-ios/releases/latest";
    public const string Key = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEcic5soqlo5ZY3JCaCLGiBnYS2ngiGiHUYpmMALf1L3oypQGSTV5FBaUgLj+BMt/x0mku3F4F+9Jt82F11/WY5Q==";
    static readonly JsonSerializerOptions small = new(JsonSerializerDefaults.Web);

    /// <summary>Null unless the signature fits.</summary>
    public static NewRelease? Read(byte[] data, string key = Key)
    {
        try
        {
            if (JsonSerializer.Deserialize<Sealed>(data, small) is not { Release: not null, Signature: not null } it) return null;
            using var check = ECDsa.Create(); check.ImportSubjectPublicKeyInfo(Convert.FromBase64String(key), out _);
            if (!check.VerifyData(Encoding.UTF8.GetBytes(it.Release), it.Signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence)) return null;
            return JsonSerializer.Deserialize<NewRelease>(it.Release, small);
        }
        catch (Exception e) when (e is JsonException or CryptographicException or FormatException) { return null; }
    }
}
