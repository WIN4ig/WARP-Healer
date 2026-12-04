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
# lookups are written to accept both "name.apk" and "./name.apk" (older releases, plain sha256sum)
SUM_AWK='{ p = $2; sub(/^\.\//, "", p); if (p == n || p == "*" n) { print $1; exit } }'

API="https://api.github.com/repos/${REPO}/releases"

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

# the anonymous API allows 60 requests per hour per IP; behind CGNAT that is not enough
token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
if [ -n "$token" ]; then
	json=$(curl -fsSL -H "Authorization: Bearer $token" "$url") || json=""
else
	json=$(curl -fsSL "$url") || json=""
fi
[ -n "$json" ] || {
	echo "warp-healer: cannot query the release metadata ($url)" >&2
	echo "warp-healer: if this is a rate limit, retry with GITHUB_TOKEN=<token> sh install.sh" >&2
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
sums_rc=0
sums=$(curl -fsSL "$sums_url" 2>/dev/null) || sums_rc=$?
# 22 is curl's HTTP error: the release really has no SHA256SUMS. Anything else is a network
# problem, and saying "the release publishes none" there sends the user down the wrong path.
if [ "$sums_rc" -ne 0 ] && [ "$sums_rc" -ne 22 ]; then
	echo "warp-healer: cannot download $sums_url (curl exit $sums_rc)" >&2
	echo "warp-healer: refusing to install unverified packages" >&2
	exit 1
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/warp-healer-install.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
for a in $assets; do
	echo "downloading ${a##*/}"
	curl -fsSL -o "$TMP/${a##*/}" "$a"
done

# Verify every package against the published list. The comparison is written out by hand:
# busybox sha256sum has no --ignore-missing, and this script runs on the router.
if [ -n "$sums" ]; then
	for f in "$TMP"/*.apk; do
		want=$(printf '%s\n' "$sums" | awk -v n="${f##*/}" "$SUM_AWK")
		[ -n "$want" ] || { echo "warp-healer: no checksum for ${f##*/}" >&2; exit 1; }
		got=$(sha256sum "$f" | cut -d' ' -f1)
		[ "$want" = "$got" ] || { echo "warp-healer: checksum mismatch for ${f##*/}" >&2; exit 1; }
	done
else
	# fail closed: this runs from a pipe as root, so an unverifiable release is not installed
	if [ "${WARP_HEALER_INSECURE:-0}" = "1" ]; then
		echo "warp-healer: no SHA256SUMS in this release, installing unverified (WARP_HEALER_INSECURE=1)" >&2
	else
		echo "warp-healer: this release publishes no SHA256SUMS; refusing to install unverified packages" >&2
		echo "warp-healer: set WARP_HEALER_INSECURE=1 to install anyway" >&2
		exit 1
	fi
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