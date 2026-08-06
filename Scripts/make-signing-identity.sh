#!/bin/bash
# Create a stable self-signed code-signing identity, once.
#
# WHY THIS EXISTS
# TCC (the macOS privacy database) remembers the Photos permission against the
# app's *code signature*, via its designated requirement. Ad-hoc signatures
# (`codesign -s -`) derive that requirement from the cdhash, which changes every
# time the binary changes — so every rebuild looks like a brand new app and the
# Photos prompt reappears. Signing with a stable certificate keeps the
# designated requirement constant across rebuilds, so the grant sticks.
#
# Run once:  Scripts/make-signing-identity.sh
# Idempotent: re-running when the identity already exists is a no-op.

set -euo pipefail

IDENTITY_NAME="Mosaic Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY_NAME"; then
    echo "Identity '$IDENTITY_NAME' already exists and is valid for code signing."
    security find-identity -v -p codesigning | grep "$IDENTITY_NAME"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/openssl.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions    = v3
prompt             = no

[dn]
CN = Mosaic Dev

[v3]
basicConstraints   = critical,CA:false
keyUsage           = critical,digitalSignature
extendedKeyUsage   = critical,codeSigning
EOF

echo "==> Generating self-signed code-signing certificate"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -config "$WORK/openssl.cnf" 2>/dev/null

# OpenSSL 3 defaults to AES-256-CBC + PBKDF2 for PKCS#12, which Apple's Security
# framework cannot read — `security import` fails with "MAC verification failed
# during PKCS12 import (wrong password?)", which is misleading: the password is
# fine, the algorithms are not. Force the legacy SHA1/3DES encoding Apple accepts,
# and use a non-empty passphrase, since an empty one also trips the importer.
P12_PASS="mosaic-dev"
openssl pkcs12 -export \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$IDENTITY_NAME" -out "$WORK/identity.p12" \
    -passout "pass:$P12_PASS" \
    -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1

echo "==> Importing into the login keychain"
echo "    (macOS may ask for your login password)"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" \
    -T /usr/bin/codesign -T /usr/bin/security

# Keep the certificate around so the trust step can be retried by hand.
CERT_KEEP="$HOME/.mosaic-signing-cert.pem"
cp "$WORK/cert.pem" "$CERT_KEEP"

echo "==> Trusting the certificate for code signing"
echo "    macOS will show an authorisation dialog — approve it."
TRUSTED=1
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem" || TRUSTED=0

# Even a trusted cert is unusable by codesign if the private key's partition list
# does not name codesign: the signature attempt fails with the entirely opaque
# `errSecInternalComponent`. This step needs the login password.
echo "==> Authorising codesign to use the private key"
PARTITIONED=1
security set-key-partition-list \
    -S apple-tool:,apple:,codesign: \
    -s -l "$IDENTITY_NAME" -k "" "$KEYCHAIN" >/dev/null 2>&1 || PARTITIONED=0

echo
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY_NAME"; then
    echo "Done. '$IDENTITY_NAME' is a valid code-signing identity:"
    security find-identity -v -p codesigning | grep "$IDENTITY_NAME"
    exit 0
fi

cat <<EOF
The certificate imported, but it is not yet usable for code signing.
  trust step:          $([ "$TRUSTED" -eq 1 ] && echo "ok" || echo "NOT COMPLETED")
  key partition list:  $([ "$PARTITIONED" -eq 1 ] && echo "ok" || echo "NOT COMPLETED")

Both steps require interactive authorisation, so finish them by hand:

  1. Trust the certificate (approve the dialog that appears):
       security add-trusted-cert -r trustRoot -p codeSign \\
           -k "$KEYCHAIN" "$CERT_KEEP"

  2. Let codesign use the private key (enter your LOGIN password when asked):
       security set-key-partition-list -S apple-tool:,apple:,codesign: \\
           -s -l "$IDENTITY_NAME" "$KEYCHAIN"

  3. Confirm:
       security find-identity -v -p codesigning

Until then Scripts/bundle.sh falls back to ad-hoc signing, which works fine —
the only cost is that macOS re-asks for Photos permission after every rebuild.
EOF
exit 1
