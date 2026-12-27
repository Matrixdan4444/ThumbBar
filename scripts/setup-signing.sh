#!/bin/zsh
# Одноразово создаёт самоподписанный сертификат "ThumbBar Dev" для подписи кода
# и добавляет его в связку ключей login, чтобы macOS не сбрасывала Accessibility после пересборки.
set -euo pipefail

CERT_NAME="ThumbBar Dev"
if security find-identity -v -p codesigning | grep -q "\"$CERT_NAME\""; then
    echo "Сертификат \"$CERT_NAME\" уже существует."
    exit 0
fi

umask 077
TMPDIR_CERT=$(mktemp -d)
trap 'rm -rf "$TMPDIR_CERT"' EXIT

KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-certificate -c "$CERT_NAME" -p "$KEYCHAIN" > "$TMPDIR_CERT/cert.pem"; then
    echo "Использую существующий сертификат $CERT_NAME"
else
cat > "$TMPDIR_CERT/cert.cfg" <<EOF
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = $CERT_NAME

[v3_req]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMPDIR_CERT/key.pem" \
    -out "$TMPDIR_CERT/cert.pem" \
    -days 3650 \
    -config "$TMPDIR_CERT/cert.cfg"

openssl pkcs12 -export \
    -inkey "$TMPDIR_CERT/key.pem" \
    -in "$TMPDIR_CERT/cert.pem" \
    -out "$TMPDIR_CERT/cert.p12" \
    -passout pass:thumbbar \
    -legacy 2>/dev/null || \
openssl pkcs12 -export \
    -inkey "$TMPDIR_CERT/key.pem" \
    -in "$TMPDIR_CERT/cert.pem" \
    -out "$TMPDIR_CERT/cert.p12" \
    -passout pass:thumbbar

security import "$TMPDIR_CERT/cert.p12" -k "$KEYCHAIN" -P thumbbar -T /usr/bin/codesign
fi
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMPDIR_CERT/cert.pem"

security find-identity -v -p codesigning | grep -F "\"$CERT_NAME\""
