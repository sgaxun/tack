#!/bin/bash
# The two halves of getting a Developer ID certificate onto this Mac:
#
#   ./scripts/signing-setup.sh csr              # make the key and the CSR to upload
#   ./scripts/signing-setup.sh import <cert.cer> # put Apple's certificate in the keychain
#   ./scripts/signing-setup.sh status           # what the keychain has now
#
# The certificate itself comes from developer.apple.com, which needs your login:
# the CSR this makes is the only file you upload there.
set -euo pipefail

cd "$(dirname "$0")/.."

DIR="$HOME/Library/Application Support/Tack/signing"
KEY="$DIR/developer-id.key"
CSR="$DIR/developer-id.certSigningRequest"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
P12PASS="tack-import-$$"

status() {
	echo "签名身份："
	security find-identity -v -p codesigning | sed 's/^/  /'
	echo
	if security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
		echo "✓ 有 Developer ID Application，可以跑 ./scripts/release.sh"
		return 0
	fi
	echo "✗ 还缺 Developer ID Application（Apple Development / Apple Distribution 不能用于商店外分发）"
	return 1
}

csr() {
	mkdir -p "$DIR"
	chmod 700 "$DIR"
	if [ -f "$CSR" ] && [ -f "$KEY" ]; then
		echo "已存在，直接上传：${CSR}"
		return 0
	fi
	openssl req -new -newkey rsa:2048 -nodes \
		-keyout "$KEY" -out "$CSR" \
		-subj "/CN=Tack Developer ID/O=Tack/C=CN" 2>/dev/null
	chmod 600 "$KEY"
	echo "已生成："
	echo "  私钥（留在这台机器，别外传）：${KEY}"
	echo "  上传给 Apple 的 CSR：${CSR}"
}

import_cert() {
	local cer="${1:-}"
	[ -n "$cer" ] || { echo "用法：$0 import <证书.cer>"; exit 2; }
	[ -f "$cer" ] || { echo "找不到 $cer"; exit 2; }
	[ -f "$KEY" ] || { echo "先运行 $0 csr 生成密钥"; exit 2; }

	# security import decides the format by the file's extension: a temp
	# file without .p12 fails with "Unknown format in import".
	local tmpdir pem p12
	tmpdir="$(mktemp -d)"
	pem="$tmpdir/cert.pem"
	p12="$tmpdir/id.p12"
	if ! openssl x509 -inform DER -in "$cer" -out "$pem" 2>/dev/null; then
		openssl x509 -in "$cer" -out "$pem"
	fi
	# -legacy writes 3DES/RC2, which the Security framework reads; the AES
	# format of OpenSSL 3+ is "Unknown format in import".
	if ! openssl pkcs12 -export -legacy -inkey "$KEY" -in "$pem" -out "$p12" -passout "pass:$P12PASS" 2>/dev/null; then
		echo "生成 p12 失败：需要带 -legacy 的 openssl（3.x / 4.x）"
		rm -rf "$tmpdir"
		exit 1
	fi

	# -T lets codesign use the key without asking every time.
	security import "$p12" -k "$KEYCHAIN" -P "$P12PASS" \
		-T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/codesign_allocate >/dev/null
	rm -rf "$tmpdir"

	echo "已导入。身份："
	security find-identity -v -p codesigning | grep "Developer ID" || {
		echo "导入成功但没看到 Developer ID 身份，检查证书是否属于 Developer ID Application。"
		exit 1
	}
	echo
	echo "私钥已在钥匙串里，删除临时文件（${KEY}）？"
	echo "  删了更安全，但如果证书要重装就得重新生成 CSR。"
	echo "  rm '$KEY'"
}

case "${1:-}" in
csr) csr ;;
import) shift; import_cert "${1:-}" ;;
status) status ;;
*)
	echo "用法：$0 csr | import <证书.cer> | status"
	exit 2
	;;
esac
