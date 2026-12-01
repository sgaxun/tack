#!/bin/bash
# Waits for notarization submissions, then staples the ticket into the app and
# the disk image, and checks what Gatekeeper will say.
#
#   ./scripts/notarize-wait.sh <submission-id> [<submission-id>...]
#
# It asks the service for the status instead of holding the long wait of
# `notarytool submit --wait`, which dies on a flaky connection and leaves the
# submission pending with nobody watching it.
set -euo pipefail

cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-tack-notary}"
APP="build/darwin-arm64/Tack.app"
DMG="$(find build/darwin-arm64 -maxdepth 1 -name '*.dmg' -print -quit)"
IDS=("$@")
[ ${#IDS[@]} -gt 0 ] || { echo "用法：$0 <submission-id> [...]"; exit 2; }

status_of() {
	xcrun notarytool info "$1" --keychain-profile "$PROFILE" 2>/dev/null |
		awk -F': ' '/status:/{print $2; exit}'
}

accepted=""
deadline=$(( $(date +%s) + 43200 )) # 12 hours
while :; do
	pending=0
	for id in "${IDS[@]}"; do
		case " $accepted " in *" $id "*) continue ;; esac
		s="$(status_of "$id")"
		case "$s" in
		Accepted)
			echo "$(date '+%H:%M:%S') ✓ $id 通过"
			accepted="$accepted $id"
			;;
		Invalid | Rejected)
			echo "$(date '+%H:%M:%S') ✗ $id: $s"
			xcrun notarytool log "$id" --keychain-profile "$PROFILE" >"/tmp/notary-$id.json" 2>&1 || true
			echo "  日志：/tmp/notary-$id.json"
			;;
		"")
			echo "$(date '+%H:%M:%S') ? $id 查询失败，稍后重试"
			pending=1
			;;
		*)
			echo "$(date '+%H:%M:%S') … $id 仍在处理（${s}）"
			pending=1
			;;
		esac
	done
	[ $pending -eq 0 ] && break
	[ "$(date +%s)" -lt $deadline ] || { echo "等待超时（12 小时）"; exit 1; }
	sleep 60
done

if [ -z "$accepted" ]; then
	echo "没有通过的提交"
	exit 1
fi

echo "把票据钉进 App 和 dmg…"
xcrun stapler staple "$APP"
if xcrun stapler staple "$DMG" 2>/dev/null; then
	echo "dmg 已钉票据"
else
	echo "dmg 没有票据（提交的 zip 只覆盖 App）：App 已带票据，dmg 里的 App 一样能通过 Gatekeeper"
fi

echo
echo "验证："
xcrun stapler validate "$APP"
spctl -a -vvv -t exec "$APP" 2>&1 | head -5
echo
echo "可分发的包：$DMG"
