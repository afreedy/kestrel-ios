using System.IO;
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
        public bool Fast { get; set; }
        public Dictionary<string, string> Accounts { get; set; } = [];
        public bool Speak { get; set; } = true;
        public string Speaker { get; set; } = "zoey";
        public uint HotMods { get; set; } = 3;
        public uint HotKey { get; set; } = 0x4B;
        public Dictionary<string, double[]> Places { get; set; } = [];
        public bool SetUp { get; set; }
        public bool Careful { get; set; } = true;
        public bool Updates { get; set; } = true;
        public bool Phone { get; set; }
    }
    public static string Root { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kestrel");
    static readonly string file = Path.Combine(Root, "settings.json");
    readonly Kept kept = Load();
    static Kept Load() { try { return JsonSerializer.Deserialize<Kept>(File.ReadAllBytes(file)) ?? new(); } catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); } }
    void Save()
    {
        try { Directory.CreateDirectory(Root); File.WriteAllBytes(file + ".new", JsonSerializer.SerializeToUtf8Bytes(kept)); File.Move(file + ".new", file, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
    /// <summary>The usual one with Codex until its owner picks. Smaller ones closed the wrong window and said they were done early.</summary>
    public const string UsualModel = "codex:gpt-6.3-astra";
    public string Model { get => kept.Model.Length > 0 ? kept.Model : UsualModel; set { kept.Model = value; Save(); } }
    public bool ModelPicked => kept.Model.Length > 0;
    public string Effort { get => kept.Effort; set { kept.Effort = value; Save(); } }
    public bool Fast { get => kept.Fast; set { kept.Fast = value; Save(); } }
    IReadOnlyDictionary<string, string> IChoices.Accounts => kept.Accounts;
    public string? AccountOf(string maker) => kept.Accounts.GetValueOrDefault(maker);
    public void UseAccount(string maker, string id) { kept.Accounts = new(kept.Accounts) { [maker] = id }; Save(); }
    /// <summary>A pick that has gone is dropped, so the service's other account is used.</summary>
    public void Signed(IReadOnlyCollection<Account> all) { if (kept.Accounts.All(p => all.Any(a => a.Maker == p.Key && a.Id == p.Value))) return; kept.Accounts = kept.Accounts.Where(p => all.Any(a => a.Maker == p.Key && a.Id == p.Value)).ToDictionary(); Save(); }
    public bool Speak { get => kept.Speak; set { kept.Speak = value; Save(); } }
    public string Speaker { get => Phonon.Speakers.Any(s => s.Id == kept.Speaker) ? kept.Speaker : "zoey"; set { kept.Speaker = value; Save(); } }
    public (uint Mods, uint Key) HotKey { get => (kept.HotMods, kept.HotKey); set { (kept.HotMods, kept.HotKey) = value; Save(); } }
    public double[]? PlaceOn(string display) => kept.Places.GetValueOrDefault(display);
    public void Place(string display, double x, double y) { kept.Places[display] = [x, y]; Save(); }
    public bool SetUp { get => kept.SetUp; set { kept.SetUp = value; Save(); } }

    /// <summary>Whether each sentence is heard a second time.</summary>
    public bool Careful { get => kept.Careful; set { kept.Careful = value; Save(); } }
    public bool Updates { get => kept.Updates; set { kept.Updates = value; Save(); } }

    /// <summary>Whether an iPhone or iPad may use the AI on this PC.</summary>
    public bool Phone { get => kept.Phone; set { kept.Phone = value; Save(); } }

    /// <summary>Bridge/memory.mjs reads this file, for the calls here and for the phones.</summary>
    static readonly string memory = Path.Combine(Root, "Phone", "shared-memory");
    public static bool SharedMemory
    {
        get { try { return File.ReadAllText(memory) == "on"; } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; } }
        set { try { Directory.CreateDirectory(Path.GetDirectoryName(memory)!); File.WriteAllText(memory, value ? "on" : "off"); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
    }

    /// <summary>Bridge/skills.mjs reads this file. Sharing is on unless it says off.</summary>
    static readonly string skills = Path.Combine(Root, "Phone", "skill-sync");
    public static bool SkillSync
    {
        get { try { return File.ReadAllText(skills).Trim() != "off"; } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return true; } }
        set { try { Directory.CreateDirectory(Path.GetDirectoryName(skills)!); File.WriteAllText(skills, value ? "on" : "off"); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
    }

    const string runs = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public static bool AtLogin
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(runs); return k?.GetValue("Kestrel") is string; }
        set { using var k = Registry.CurrentUser.CreateSubKey(runs); if (value) k.SetValue("Kestrel", $"\"{Environment.ProcessPath}\" --idle"); else k.DeleteValue("Kestrel", false); }
    }
}
