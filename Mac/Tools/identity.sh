#!/bin/bash
# The certificate public copies of Kestrel for Mac are signed with. It names no
# person. macOS ties the permissions people give Kestrel to it, so with another one
# everybody has to give them again: keep a backup of the folder.
# Makes it the first time, then prints "<fingerprint> <keychain>".
set -euo pipefail
home="${KESTREL_SIGNING:-$HOME/Library/Application Support/Kestrel Release}"
chain="$home/kestrel.keychain-db"
if [[ ! -f "$chain" ]]; then
    umask 077; mkdir -p "$home"
    work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
    openssl rand -hex 24 >"$home/password"
    printf '[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=Kestrel\nO=Kestrel open source project\n[v3]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' >"$work/cert.cnf"
    openssl req -x509 -newkey rsa:3072 -nodes -days 9125 -keyout "$work/key.pem" -out "$home/certificate.pem" -config "$work/cert.cnf" 2>/dev/null
    pack() { openssl pkcs12 -export "$@" -inkey "$work/key.pem" -in "$home/certificate.pem" -out "$work/both.p12" -passout "file:$home/password" 2>/dev/null; }
    # The Mac's keychain only reads the older format, which newer OpenSSL makes on request.
    pack -legacy || pack
    security create-keychain -p "$(cat "$home/password")" "$chain.new"
    security unlock-keychain -p "$(cat "$home/password")" "$chain.new"
    security import "$work/both.p12" -k "$chain.new" -P "$(cat "$home/password")" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$(cat "$home/password")" "$chain.new" >/dev/null
    mv "$chain.new" "$chain"
fi
security unlock-keychain -p "$(cat "$home/password")" "$chain"
echo "$(openssl x509 -in "$home/certificate.pem" -noout -fingerprint -sha1 | sed 's/.*=//;s/://g') $chain"
