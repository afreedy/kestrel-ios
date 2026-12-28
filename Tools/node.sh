#!/bin/bash
# Downloads the Node.js that travels with the desktop apps, checks it against the
# hash below and prints the folder it is in. To update it, change all four lines.
#   bash Tools/node.sh mac|windows
set -euo pipefail
cd "$(dirname "$0")/.."
version=v24.24.0
mac=a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14
windows=97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc
case "${1:-}" in
    mac) name=node-$version-darwin-arm64; file=$name.tar.gz; want=$mac;;
    windows) name=node-$version-win-x64; file=$name.zip; want=$windows;;
    *) echo "bash Tools/node.sh mac|windows" >&2; exit 2;;
esac
out="$PWD/build/node"; mkdir -p "$out"
hash() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
if [[ ! -f "$out/$file" || "$(hash "$out/$file")" != "$want" ]]; then
    curl -fsSL "https://nodejs.org/dist/$version/$file" -o "$out/$file.part"
    [[ "$(hash "$out/$file.part")" == "$want" ]] || { rm -f "$out/$file.part"; echo "$file isn't the file it should be" >&2; exit 1; }
    mv "$out/$file.part" "$out/$file"
fi
rm -rf "${out:?}/$name"
if [[ "$file" == *.zip ]]; then unzip -q "$out/$file" "$name/node.exe" "$name/LICENSE" -d "$out"; else tar -xzf "$out/$file" -C "$out" "$name/bin/node" "$name/LICENSE"; fi
echo "$out/$name"
