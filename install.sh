#!/bin/sh
# WARP-Healer: install or update in one command (OpenWrt 21.02+ opkg/.ipk and 25.12+ apk).
#
#   wget -qO- https://raw.githubusercontent.com/WIN4ig/WARP-Healer/main/install.sh | sh
#   sh install.sh              # same, from a local copy: latest release
#   sh install.sh v1.1.18      # pin a release tag
#   WARP_HEALER_RU=1 sh install.sh     # non-interactive: 1=install ru, 0=skip prompt
#   WARP_HEALER_FORCE=1 sh install.sh  # force re-download and reinstall same versions
#
# The current configuration in /etc/config/warp-healer is never overwritten.
set -eu

REPO="WIN4ig/WARP-Healer"
TAG="${1:-}"
if [ -n "$TAG" ]; then
	case "$TAG" in
		*[!A-Za-z0-9._-]*|-*|.*)
			echo "warp-healer: invalid release tag '$TAG'" >&2
			exit 1
			;;
	esac
fi
# lookups are written to accept both "name.apk", "./name.apk", "*name.apk", and "*./name.apk"
SUM_AWK='{ p = $2; sub(/^\*/, "", p); sub(/^\.\//, "", p); if (p == n) { print $1; exit } }'

API="https://api.github.com/repos/${REPO}/releases"
DL_BASE="https://github.com/${REPO}/releases/latest/download"
[ -n "$TAG" ] && DL_BASE="https://github.com/${REPO}/releases/download/${TAG}"

if command -v apk >/dev/null 2>&1; then
	PKG_MGR="apk"
	PKG_EXT="apk"
elif command -v opkg >/dev/null 2>&1; then
	PKG_MGR="opkg"
	PKG_EXT="ipk"
else
	echo "warp-healer: OpenWrt (apk or opkg) is required" >&2
	exit 1
fi

DL_TOOL=""
if command -v wget >/dev/null 2>&1; then
	DL_TOOL="wget"
elif command -v curl >/dev/null 2>&1; then
	DL_TOOL="curl"
else
	echo "warp-healer: wget or curl is required" >&2
	exit 1
fi

_dl_file() {
	_url="$1"
	_out="$2"
	if [ "$DL_TOOL" = "wget" ]; then
		if wget -q -O "$_out" "$_url" 2>/dev/null && [ -s "$_out" ]; then
			return 0
		fi
		rm -f "$_out" 2>/dev/null || true
		command -v curl >/dev/null 2>&1 && curl -fsSL -o "$_out" "$_url" 2>/dev/null && [ -s "$_out" ]
		return $?
	fi
	curl -fsSL -o "$_out" "$_url" 2>/dev/null && [ -s "$_out" ]
}

_dl_api() {
	_url="$1"
	_tok="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
	case "$_tok" in *[!A-Za-z0-9._~+/=-]*) _tok="" ;; esac
	if command -v curl >/dev/null 2>&1; then
		if [ -n "$_tok" ]; then
			printf 'header = "Authorization: Bearer %s"\n' "$_tok" | curl -fsSL -K - "$_url" 2>/dev/null
		else
			curl -fsSL "$_url" 2>/dev/null
		fi
	elif [ "$DL_TOOL" = "wget" ]; then
		if [ -n "$_tok" ] && wget --help 2>&1 | grep -q -- '--header'; then
			wget -q --header="Authorization: Bearer $_tok" -O - "$_url" 2>/dev/null
		else
			wget -q -O - "$_url" 2>/dev/null
		fi
	else
		return 1
	fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/warp-healer-install.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
trap 'rm -rf "$TMP"; exit 130' INT
trap 'rm -rf "$TMP"; exit 143' TERM

# Prefer direct SHA256SUMS download from GitHub Releases (avoids the 60 req/h anonymous API
# rate limit behind CGNAT). Fall back to GitHub API only if direct SHA256SUMS is unavailable.
sums=""
assets=""
sums_url="${DL_BASE}/SHA256SUMS"
if _dl_file "$sums_url" "$TMP/SHA256SUMS" && [ -s "$TMP/SHA256SUMS" ]; then
	sums=$(cat "$TMP/SHA256SUMS" 2>/dev/null || true)
	assets=$(awk -v ext=".$PKG_EXT" -v base="$DL_BASE" '
		$1 ~ /^[0-9a-fA-F]{64}$/ && NF >= 2 {
			p = $2
			sub(/^\*/, "", p)
			sub(/^\.\//, "", p)
			if (p ~ /^[A-Za-z0-9._-]+$/ && length(p) > length(ext) && substr(p, length(p) - length(ext) + 1) == ext) {
				print base "/" p
			}
		}' "$TMP/SHA256SUMS" | sort -u) || assets=""
	rm -f "$TMP/SHA256SUMS"
fi

if [ -z "$assets" ]; then
	url="$API/latest"
	[ -n "$TAG" ] && url="$API/tags/$TAG"
	json=$(_dl_api "$url") || json=""
	[ -n "$json" ] || {
		echo "warp-healer: cannot query the release metadata ($url)" >&2
		echo "warp-healer: if this is a rate limit, retry with GITHUB_TOKEN=<token> sh install.sh" >&2
		exit 1
	}
	assets=$(printf '%s' "$json" \
		| grep -oE "\"browser_download_url\"[[:space:]]*:[[:space:]]*\"https://github\\.com/${REPO}/releases/download/[^\"[:space:]]*/[A-Za-z0-9._-]+\\.${PKG_EXT}\"" \
		| sed -E 's/.*"([^"]+)"$/\1/' | sort -u) || assets=""
	[ -n "$assets" ] || {
		echo "warp-healer: the release has no .${PKG_EXT} packages" >&2
		exit 1
	}
	sums_url="$(printf '%s\n' "$assets" | head -n 1 | sed 's#/[^/]*$#/SHA256SUMS#')"
fi

n=$(printf '%s\n' "$assets" | wc -l)
[ "$n" -ge 3 ] || {
	echo "warp-healer: expected at least 3 packages, found $n" >&2
	exit 1
}

install_ru="0"
ru_ans="${WARP_HEALER_RU:-}"
if [ -z "$ru_ans" ]; then
	if [ "$PKG_MGR" = "apk" ]; then
		apk info -e luci-i18n-warp-healer-ru >/dev/null 2>&1 && ru_ans="1" || true
	else
		opkg status luci-i18n-warp-healer-ru 2>/dev/null | grep -q '^Status:.*installed' && ru_ans="1" || true
	fi
fi
if [ -z "$ru_ans" ] && [ -t 1 ]; then
	if [ -t 0 ]; then
		printf "Install Russian LuCI localization (luci-i18n-warp-healer-ru)? [y/N]: "
		read -r ru_ans || ru_ans=""
	elif ( exec </dev/tty ) 2>/dev/null; then
		printf "Install Russian LuCI localization (luci-i18n-warp-healer-ru)? [y/N]: "
		read -r ru_ans </dev/tty || ru_ans=""
	fi
fi
_esc=$(printf '\033')
ru_ans=$(printf '%s' "$ru_ans" | sed "s/${_esc}\\[[0-9;?]*[A-Za-z]//g" | tr -d '\000-\040\177')
case "$ru_ans" in
	[yY]|[yY][eE][sS]|1|у|У|д|Д|да|ДА) install_ru="1" ;;
esac
if [ "$install_ru" != "1" ]; then
	assets=$(printf '%s\n' "$assets" | grep -v '/luci-i18n-warp-healer-ru[-_]') || assets=""
	[ -n "$assets" ] || {
		echo "warp-healer: no core .${PKG_EXT} packages found" >&2
		exit 1
	}
fi

if [ "${WARP_HEALER_FORCE:-0}" != "1" ]; then
	need_assets=""
	set -f
	_oifs="$IFS"
	IFS='
'
	for a in $assets; do
		IFS="$_oifs"
		fn="${a##*/}"
		if [ "$PKG_MGR" = "apk" ]; then
			apk_id="${fn%-all.apk}"
			if [ "$apk_id" != "$fn" ] && apk list -I 2>/dev/null | awk -v id="$apk_id" '$1 == id { found = 1; exit } END { exit !found }'; then
				echo "up to date: $apk_id"
				IFS='
'
				continue
			fi
		else
			ipk_base="${fn%_all.ipk}"
			pkg_name="${ipk_base%%_*}"
			pkg_ver="${ipk_base#*_}"
			if [ "$ipk_base" != "$fn" ] && opkg list-installed "$pkg_name" 2>/dev/null | grep -qxF "${pkg_name} - ${pkg_ver}"; then
				echo "up to date: ${pkg_name} (${pkg_ver})"
				IFS='
'
				continue
			fi
		fi
		need_assets="${need_assets}${need_assets:+
}$a"
		IFS='
'
	done
	IFS="$_oifs"
	set +f
	assets="$need_assets"
fi

if [ -n "$assets" ]; then
	# Only a 404 means the release really publishes no checksums; a 403/5xx or a dead connection
	# is a different problem and must not be reported as "no SHA256SUMS".
	if [ -z "$sums" ]; then
		if command -v curl >/dev/null 2>&1; then
			sums_http=$(curl -sSL -o "$TMP/SHA256SUMS" -w '%{http_code}' "$sums_url" 2>/dev/null) || sums_http=""
			case "$sums_http" in
				200) sums=$(cat "$TMP/SHA256SUMS" 2>/dev/null || true) ;;
				404) ;;
				*)
					if [ -n "$sums_http" ]; then
						echo "warp-healer: cannot download $sums_url (HTTP $sums_http)" >&2
					else
						echo "warp-healer: cannot download $sums_url (no response)" >&2
					fi
					echo "warp-healer: refusing to install unverified packages" >&2
					exit 1
					;;
			esac
		elif _dl_file "$sums_url" "$TMP/SHA256SUMS" && [ -s "$TMP/SHA256SUMS" ]; then
			sums=$(cat "$TMP/SHA256SUMS" 2>/dev/null || true)
		else
			echo "warp-healer: cannot download $sums_url (network error or HTTP error)" >&2
			echo "warp-healer: refusing to install unverified packages" >&2
			exit 1
		fi
		rm -f "$TMP/SHA256SUMS"
	fi
	set -f
	_oifs="$IFS"
	IFS='
'
	for a in $assets; do
		IFS="$_oifs"
		echo "downloading ${a##*/}"
		_dl_file "$a" "$TMP/${a##*/}" || {
			echo "warp-healer: failed to download ${a##*/}" >&2
			exit 1
		}
		IFS='
'
	done
	IFS="$_oifs"
	set +f

	# Verify every package against the published list. The comparison is written out by hand:
	# busybox sha256sum has no --ignore-missing, and this script runs on the router.
	if [ -n "$sums" ]; then
		for f in "$TMP"/*."$PKG_EXT"; do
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

	if [ "$PKG_MGR" = "apk" ]; then
		set -- --allow-untrusted
		if [ "${WARP_HEALER_FORCE:-0}" = "1" ]; then
			apk add --help 2>&1 | grep -q -- '--reinstall' && set -- "$@" --reinstall
		fi
		if [ ! -d /var/cache/apk ] || [ -z "$(ls -A /var/cache/apk 2>/dev/null || true)" ]; then
			apk update || true
		fi
		if ! apk add "$@" "$TMP"/*.apk; then
			apk update || true
			apk add "$@" "$TMP"/*.apk
		fi
	else
		set --
		for pat in "warp-healer" "luci-app-warp-healer" "luci-i18n-warp-healer-ru"; do
			for f in "$TMP"/${pat}[-_][0-9]*.ipk; do
				[ -f "$f" ] && set -- "$@" "$f"
			done
		done
		[ "$#" -gt 0 ] || set -- "$TMP"/*.ipk
		[ "${WARP_HEALER_FORCE:-0}" = "1" ] && set -- --force-reinstall "$@"
		if [ ! -d /var/opkg-lists ] || [ -z "$(ls -A /var/opkg-lists 2>/dev/null || true)" ]; then
			opkg update || true
		fi
		if ! opkg install "$@"; then
			opkg update || true
			opkg install "$@"
		fi
	fi

	# Package postinst scripts already restart the service and rpcd, and clear LuCI caches.
fi

if [ "$PKG_MGR" = "apk" ]; then
	apk info -e warp-healer >/dev/null 2>&1 || {
		echo "warp-healer: core package failed to install" >&2
		exit 1
	}
else
	opkg status warp-healer 2>/dev/null | grep -q '^Status:.*installed' || {
		echo "warp-healer: core package failed to install (check opkg feeds / dependencies: ip, curl, jsonfilter)" >&2
		exit 1
	}
fi

echo
echo "installed:"
if [ "$PKG_MGR" = "apk" ]; then
	apk list -I 2>/dev/null | grep 'warp-healer' || true
else
	opkg list-installed 2>/dev/null | grep 'warp-healer' || true
fi
echo "service: $(ubus call service list '{"name":"warp-healer"}' 2>/dev/null | grep -q '"running": true' && echo running || echo 'started on demand')"
echo "LuCI: Services -> WARP-Healer"
