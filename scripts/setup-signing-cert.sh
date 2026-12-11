#!/bin/zsh
set -euo pipefail

CERT_NAME="${1:-${DESKBRIDGE_CODESIGN_IDENTITY:-DeskBridge Local Signing}}"

LOGIN_KEYCHAIN="$(security default-keychain -d user 2>/dev/null | tr -d '" ' || true)"
if [ -z "$LOGIN_KEYCHAIN" ] || [ ! -f "$LOGIN_KEYCHAIN" ]; then
  LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
fi

echo "==> 检查持久代码签名证书: $CERT_NAME"
echo "    目标钥匙串: $LOGIN_KEYCHAIN"

EXISTING_VALID="$(security find-identity -v -p codesigning 2>/dev/null | grep -F "\"$CERT_NAME\"" | head -n 1 || true)"
if [ -n "$EXISTING_VALID" ]; then
  echo "PASS: 已存在受信任的持久代码签名证书："
  echo "    $EXISTING_VALID"
  exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deskbridge-cert.XXXXXX")"
chmod 700 "$TMP_DIR"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

EXISTING_ANY="$(security find-identity -p codesigning 2>/dev/null | grep -F "\"$CERT_NAME\"" | head -n 1 || true)"
if [ -n "$EXISTING_ANY" ]; then
  echo "    检测到钥匙串中已有同名代码签名证书但尚未信任，直接导出并设置代码签名信任..."
  if ! security find-certificate -c "$CERT_NAME" -p "$LOGIN_KEYCHAIN" > "$TMP_DIR/signing.crt" 2>/dev/null || [ ! -s "$TMP_DIR/signing.crt" ]; then
    security find-certificate -c "$CERT_NAME" -p > "$TMP_DIR/signing.crt"
  fi
else
  echo "    正在生成 10 年期本地自签名代码签名证书..."
  cat > "$TMP_DIR/openssl.cnf" <<EOF
[req]
distinguished_name = req_dn
x509_extensions = v3_codesign
prompt = no

[req_dn]
CN = ${CERT_NAME}
O = DeskBridge Local

[v3_codesign]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

  /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -config "$TMP_DIR/openssl.cnf" \
    -keyout "$TMP_DIR/signing.key" \
    -out "$TMP_DIR/signing.crt" 2>/dev/null

  P12_PASS="$(/usr/bin/openssl rand -hex 16)"
  PKCS12_ARGS=(-export -in "$TMP_DIR/signing.crt" -inkey "$TMP_DIR/signing.key" -out "$TMP_DIR/signing.p12" -passout "pass:${P12_PASS}")
  if /usr/bin/openssl pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
    PKCS12_ARGS=(-legacy "${PKCS12_ARGS[@]}")
  fi
  /usr/bin/openssl pkcs12 "${PKCS12_ARGS[@]}"

  security import "$TMP_DIR/signing.p12" \
    -k "$LOGIN_KEYCHAIN" \
    -P "$P12_PASS" \
    -T /usr/bin/codesign \
    -T /usr/bin/security >/dev/null
fi

echo "==> 即将弹出 macOS 系统密码/Touch ID 确认窗口，以将「$CERT_NAME」设为代码签名信任根证书..."
if ! security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$TMP_DIR/signing.crt"; then
  echo ""
  echo "ERROR: 自动设置证书信任失败。"
  echo "请手动完成以下步骤（仅需一次）："
  echo "  1. 打开「钥匙串访问」App → 左侧选择「登录」钥匙串 → 分类选择「我的证书」或「证书」"
  echo "  2. 双击「$CERT_NAME」→ 展开「信任」"
  echo "  3. 将「代码签名」设置为「始终信任」，关闭窗口并输入密码确认"
  exit 1
fi

VERIFIED="$(security find-identity -v -p codesigning 2>/dev/null | grep -F "\"$CERT_NAME\"" | head -n 1 || true)"
if [ -z "$VERIFIED" ]; then
  echo "ERROR: 未在受信任代码签名身份中检测到「$CERT_NAME」，请检查钥匙串信任设置。"
  exit 1
fi

echo "PASS: 持久代码签名证书已就绪："
echo "    $VERIFIED"
