#!/bin/sh
# Builds Kestrel for Windows into build/Kestrel-Windows.zip, on a Mac, Linux or Windows with the .NET 10 SDK.
set -e
cd "$(dirname "$0")"
out="$(cd .. && pwd)/build/Kestrel-Windows"
rm -rf "$out" "$out.zip"
dotnet publish App -c Release -o "$out"
cp Install.ps1 "$out/"
cd "$out/.." && zip -qr Kestrel-Windows.zip Kestrel-Windows
echo "$out.zip"
