#!/bin/bash
# Makes a signing identity used only for this app, in its own keychain. Runs once.
# With a fixed identity, macOS keeps the Screen Recording permission across rebuilds.
set -euo pipefail
cd "$(dirname "$0")"
[ -f signing/maccast.keychain-db ] && exit 0
umask 077
mkdir -p signing
cd signing
K="$PWD/maccast.keychain-db" T=$(mktemp -d)
cat > "$T/c.cnf" <<'C'
[req]
distinguished_name=d
x509_extensions=v
prompt=no
[d]
CN=MacCast Local Signing
[v]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
C
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$T/c.cnf" -keyout "$T/k.pem" -out "$T/c.pem" 2>/dev/null
P=(-export -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/i.p12" -passout pass:maccast -name "MacCast Local Signing")
openssl pkcs12 "${P[@]}" -legacy 2>/dev/null || openssl pkcs12 "${P[@]}"
security create-keychain -p maccast "$K"
security set-keychain-settings "$K"
security unlock-keychain -p maccast "$K"
security import "$T/i.p12" -k "$K" -P maccast -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k maccast "$K" >/dev/null 2>&1
rm -r "$T"
echo "made a local signing identity"
