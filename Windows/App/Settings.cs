using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;
namespace Kestrel;

/// <summary>What its owner chose, kept in one small file.</summary>
sealed class Settings : IChoices
{
    sealed class Kept
    {
        public string Model { get; set; } = "";
        public string Effort { get; set; } = "low";
        public Dictionary<string, string> Accounts { get; set; } = [];
        public bool Speak { get; set; } = true;
        public string Speaker { get; set; } = "zoey";
        public uint HotMods { get; set; } = 3;
        public uint HotKey { get; set; } = 0x4B;
        public Dictionary<string, double[]> Places { get; set; } = [];
        public bool SetUp { get; set; }
        public string? MemoryPair { get; set; }
    }
    public static string Root { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kestrel");
    static readonly string file = Path.Combine(Root, "settings.json");
    readonly Kept kept = Load();
    static Kept Load() { try { return JsonSerializer.Deserialize<Kept>(File.ReadAllBytes(file)) ?? new(); } catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); } }
    bool Save()
    {
        try { Directory.CreateDirectory(Root); File.WriteAllBytes(file + ".new", JsonSerializer.SerializeToUtf8Bytes(kept)); File.Move(file + ".new", file, true); return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }
    /// <summary>The usual one with Codex until its owner picks. Smaller ones closed the wrong window and said they were done early.</summary>
    public const string UsualModel = "codex:gpt-6.3-astra";
    public string Model { get => kept.Model.Length > 0 ? kept.Model : UsualModel; set { kept.Model = value; Save(); } }
    public bool ModelPicked => kept.Model.Length > 0;
    public string Effort { get => kept.Effort; set { kept.Effort = value; Save(); } }
    IReadOnlyDictionary<string, string> IChoices.Accounts => kept.Accounts;
    public string? AccountOf(string maker) => kept.Accounts.GetValueOrDefault(maker);
    public void UseAccount(string maker, string id) { kept.Accounts = new(kept.Accounts) { [maker] = id }; Save(); }
    public bool Speak { get => kept.Speak; set { kept.Speak = value; Save(); } }
    public string Speaker { get => Phonon.Speakers.Any(s => s.Id == kept.Speaker) ? kept.Speaker : "zoey"; set { kept.Speaker = value; Save(); } }
    public (uint Mods, uint Key) HotKey { get => (kept.HotMods, kept.HotKey); set { (kept.HotMods, kept.HotKey) = value; Save(); } }
    public double[]? PlaceOn(string display) => kept.Places.GetValueOrDefault(display);
    public void Place(string display, double x, double y) { kept.Places[display] = [x, y]; Save(); }
    public bool SetUp { get => kept.SetUp; set { kept.SetUp = value; Save(); } }

    public string? MemoryLink
    {
        get
        {
            if (kept.MemoryPair is not { } pair) return null;
            try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(pair), null, DataProtectionScope.CurrentUser)); }
            catch (Exception e) when (e is CryptographicException or FormatException) { return null; }
        }
    }

    public bool UseMemoryLink(string? link)
    {
        var before = kept.MemoryPair;
        try { kept.MemoryPair = link is null ? null : Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(link), null, DataProtectionScope.CurrentUser)); }
        catch (CryptographicException) { return false; }
        if (Save()) return true;
        kept.MemoryPair = before;
        return false;
    }

    const string runs = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public static bool AtLogin
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(runs); return k?.GetValue("Kestrel") is string; }
        set { using var k = Registry.CurrentUser.CreateSubKey(runs); if (value) k.SetValue("Kestrel", $"\"{Environment.ProcessPath}\" --idle"); else k.DeleteValue("Kestrel", false); }
    }
}
