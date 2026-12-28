using System.Runtime.InteropServices;
namespace Kestrel;

/// <summary>Tells the Wi-Fi which PC this is, so a paired iPhone finds it when its address changes.
/// The name comes from the key and gives nothing away.</summary>
sealed unsafe class Announce : IDisposable
{
    [StructLayout(LayoutKind.Sequential)] struct Request { public uint Version, Interface; public nint Instance; public delegate* unmanaged<uint, nint, nint, void> Done; public nint Context, Credentials; public int Unicast; }
    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)] static extern nint DnsServiceConstructInstance(string name, string host, nint ip4, nint ip6, ushort port, ushort priority, ushort weight, uint count, nint keys, nint values);
    [DllImport("dnsapi.dll")] static extern uint DnsServiceRegister(Request* request, nint cancel);
    [DllImport("dnsapi.dll")] static extern uint DnsServiceDeRegister(Request* request, nint cancel);
    [DllImport("dnsapi.dll")] static extern void DnsServiceFreeInstance(nint instance);
    const uint Pending = 9506;
    [UnmanagedCallersOnly] static void Finished(uint status, nint context, nint instance) { App.Note($"announce: {status}"); if (instance != 0) DnsServiceFreeInstance(instance); }

    // Windows reads it again when it is taken back, so it stays for as long as Kestrel runs.
    Request* request; (string, int) now;
    public void Say(string? tag, int port)
    {
        if ((tag ?? "", port) == now) return;
        Dispose(); if (tag is null) return;
        nint instance = DnsServiceConstructInstance($"{tag}._mobiledive._tcp.local", $"{Environment.MachineName}.local", 0, 0, (ushort)port, 0, 0, 0, 0, 0); if (instance == 0) return;
        request = (Request*)NativeMemory.AllocZeroed((nuint)sizeof(Request)); *request = new() { Version = 1, Instance = instance, Done = &Finished };
        uint said = DnsServiceRegister(request, 0); if (said != Pending) { App.Note($"announce failed: {said}"); request = null; return; }
        now = (tag, port);
    }
    public void Dispose() { if (request is not null) DnsServiceDeRegister(request, 0); request = null; now = default; }
}
