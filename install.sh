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
[ "$n" -ge 3 ] || {
	echo "warp-healer: expected at least 3 packages, found $n" >&2
	exit 1
}
# checksums are published next to the packages; verify them when the release has them
sums_url="$(printf '%s\n' "$assets" | head -n 1 | sed 's#/[^/]*$#/SHA256SUMS#')"
sums=$(curl -fsSL "$sums_url" 2>/dev/null || true)

trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP"
for a in $assets; do
	echo "downloading ${a##*/}"
	curl -fsSL -o "$TMP/${a##*/}" "$a"
done

if [ -n "$sums" ]; then
	( cd "$TMP" && printf '%s\n' "$sums" | sha256sum -c --ignore-missing - ) || {
		echo "warp-healer: checksum mismatch, refusing to install" >&2
		exit 1
	}
else
	echo "warp-healer: this release publishes no SHA256SUMS, installing without verification" >&2
fi

apk add --allow-untrusted "$TMP"/*.apk

# the package's postinst already enables and restarts the service; only the LuCI cache
# needs a nudge here (a second restart would kill the pass postinst just started)
/etc/init.d/rpcd reload 2>/dev/null || true
rm -f /tmp/luci-indexcache* 2>/dev/null || true

echo
echo "installed:"
apk list -I 2>/dev/null | grep 'warp-healer' || true
echo "service: $(ubus call service list '{"name":"warp-healer"}' 2>/dev/null | grep -q '"running": true' && echo running || echo 'started on demand')"
echo "LuCI: Services -> WARP-Healer"