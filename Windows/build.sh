#!/bin/bash
# Builds Kestrel for Windows into build/Kestrel-Windows.zip, on a Mac, Linux or Windows with the .NET 10 SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/Kestrel-Windows"; version="${VERSION:-$(cat VERSION)}"
build="$(sed -n 's/.*CURRENT_PROJECT_VERSION: //p' iOS/project.yml)"
mkdir -p build; rm -rf "$out" "$out.zip"
# Without this the build keeps the folders of whoever built it.
dotnet publish Windows/App -c Release -o "$out" -p:Version="$version" -p:InformationalVersion="$version+$build" -p:DebugType=none -p:PathMap="$PWD=." >build/windows.log || { grep -E 'error' build/windows.log | sort -u | head; exit 1; }
cp Windows/Install.ps1 "$out/"
node="$(bash Tools/node.sh windows)"
cp "$node/node.exe" "$out/"
away="$(bash Tools/away.sh windows)"
cp "$away/kestrel-away.exe" "$out/"
packages="$(dotnet nuget locals global-packages -l | sed 's/^[^:]*: //')"; packages="${packages%/}"
licenses="$out/Licenses"; mkdir -p "$licenses"
runtime=$(python3 -c 'import json,sys; print(next(l["name"].split("/")[-1] if "/" in l["name"] else l["version"] for l in json.load(open(sys.argv[1]))["runtimeOptions"]["includedFrameworks"] if l["name"]=="Microsoft.NETCore.App"))' "$out/Kestrel.runtimeconfig.json")
cp "$packages/microsoft.netcore.app.runtime.win-x64/$runtime/LICENSE.TXT" "$licenses/dotnet-LICENSE.txt"
cp "$packages/microsoft.netcore.app.runtime.win-x64/$runtime/THIRD-PARTY-NOTICES.TXT" "$licenses/dotnet-ThirdPartyNotices.txt"
cp "$packages"/microsoft.ml.onnxruntime/1.32.0/LICENSE "$licenses/OnnxRuntime-LICENSE.txt"
cp "$packages"/microsoft.ml.onnxruntime/1.32.0/ThirdPartyNotices.txt "$licenses/OnnxRuntime-ThirdPartyNotices.txt"
cp "$packages"/interop.uiautomationclient/10.19041.0/LICENSE.txt "$licenses/UIAutomation-LICENSE.txt"
cp "$node/LICENSE" "$licenses/Node-LICENSE.txt"
cp "$away/Away-LICENSES.txt" "$licenses/"
cp iOS/App/Apache-2.0.txt Docs/Licenses/Windows-libraries.txt Docs/Licenses/Kestrel-fonts-OFL.txt Docs/Licenses/Silero-VAD.txt "$licenses/"
if grep -rqaF "$HOME" "$out"; then echo "The build has your home folder in it:" >&2; grep -rlaF "$HOME" "$out" >&2; exit 1; fi
(cd build && zip -qr Kestrel-Windows.zip Kestrel-Windows)
echo "$out.zip"
