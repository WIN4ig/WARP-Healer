#!/bin/sh
# WARP-Healer: install or update in one command (OpenWrt 25.12+, apk).
#
#   curl -fsSL https://raw.githubusercontent.com/WIN4ig/warp-healer/main/install.sh | sh
#   sh install.sh              # same, from a local copy: latest release
#   sh install.sh v1.0.0       # pin a release tag
#
# The current configuration in /etc/config/warp-healer is never overwritten.
set -eu

REPO="WIN4ig/warp-healer"
TAG="${1:-}"
API="https://api.github.com/repos/${REPO}/releases"
TMP="${TMPDIR:-/tmp}/warp-healer-install.$$"

command -v apk >/dev/null 2>&1 || {
	echo "warp-healer: OpenWrt 25.12+ (apk) is required; older releases need an .ipk build" >&2
	exit 1
}
command -v curl >/dev/null 2>&1 || {
	echo "warp-healer: curl is required" >&2
	exit 1
}

url="$API/latest"
[ -n "$TAG" ] && url="$API/tags/$TAG"

json=$(curl -fsSL "$url") || {
	echo "warp-healer: cannot query the release metadata" >&2
	exit 1
}
assets=$(printf '%s' "$json" | grep -o 'https://[^"]*\.apk' | sort -u)
[ -n "$assets" ] || {
	echo "warp-healer: the release has no .apk packages" >&2
	exit 1
}
n=$(printf '%s\n' "$assets" | wc -l)
[ "$n" -eq 3 ] || {
	echo "warp-healer: expected 3 packages, found $n" >&2
	exit 1
}

trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP"
for a in $assets; do
	echo "downloading ${a##*/}"
	curl -fsSL -o "$TMP/${a##*/}" "$a"
done

apk add --allow-untrusted "$TMP"/*.apk

# the package triggers are not guaranteed on every upgrade path, make the result explicit
/etc/init.d/warp-healer enable 2>/dev/null || true
/etc/init.d/warp-healer restart 2>/dev/null || true
/etc/init.d/rpcd reload 2>/dev/null || true
rm -f /tmp/luci-indexcache* 2>/dev/null || true

echo
echo "installed:"
apk list -I 2>/dev/null | grep 'warp-healer' || true
echo "service: $(ubus call service list '{"name":"warp-healer"}' 2>/dev/null | grep -q '"running": true' && echo running || echo 'started on demand')"
echo "LuCI: Services -> WARP-Healer"