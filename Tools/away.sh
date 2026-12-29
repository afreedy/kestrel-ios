#!/bin/bash
# Builds kestrel-away, the small program in Away/ that lets a paired iPhone reach this
# computer from anywhere. It fetches the Go it needs, checks it against the hash below and
# keeps everything in build/. Prints the folder with the program and its licenses.
#   bash Tools/away.sh mac|windows      `go` as the first word runs that Go in Away/ instead
set -euo pipefail
cd "$(dirname "$0")/.."
version=go1.27.5
case "$(uname -sm)" in
    "Darwin arm64") host=darwin-arm64; want=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0;;
    *) host=""; want="";;
esac
root="$PWD/build/go"; mkdir -p "$root"
if [[ -n "$host" ]]; then
    file="$root/$version.$host.tar.gz"
    hash() { shasum -a 256 "$1" | cut -d' ' -f1; }
    if [[ ! -f "$file" || "$(hash "$file")" != "$want" ]]; then
        curl -fsSL "https://go.dev/dl/$version.$host.tar.gz" -o "$file.part"
        [[ "$(hash "$file.part")" == "$want" ]] || { rm -f "$file.part"; echo "$version isn't the file it should be" >&2; exit 1; }
        mv "$file.part" "$file"; rm -rf "$root/go"
    fi
    [[ -x "$root/go/bin/go" ]] || tar -xzf "$file" -C "$root"
    go="$root/go/bin/go"
else
    go="$(command -v go)" || { echo "Install Go first: https://go.dev/dl" >&2; exit 1; }
fi
export GOTOOLCHAIN=local GOPATH="$root/path" GOCACHE="$root/cache" GOFLAGS=-modcacherw CGO_ENABLED=0
cd Away
case "${1:-}" in
    go) shift; exec "$go" "$@";;
    mac) os=darwin arch=arm64 name=kestrel-away;;
    windows) os=windows arch=amd64 name=kestrel-away.exe;;
    *) echo "bash Tools/away.sh mac|windows" >&2; exit 2;;
esac
out="$root/../away/$os"; mkdir -p "$out"; out="$(cd "$out" && pwd)"
GOOS=$os GOARCH=$arch "$go" build -trimpath -ldflags "-s -w" -o "$out/$name" .
# Everything that is inside it, with the terms it came with.
{
    echo "kestrel-away is part of Kestrel. It contains Go and these modules."
    printf '\n==== Go\n\n'; cat "$("$go" env GOROOT)/LICENSE"
    GOOS=$os GOARCH=$arch "$go" list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}}	{{.Dir}}{{end}}{{end}}' . | sort -u | while IFS=$'\t' read -r module folder; do
        found=0
        for terms in "$folder"/LICENSE* "$folder"/LICENCE* "$folder"/COPYING* "$folder"/NOTICE* "$folder"/PATENTS*; do
            [[ -f "$terms" ]] || continue
            found=1; printf '\n==== %s, %s\n\n' "$module" "$(basename "$terms")"; cat "$terms"
        done
        [[ $found == 1 ]] || { echo "No license found for $module" >&2; exit 1; }
    done
} >"$out/Away-LICENSES.txt"
echo "$out"
