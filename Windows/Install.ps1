# Installs Kestrel for this Windows account from the folder this script is in. No administrator needed.
$ErrorActionPreference = 'Stop'
$to = Join-Path $env:LOCALAPPDATA 'Programs\Kestrel'
Get-Process Kestrel, node, kestrel-away -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$to\*" } | Stop-Process -Force
if ((Resolve-Path $PSScriptRoot).Path -ne $to) {
  New-Item -ItemType Directory -Force $to | Out-Null
  Start-Sleep -Milliseconds 400
  Copy-Item "$PSScriptRoot\*" $to -Recurse -Force
}
$link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) 'Kestrel.lnk'))
$link.TargetPath = "$to\Kestrel.exe"; $link.WorkingDirectory = $to; $link.Description = 'Talk to your PC'; $link.Save()
"Kestrel is installed. Open it from the Start menu."
