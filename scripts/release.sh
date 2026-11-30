#!/bin/bash
# Signs Tack with a Developer ID certificate, notarizes it and staples the
# ticket, so that anyone can install it with a double click.
#
#   ./scripts/release.sh --check    # what is missing on this Mac
#   ./scripts/release.sh            # build, sign, notarize, staple, verify
#
# The defaults fit the certificate in this account; override them with the
# environment:
#   IDENTITY="Developer ID Application: Name (TEAMID)" \
#   NOTARY_PROFILE=tack-notary ./scripts/release.sh
set -euo pipefail

cd "$(dirname "$0")/.."

IDENTITY="${IDENTITY:-Developer ID Application: Gong Xun Hu (578A2MW824)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-tack-notary}"
VERSION="$(python3 -c 'import json;print(json.load(open("mygo.json"))["version"])')"
APP="build/darwin-arm64/Tack.app"
DMG="build/darwin-arm64/tack-${VERSION}-arm64.dmg"

say() { printf '%s\n' "$*"; }
ok() { printf '  ✓ %s\n' "$*"; }
missing() { printf '  ✗ %s\n' "$*"; }

has_identity() {
	security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"
}

has_profile() {
	# notarytool keeps the credentials in the login keychain.
	xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1
}

check() {
	local bad=0
	say "检查签名与公证的前置条件："
	if has_identity; then
		ok "签名证书：$IDENTITY"
	else
		missing "签名证书：$IDENTITY"
		bad=1
	fi
	if has_profile; then
		ok "公证凭据：$NOTARY_PROFILE"
	else
		missing "公证凭据：$NOTARY_PROFILE"
		bad=1
	fi
	if [ $bad -eq 0 ]; then
		say ""
		say "都齐了，运行 ./scripts/release.sh 出包。"
		return 0
	fi
	cat <<'EOF'

缺的东西这样补（一次性，约 5 分钟）：

1) Developer ID Application 证书
   developer.apple.com → Certificates, Identifiers & Profiles → Certificates →
   + → Developer ID Application → 选团队 578A2MW824。
   需要 CSR：钥匙串访问 → 证书助理 → 从证书颁发机构请求证书 →
   存储到磁盘；上传那个 .certSigningRequest，下载 .cer 双击装进钥匙串。
   装好后 `security find-identity -v -p codesigning` 里能看到
   "Developer ID Application: ..."。

2) 公证凭据（用 App 专用密码，不是 Apple ID 密码）
   appleid.apple.com → 登录与安全 → App 专用密码 → 生成一个，然后：
   xcrun notarytool store-credentials tack-notary \
     --apple-id <你的 Apple ID> \
     --team-id 578A2MW824 \
     --password <刚生成的 App 专用密码>

3) 再跑 ./scripts/release.sh
EOF
	return 1
}

if [ "${1:-}" = "--check" ]; then
	check
	exit $?
fi

check >/dev/null || { check; exit 1; }

say "打包并签名（${IDENTITY}）…"
go tool mygo build -sign "$IDENTITY"

say "提交公证（${NOTARY_PROFILE}）…"
out="$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" 2>&1)"
printf '%s\n' "$out" | tail -4
id="$(printf '%s\n' "$out" | awk -F': ' '/id: /{print $2; exit}' | tr -d ' ')"
[ -n "$id" ] || { echo "提交没有返回 id"; exit 1; }

# Ask for the status instead of holding one long request: a dropped
# connection then leaves nothing unwatched.
./scripts/notarize-wait.sh "$id"

say ""
say "可以分发了：$DMG"
say "（收件人双击打开、拖进「应用程序」即可，不再需要右键打开或 xattr。）"
