#!/bin/sh
# Assert-based self-check for the pure helpers of rootfs/usr/bin/warp-healer.
# Runs on the router too: sh tools/test_functions.sh
set -e
# the daemon runs with set -f; a helper that relies on globbing must fail here, not on a router
set -f

_NO_UCI_COMMIT=0
SRC="$(dirname "$0")/../rootfs/usr/bin/warp-healer"
[ -f "$SRC" ] || { echo "FAIL: $SRC not found" >&2; exit 1; }

extract() {
	awk -v n="$1" 'index($0, n "() {") == 1 { p = 1 } p { print } p && /^}$/ { exit }' "$SRC"
}

load() { eval "$(extract "$1")"; }

fail() { echo "FAIL: $*" >&2; exit 1; }

load _boot_epoch_refresh
load now_ts
load _format_node_reject_reason
load _awg_pkg_kmod_version
load _refresh_watchdog
load _has_flag
load _rm_flag
load _read_flag
load _cleanup_processing_flags
load _speed_err_active
load _speed_err_record
load _wan_default_gw_for_dev
load _ensure_probe_wan_route
load _cleanup_probe_wan_route
load _ensure_endpoint_wan_route
load _commit_endpoint_wan_route
load _rollback_endpoint_wan_route
load _clear_endpoint_wan_route
load reset_all_backoffs
load network_has_pending_changes
load _save_awg_uci_state
load subnet_stat_record
load subnet_queue_weighted
load collect_other_iface_ips
_boot_epoch_refresh

# --- interface names: a newline must not slip through a per-line match ---------------------
load is_safe_name
ok_name() { is_safe_name "$1" || fail "expected valid name: $1"; }
bad_name() { is_safe_name "$1" && fail "expected invalid name"; return 0; }
ok_name "wan6"
ok_name "wan.6_x-1"
bad_name ""
bad_name "wan6
x"
bad_name "wan 6"
bad_name "wan/6"
bad_name "../wan6"
bad_name "."
bad_name ".."
bad_name "-foo"
bad_name ".hidden"

T=/tmp/warp-healer-test.$$
WH_STATE_DIR="$T/state"
export WH_STATE_DIR
mkdir -p "$T" "$WH_STATE_DIR/lock"
_GLOCK=/tmp/warp-healer-test-global.lock
_g_locked=0
_g_lock() {
	while ! mkdir "$_GLOCK" 2>/dev/null; do
		[ -n "$(find "$_GLOCK" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rm -rf "$_GLOCK" 2>/dev/null || true
		sleep 0.05 2>/dev/null || sleep 1
	done
	_g_locked=1
}
_g_unlock() {
	[ "${_g_locked:-0}" -eq 1 ] && rmdir "$_GLOCK" 2>/dev/null || true
	_g_locked=0
}
trap '_g_unlock; rm -rf "$T"' EXIT

# --- endpoint validation / endpoint formatting -------------------------------
load is_valid_ipv6
load is_valid_endpoint
load split_endpoint
load format_endpoint

ok() { is_valid_endpoint "$1" || fail "expected valid endpoint: $1"; }
bad() { is_valid_endpoint "$1" && fail "expected invalid endpoint: $1"; return 0; }

ok "8.47.69.40:4500"
ok "255.255.255.255:65535"
ok "1.2.3.4:1"
ok "[2606:4700:4700::1111]:443"
bad ""
bad "8.47.69.40"
bad "999.1.1.1:99999"
bad "999.1.1.1:443"
bad "1.2.3.256:443"
bad "8.47.69.40:0"
bad "8.47.69.40:65536"
bad "example.com:443"
bad "1.2.3.4:80:90"
bad "[2606:4700:4700::1111]"
bad "[::::]:443"
bad "[::]:443"

split_endpoint "1.2.3.4:443" || fail "split_endpoint IPv4"
[ "$_EP_HOST" = "1.2.3.4" ] && [ "$_EP_PORT" = "443" ] || fail "split_endpoint IPv4 values"
split_endpoint "[2606:4700::1]:51820" || fail "split_endpoint IPv6"
[ "$_EP_HOST" = "2606:4700::1" ] && [ "$_EP_PORT" = "51820" ] || fail "split_endpoint IPv6 values"
split_endpoint "no-port" && fail "split_endpoint accepted a bare host"
[ "$(format_endpoint "2606:4700::1" 51820)" = "[2606:4700::1]:51820" ] || fail "format_endpoint IPv6"
[ "$(format_endpoint "1.2.3.4" 443)" = "1.2.3.4:443" ] || fail "format_endpoint IPv4"

# --- URL helpers used to pin DNS inside the tunnel ---------------------------
load url_host_of
load url_port_of

[ "$(url_host_of "https://ntc.party/path")" = "ntc.party" ] || fail "url_host_of domain"
[ "$(url_host_of "https://user:pw@example.org:8443/x")" = "example.org" ] || fail "url_host_of userinfo"
[ "$(url_host_of "https://[2606:4700::1]:8443/x")" = "2606:4700::1" ] || fail "url_host_of IPv6"
[ "$(url_port_of "https://ntc.party/")" = "443" ] || fail "url_port_of default 443"
[ "$(url_port_of "http://ntc.party/")" = "80" ] || fail "url_port_of default 80"
[ "$(url_port_of "https://ntc.party:8443/")" = "8443" ] || fail "url_port_of explicit"
[ "$(url_port_of "https://[2606:4700::1]/")" = "443" ] || fail "url_port_of bracketed IPv6 default"
[ "$(url_port_of "https://[2606:4700::1]:8443/x")" = "8443" ] || fail "url_port_of bracketed IPv6 explicit"

# --- tunnel DNS cache (TTL 60 s, prunes expired lines) ------------------------
# the DNS helpers ask the wg tool for the current endpoint; there are no devices here
get_wg_tool() { return 1; }
load dns_path_id
load dns_cache_get
load dns_cache_put
DNS_TTL_S=60
ZZDEV="zzdev.$$"
DC=${WH_STATE_DIR}/warp-healer-dns."$ZZDEV"
rm -f "$DC"
dns_cache_put "$ZZDEV" ntc.party A 1.2.3.4
[ "$(dns_cache_get "$ZZDEV" ntc.party A)" = "1.2.3.4" ] || fail "dns cache miss"
[ -z "$(dns_cache_get "$ZZDEV" ntc.party AAAA)" ] || fail "dns cache ignores qtype"
[ -z "$(dns_cache_get "$ZZDEV" other.party A)" ] || fail "dns cache ignores host"
printf "ntc.party|A|9.9.9.9|1000000000\n" > "$DC"
dns_cache_get "$ZZDEV" ntc.party A && fail "expired dns entry used"
dns_cache_put "$ZZDEV" other.party A 5.6.7.8
grep -q 'ntc.party' "$DC" && fail "expired dns entry not pruned"
[ "$(dns_cache_get "$ZZDEV" other.party A)" = "5.6.7.8" ] || fail "dns cache store"

# negative marker: an unresolvable host is not asked again for DNS_NEG_TTL_S
load resolve_all_in_dev
load dns_resolver_down
load dns_mark_resolver_down
DNS_NEG_TTL_S=10
DNS_DOWN_TTL_S=15
printf "dead.example|NEG|-|%s\n" "$(date +%s)" > "$DC"
out=$(resolve_all_in_dev "$ZZDEV" dead.example) || true
[ -z "$out" ] || fail "negative cache ignored for dead.example"
printf "old.example|NEG|-|1000000000\n" > "$DC"
dns_cache_get "$ZZDEV" old.example NEG && fail "stale NEG marker honoured"

# NEG_AAAA marker: an IPv4-only domain caches the missing AAAA answer for DNS_NA_TTL_S
load resolve_qtype_in_dev
DNS_NA_TTL_S=300
printf "ipv4only.example|NEG_AAAA|-|%s|\n" "$(date +%s)" > "$DC"
resolve_doh_in_dev() { fail "resolve_doh_in_dev must not be called when NEG_AAAA is cached"; }
resolve_qtype_in_dev "$ZZDEV" ipv4only.example AAAA && fail "expected failure from cached NEG_AAAA"
unset -f resolve_doh_in_dev

# resolver-down marker: no DNS at all for DNS_DOWN_TTL_S after a connection failure
dns_mark_resolver_down "$ZZDEV"
dns_resolver_down "$ZZDEV" || fail "resolver-down marker not detected"
printf "%s\n" "$(( $(date +%s) - 60 ))" > ${WH_STATE_DIR}/warp-healer-dns-down."$ZZDEV"
dns_resolver_down "$ZZDEV" && fail "stale resolver-down marker honoured"

# an endpoint switch must drop the markers of the previous dead path, keeping positive answers
load dns_reset_dev
printf "host.a|A|1.2.3.4|%s\nhost.b|NEG|-|%s\n" "$(date +%s)" "$(date +%s)" > "$DC"
dns_mark_resolver_down "$ZZDEV"
# load() defines it at runtime; the only static definition is the stub far below
# shellcheck disable=SC2218
dns_reset_dev "$ZZDEV"
[ -f ${WH_STATE_DIR}/warp-healer-dns-down."$ZZDEV" ] && fail "dns-down marker survived the endpoint switch"
grep -q 'host.b' "$DC" && fail "NEG row survived the endpoint switch"
[ "$(dns_cache_get "$ZZDEV" host.a A)" = "1.2.3.4" ] || fail "positive dns answer lost on reset"

# markers are also bound to the endpoint that produced them, so a forgotten reset cannot block
printf "pathed.host|NEG|-|%s|8.8.8.8:1\n" "$(date +%s)" > "$DC"
dns_cache_get "$ZZDEV" pathed.host NEG && fail "NEG from another path accepted"
printf "samepath.host|NEG|-|%s|\n" "$(date +%s)" > "$DC"
dns_cache_get "$ZZDEV" samepath.host NEG >/dev/null || fail "NEG for the current path rejected"
printf "%s|9.9.9.9:1\n" "$(date +%s)" > ${WH_STATE_DIR}/warp-healer-dns-down."$ZZDEV"
dns_resolver_down "$ZZDEV" && fail "dns-down marker from another path accepted"
printf "%s|\n" "$(date +%s)" > ${WH_STATE_DIR}/warp-healer-dns-down."$ZZDEV"
dns_resolver_down "$ZZDEV" || fail "dns-down marker for the current path rejected"
rm -f ${WH_STATE_DIR}/warp-healer-dns-down."$ZZDEV" "$DC"

# --- JSON escaping -----------------------------------------------------------
load json_esc

[ "$(json_esc 'a"b\c')" = 'a\"b\\c' ] || fail "json_esc quote/backslash"
[ "$(json_esc "$(printf 'a\tb')")" = "a b" ] || fail "json_esc tab"
# Fast-path equivalence against full tr|tr|sed across safe, control, UTF-8, and metachar inputs
_je_legacy() {
	printf "%s" "$1" | tr -d '\000-\010\013\014\016-\037\177' | tr '\t\r\n' '   ' | sed 's/\\/\\\\/g; s/"/\\"/g'
}
for _je_s in \
	"" \
	"awg10" \
	"162.159.192.10:2408" \
	"Jc=6 J=40-120 I1=28b" \
	"Best partial match active (5/8 checks)" \
	"a\"b\"c" \
	"a\\b\\\\c" \
	"$(printf 'line1\nline2\r\t\001\177end')" \
	"$(printf '\033[31mred\033[0m')" \
	"Привет мир" \
	'$(id)' \
	"a&b;c<d>e'f\`g"
do
	[ "$(json_esc "$_je_s")" = "$(_je_legacy "$_je_s")" ] || fail "json_esc mismatch on: $_je_s"
done
unset -f _je_legacy

json_valid() {
	if command -v jsonfilter >/dev/null 2>&1; then
		jsonfilter -e '@' >/dev/null 2>&1
	elif command -v python3 >/dev/null 2>&1; then
		python3 -c 'import json,sys; json.load(sys.stdin)'
	else
		return 0
	fi
}

load pipe_file_to_json_array
printf '%s\n' '1.2.3.4:443|HEL|10|0' '5.6.7.8:500|a"b|20|1' > "$T/pool"
out=$(pipe_file_to_json_array "$T/pool" pool)
printf "%s" "$out" | json_valid || fail "pool JSON is not valid: $out"
printf "%s" "$out" | grep -qF '"ep":"1.2.3.4:443"' || fail "pool JSON endpoint: $out"
printf "%s" "$out" | grep -qF '"loss_pct":"1"' || fail "pool JSON loss: $out"
printf "%s" "$out" | grep -qF "\"colo\":\"a\\\"b\"" || fail "pool JSON quote escaping: $out"
[ "$(pipe_file_to_json_array "$T/missing" pool)" = "[]" ] || fail "missing pool file is not []"

# --- pool sorting ------------------------------------------------------------
load sort_good_pool_file
printf '%s\n' '1.1.1.1:443|HEL|30|2|0' '2.2.2.2:443|AMS|10|0|0' '3.3.3.3:443|DME|50|0|0' \
	'4.4.4.4:443|ARN|abc|0|0' '|empty|1|0|0' > "$T/pool2"
sort_good_pool_file "$T/pool2" "$T/pool2.sorted" 4 || fail "sort_good_pool_file"
[ "$(wc -l < "$T/pool2.sorted" | tr -d ' \n')" = "4" ] || fail "junk row was not dropped"
first=$(sed -n '1s/|.*//p' "$T/pool2.sorted")
[ "$first" = "2.2.2.2:443" ] || fail "pool sorted by loss then RTT, got first=$first"
last=$(sed -n '4s/|.*//p' "$T/pool2.sorted")
[ "$last" = "1.1.1.1:443" ] || fail "lossy endpoint must sort last, got $last"
sort_good_pool_file "$T/pool2" "$T/pool2.limited" 3 || fail "sort_good_pool_file with limit"
[ "$(wc -l < "$T/pool2.limited" | tr -d ' \n')" = "3" ] || fail "pool limit not applied"

# --- subnet parsing ----------------------------------------------------------
DEFAULT_WARP_SUBNETS="8.6.112 8.34.70"
SUBNETS_FILE="$T/subnets"
load load_warp_subnets
rm -f "$SUBNETS_FILE"
WARP_SUBNETS=""
load_warp_subnets || true
[ "$WARP_SUBNETS" = "$DEFAULT_WARP_SUBNETS" ] || fail "fallback pool not used"
printf '%s\n' '# comment' '8.1.2' '8.1.2' '10.0.0.0/22' 'bad line' '256.1.1' > "$SUBNETS_FILE"
load_warp_subnets || true
case " $WARP_SUBNETS " in *" 8.1.2 "*) ;; *) fail "subnet 8.1.2 missing: $WARP_SUBNETS" ;; esac
[ "$(printf "%s\n" $WARP_SUBNETS | grep -c '^8.1.2$')" = "1" ] || fail "duplicate subnet kept"
for s in 10.0.0 10.0.1 10.0.2 10.0.3; do
	case " $WARP_SUBNETS " in *" $s "*) ;; *) fail "/22 not expanded to $s" ;; esac
done
case "$_SUBNETS_MSG" in *"ignored"*) ;; *) fail "invalid entries not reported: $_SUBNETS_MSG" ;; esac

# --- AWG profile tuples ------------------------------------------------------
load format_awg_tuple
load parse_awg_tuple
load normalize_awg_tuple

parse_awg_tuple "4|40|70|<b 0x0011><r 8>||on" || fail "legacy 6-field tuple rejected"
[ "$_T_JC" = "4" ] && [ "$_T_RT" = "1" ] && [ -z "$_T_I3" ] || fail "legacy tuple parsed wrong"
parse_awg_tuple "5|60|220|i1|i2|i3|i4|i5|0" || fail "9-field tuple rejected"
[ "$_T_I5" = "i5" ] && [ "$_T_RT" = "0" ] || fail "9-field tuple parsed wrong"
parse_awg_tuple "a|b" && fail "garbage tuple accepted"
[ "$(normalize_awg_tuple "4|40|70|i1||on")" = "4|40|70|i1|||||1" ] || fail "6->9 normalization"
# Range and syntax validation
parse_awg_tuple "||||||||0" || fail "empty junk tuple (unconfigured UCI) rejected"
parse_awg_tuple "0|0|0||||||off" || fail "zero boundary tuple rejected"
parse_awg_tuple "128|1280|1280||||||1|1280" || fail "upper boundary tuple rejected"
parse_awg_tuple "129|40|70||||||0" && fail "jc > 128 accepted"
parse_awg_tuple "-1|40|70||||||0" && fail "negative jc accepted"
parse_awg_tuple "abc|40|70||||||0" && fail "non-numeric jc accepted"
parse_awg_tuple "4|100|50||||||0" && fail "jmin > jmax accepted"
parse_awg_tuple "4|40||||||0" && fail "jmin without jmax accepted"
parse_awg_tuple "4|40|1281||||||0" && fail "jmax > 1280 accepted"
parse_awg_tuple "4|40|70||||||bogus" && fail "invalid random-trailers accepted"
parse_awg_tuple "4|40|70||||||1|200-100" && fail "pad min > max accepted"
parse_awg_tuple "4|40|70||||||1|10-1281" && fail "pad > 1280 accepted"
parse_awg_tuple "4|40|70||||||1|-5" && fail "negative pad accepted"
parse_awg_tuple "4|40|70||||||1|abc" && fail "non-numeric pad accepted"

# --- IATA node filter --------------------------------------------------------
load node_status
load normalize_nodes

node_status HEL include "HEL ARN" || fail "include: HEL must be allowed"
node_status DME include "HEL ARN" && fail "include: DME must be rejected"
node_status DME exclude "DME" && fail "exclude: DME must be rejected"
node_status HEL exclude "DME" || fail "exclude: HEL must be allowed"
nrc=0; node_status "?" exclude "DME" || nrc=$?
[ "$nrc" -eq 2 ] || fail "unknown colo must return 2"
node_status HEL disabled "" || fail "disabled filter must allow anything"
[ "$(normalize_nodes 'hel, arn')" = "HEL ARN " ] || fail "normalize_nodes"

# --- the probe is judged by reachability only; the user's checks belong to the live iface ---
PROBE_IFACE=wh_probe
PROBE_NEUTRAL_CHECKS="1.1.1.1 | https://1.1.1.1"
_PROBE_USE_CHECKS=0
load check_iface_strict
resolve_dev() { printf "%s" "$1"; }
log_warp_healer() { :; }
PROBE_CFG_READ=0
config_list_foreach() {
	case "$2" in
		probe_checks|checks) PROBE_CFG_READ=1; "$3" "cfg-only.example" ;;
	esac
}
_eval_check_item() {
	_CHK_COUNT=$((_CHK_COUNT + 1))
	_CHK_PASSED=1
	_CHK_LAST_OK="$1"
}
check_iface_strict "$PROBE_IFACE" sec all 1 0 || fail "check_iface_strict failed on the probe"
[ "$_CHK_LAST_OK" = "$PROBE_NEUTRAL_CHECKS" ] || fail "probe must use the neutral check, got '$_CHK_LAST_OK'"
[ "$PROBE_CFG_READ" -eq 0 ] || fail "probe must not read probe_checks/checks from the config"
# target recovery asks the probe to judge by the user's own checks instead
_PROBE_USE_CHECKS=1
PROBE_CFG_READ=0
check_iface_strict "$PROBE_IFACE" sec all 1 0 || fail "probe check in target mode failed"
[ "$_CHK_LAST_OK" = "cfg-only.example" ] || fail "probe must use the user's checks in target mode, got '$_CHK_LAST_OK'"
_PROBE_USE_CHECKS=0
check_iface_strict wan6 sec all 1 0 || fail "check_iface_strict failed on the live iface"
[ "$_CHK_LAST_OK" = "cfg-only.example" ] || fail "live iface must use checks, got '$_CHK_LAST_OK'"

# --- speed cache + age -------------------------------------------------------
load get_cached_speed_for_iface
load get_speed_age_for_iface

ZZTEST="zztest.$$"
SF=${WH_STATE_DIR}/warp-healer-speed."$ZZTEST"
rm -f "$SF"
printf "%s|%s|%s\n" "8.47.69.40:4500" "12345" "$(( $(date +%s) - 42 ))" > "$SF"
[ "$(get_cached_speed_for_iface "$ZZTEST" "8.47.69.40:4500")" = "12345" ] || fail "cached speed not read back"
[ -z "$(get_cached_speed_for_iface "$ZZTEST" "1.1.1.1:1")" ] || fail "cached speed is not endpoint-keyed"
age=$(get_speed_age_for_iface "$ZZTEST" "8.47.69.40:4500")
[ -n "$age" ] && [ "$age" -ge 40 ] && [ "$age" -le 60 ] || fail "unexpected speed age: $age"
[ -z "$(get_speed_age_for_iface "$ZZTEST" "1.1.1.1:1")" ] || fail "speed age is not endpoint-keyed"
printf "%s|%s\n" "8.47.69.40:4500" "12345" > "$SF"
[ "$(get_cached_speed_for_iface "$ZZTEST" "8.47.69.40:4500")" = "12345" ] || fail "legacy 2-field speed cache broke"
[ -z "$(get_speed_age_for_iface "$ZZTEST" "8.47.69.40:4500")" ] || fail "legacy cache must have no age"
rm -f "$SF"

# --- endpoint switch: never ifdown/ifup (nor write UCI) over the user's pending changes ---
load format_endpoint
load apply_endpoint_runtime

CALLS="$T/calls"
PENDING=1
get_wg_tool() { echo awg; }
log_warp_healer() { :; }
dns_reset_dev() { :; }
resolve_dev() { printf "%s" "$1"; }
sleep_interruptible() { return 0; }
network_has_pending_changes() { [ "$PENDING" -eq 1 ]; }
awg() { return 1; }
uci() {
	case "$*" in
		*set*|*commit*|*delete*) printf "uci %s\n" "$*" >> "$CALLS" ;;
	esac
	return 0
}
ifdown() { printf "ifdown %s\n" "$*" >> "$CALLS"; }
ifup() { printf "ifup %s\n" "$*" >> "$CALLS"; }

: > "$CALLS"
apply_endpoint_runtime wan6 network.wan6 1.2.3.4 443 && fail "applied the endpoint with pending UCI changes"
[ -s "$CALLS" ] && fail "touched UCI or the interface with pending UCI changes: $(cat "$CALLS")"

# the same call must go through once the user has nothing pending
PENDING=0
: > "$CALLS"
apply_endpoint_runtime wan6 network.wan6 1.2.3.4 443 || fail "apply_endpoint_runtime failed on the clean path"
grep -q 'endpoint_host=1.2.3.4' "$CALLS" || fail "endpoint_host was not written: $(cat "$CALLS")"
grep -q 'commit network' "$CALLS" || fail "network was not committed: $(cat "$CALLS")"
grep -q '^ifup wan6' "$CALLS" || fail "interface was not brought back up: $(cat "$CALLS")"

# The PSK file must still exist when the rollback re-adds the peer. Regression: it was removed
# before that branch, so the restore called awg with a missing file and left no peer at all.
# The runtime path needs /sys/class/net/<iface>, so this only runs on Linux (router, CI).
if [ -d /sys/class/net/lo ]; then
	PSK_SEEN=""
	PSK_PREV=""
	uci() {
		case "$*" in
			*get*network.lo.public_key*) echo "cHVicHViaz0=" ;;
			*get*network.lo.preshared_key*) echo "c2VjcmV0cHNr" ;;
			*) : ;;
		esac
		return 0
	}
	awg() {
		case "$*" in
			*show*peers*) echo "cHVicHViaz0=" ;;
			*show*endpoints*) echo "cHVicHViaz0= 1.1.1.1:443" ;;
			*"remove"*) ;;
			*"listen-port"*) ;;
			*preshared-key*)
				for a in "$@"; do
					if [ "$PSK_PREV" = "preshared-key" ] && [ -f "$a" ]; then
						PSK_SEEN="yes"
					fi
					PSK_PREV="$a"
				done
				return 1
				;;
			*) return 1 ;;
		esac
		return 0
	}
	CALLS="$T/calls"
	: > "$CALLS"
	_NO_UCI_COMMIT=1
	apply_endpoint_runtime lo network.lo 1.2.3.4 443 >/dev/null 2>&1 || true
	_NO_UCI_COMMIT=0
	[ "$PSK_SEEN" = "yes" ] || fail "the rollback used a PSK file that was already deleted"
	# the branch for uncommitted UCI changes takes the same rollback path
	PSK_SEEN=""
	PENDING=1
	_NO_UCI_COMMIT=0
	apply_endpoint_runtime lo network.lo 1.2.3.4 443 >/dev/null 2>&1 || true
	[ "$PSK_SEEN" = "yes" ] || fail "the pending-changes rollback used a PSK file that was already deleted"
	awg() { return 1; }
	uci() {
		case "$*" in
			*set*|*commit*|*delete*) printf "uci %s\n" "$*" >> "$CALLS" ;;
		esac
		return 0
	}
	PENDING=1
else
	echo "WARN: /sys/class/net is missing (not Linux), the PSK rollback check was skipped" >&2
fi

# a runtime-only apply that could not even restore the peer must not report success
_NO_UCI_COMMIT=1
: > "$CALLS"
apply_endpoint_runtime wan6 network.wan6 1.2.3.4 443 && fail "runtime-only apply reported success after a failed peer update"
_NO_UCI_COMMIT=0

# --- canary confirmation: a changed profile must pass 2 of 3 checks ----------------------
STOP_REQ=0
sleep_interruptible() { return 0; }
load soak_confirmed
CANARY_CALLS=0
check_iface_strict() { CANARY_CALLS=$((CANARY_CALLS + 1)); [ "$CANARY_CALLS" -gt 2 ]; }
soak_confirmed x s all && fail "canary must reject a profile whose checks all fail (2 failures of 3)"
CANARY_CALLS=0
check_iface_strict() { CANARY_CALLS=$((CANARY_CALLS + 1)); [ "$CANARY_CALLS" -ne 2 ]; }
soak_confirmed x s all || fail "canary must accept a profile that fails only one check of three"
CANARY_CALLS=0
check_iface_strict() { CANARY_CALLS=$((CANARY_CALLS + 1)); [ "$CANARY_CALLS" -ne 1 ]; }
soak_confirmed x s all || fail "canary must accept a profile that fails only the first check"

# --- endpoint flap damping: suppressed while active, forgotten after it expires -----------
DAMP_SECS=900
DRY_RUN=0
load damped_file_for
load damp_endpoint
load endpoint_is_damped

DX="zzdamp.$$"
rm -f "$(damped_file_for $DX)"
endpoint_is_damped $DX "1.1.1.1:443" && fail "unknown endpoint reported as damped"
damp_endpoint $DX "1.1.1.1:443"
endpoint_is_damped $DX "1.1.1.1:443" || fail "freshly damped endpoint not reported as damped"
endpoint_is_damped $DX "2.2.2.2:443" && fail "other endpoint reported as damped"
# an entry whose deadline passed must not be honoured any more
printf "3.3.3.3:443|%s\n" "$(( $(date +%s) - 1 ))" > "$(damped_file_for $DX)"
endpoint_is_damped $DX "3.3.3.3:443" && fail "expired damping still honoured"
# and the next damp call drops it instead of keeping it forever
damp_endpoint $DX "4.4.4.4:443"
grep -q "3.3.3.3:443" "$(damped_file_for $DX)" && fail "expired damping entry not pruned"
endpoint_is_damped $DX "4.4.4.4:443" || fail "new damping entry missing after prune"
rm -f "$(damped_file_for $DX)"

# --- switch counter: only a verified change counts, and a rollback to the known value does not
DRY_RUN=0
load record_switch
load switch_stats_summary
load switch_stats_file_for

SWX="zzsw.$$"
SWF=$(switch_stats_file_for $SWX)
rm -f "$SWF"
record_switch $SWX endpoint ""
[ -f "$SWF" ] && fail "record_switch wrote a switch without an endpoint"
record_switch $SWX endpoint "1.1.1.1:443"
[ "$(wc -l < "$SWF" | tr -d ' ')" -eq 1 ] || fail "first switch not recorded: $(cat "$SWF")"
record_switch $SWX endpoint "1.1.1.1:443"
[ "$(wc -l < "$SWF" | tr -d ' ')" -eq 1 ] || fail "the same endpoint counted twice: $(cat "$SWF")"
record_switch $SWX endpoint "2.2.2.2:443"
record_switch $SWX endpoint "1.1.1.1:443"
[ "$(wc -l < "$SWF" | tr -d ' ')" -eq 3 ] || fail "a return to a known endpoint must count: $(cat "$SWF")"
[ "$(switch_stats_summary $SWX | cut -d'|' -f1)" -eq 3 ] || fail "summary count: $(switch_stats_summary $SWX)"
[ "$(switch_stats_summary $SWX | cut -d'|' -f3)" = "endpoint" ] || fail "summary reason"
# an entry older than the 24 h window is neither counted nor kept
printf "%s|endpoint|9.9.9.9:443\n" "$(( $(date +%s) - 90000 ))" >> "$SWF"
[ "$(switch_stats_summary $SWX | cut -d'|' -f1)" -eq 3 ] || fail "expired switch counted in the 24 h window"
record_switch $SWX endpoint "3.3.3.3:443"
grep -q "9.9.9.9:443" "$SWF" && fail "expired switch not pruned"
# two-field lines (written before the endpoint column existed) still parse
printf "%s|endpoint\n" "$(date +%s)" > "$SWF"
[ "$(switch_stats_summary $SWX | cut -d'|' -f1)" -eq 1 ] || fail "legacy two-field switch line broke the counter"
rm -f "$SWF"

# --- cleanup: a leftover PSK file must go even though the daemon runs with set -f -----------
load _rm_f
load stop_watchdog
load revert_soft_pendings
load cleanup_all
ifup() { :; }
cleanup_probe_iface() { :; }
_cleanup_live_probe_rule() { :; }
release_lock() { :; }
get_wg_tool() { return 1; }
log_warp_healer() { :; }
DRY_RUN=0
_CLI_DIAG=0
_CLI_DROP_IFACE=""
WATCHDOG_PID=""
_PENDING_IFUP=""
LOG_FILE="$T/zz.log"
STATUS_FILE="$T/zz.json"
PSKX=${WH_STATE_DIR}/warp-healer-psk."$ZZTEST"
_g_lock
: > "$PSKX"
set -f
cleanup_all
set +f
[ -e "$PSKX" ] && { rm -f "$PSKX"; _g_unlock; fail "cleanup_all left a PSK file behind under set -f"; }
_g_unlock
set -f

# --- the AWG sweep must escalate when nothing handshakes, not only when the tunnel is dead ---
load awg_sweep_needed
awg_sweep_needed 0 1 1 0 || fail "dead transport must allow a sweep"
awg_sweep_needed 1 0 1 4 || fail "a search where nothing handshook must allow a sweep"
awg_sweep_needed 1 1 1 8 && fail "a live path with handshakes must not sweep"
awg_sweep_needed 1 0 0 8 && fail "no search means no handshake evidence"
awg_sweep_needed 1 0 1 3 && fail "three handshake-less probes are not evidence"

load auto_awg_sweep
log_warp_healer() { :; }
check_internet() { return 0; }
CD="$T/cd.zz"
rm -f "$CD"
run_awg_autotune() { return 1; }
auto_awg_sweep zzif zzsect all disabled "" zzwg 1.2.3.4:443 "$CD" && fail "auto_awg_sweep reported success after a failed tune"
[ -f "$CD" ] || fail "auto_awg_sweep did not record its cooldown"
AC=0
run_awg_autotune() { AC=$((AC + 1)); return 1; }
auto_awg_sweep zzif zzsect all disabled "" zzwg 1.2.3.4:443 "$CD" && fail "auto_awg_sweep reported success in cooldown"
[ "$AC" -eq 0 ] || fail "auto_awg_sweep ran the tuner inside its cooldown"
# cooldown is "nothing ran", not "failed": the polish can tell the two apart
rc=0
auto_awg_sweep zzif zzsect all disabled "" zzwg 1.2.3.4:443 "$CD" || rc=$?
[ "$rc" -eq 2 ] || fail "a cooldown sweep returned $rc instead of 2"
[ "$AC" -eq 0 ] || fail "a cooldown sweep still ran the tuner"
rm -f "$CD"
run_awg_autotune() { return 0; }
printf "%s|1\n" "$(( $(date +%s) - 10 ))" > "$CD"
auto_awg_sweep zzif zzsect all disabled "" zzwg 1.2.3.4:443 "$CD" || fail "auto_awg_sweep failed a successful tune"
[ -f "$CD" ] && fail "a successful sweep left its cooldown file"
rm -f "$CD"
# the polish must run in manual mode: it tunes the profile, the endpoint stays put
MODE_SEEN=""
run_awg_autotune() { MODE_SEEN="$7"; return 0; }
auto_awg_sweep zzif zzsect all disabled "" zzwg 1.2.3.4:443 "$CD" 1 || fail "manual-mode sweep failed"
[ "$MODE_SEEN" = "1" ] || fail "polish did not run in manual mode (got '$MODE_SEEN')"
rm -f "$CD"

load target_recovery
load budget_window_secs
load rand_u32
load pick_word
load shuffle_words
_probe_clear_peer() { "$1" set "$PROBE_IFACE" peer "$PROBE_PEER_PUB" remove 2>/dev/null || true; }
setup_probe_iface() { return 0; }
pick_test_endpoints() { echo "1.1.1.1:443 2.2.2.2:443 3.3.3.3:443"; }
resolve_dev() { echo "$1"; }
endpoint_is_damped() { return 1; }
cleanup_probe_iface() { :; }
awg() { return 0; }
record_probe_result() { :; }
WARP_SUBNETS=""
PRIMARY_PORTS="2408 500 1701 4500"
ZZTGT="zztarget.$$"
TBF=${WH_STATE_DIR}/warp-healer-target-budget-"$ZZTGT"
_BUDGET_WAS="$TBF"
probe_endpoint_handshake() { return 1; }
rm -f "$TBF"
_TARGET_NO_HS=0
target_recovery "$ZZTGT" zzsect all disabled "" zzwg awg "9.9.9.9:443" && fail "target_recovery with no handshake reported success"
[ "$_TARGET_NO_HS" -eq 1 ] || fail "target_recovery did not record the zero-handshake evidence"
probe_endpoint_handshake() { return 0; }
get_trace_colo() { echo HEL; }
node_status() { return 0; }
colo_is_damped() { return 1; }
check_iface_strict() { return 1; }
rm -f "$TBF"
_TARGET_NO_HS=0
_TARGET_NO_WORK=0
target_recovery "$ZZTGT" zzsect all disabled "" zzwg awg "9.9.9.9:443" && fail "target_recovery with failing checks reported success"
[ "$_TARGET_NO_HS" -eq 0 ] || fail "target_recovery flagged a profile problem although endpoints handshook"
[ "$_TARGET_NO_WORK" -eq 1 ] || fail "target_recovery did not record that no endpoint passed the checks"
rm -f "$TBF"

# --- eval_awg_profile: a damped colo must not spin forever (it used to re-handshake forever) --
load eval_awg_profile
awg_has_cps_realloc_bug() { return 1; }
awg_has_dyn_cps() { return 1; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { "$1" set "$PROBE_IFACE" peer "$PROBE_PEER_PUB" remove 2>/dev/null || true; }
setup_probe_iface() { return 0; }
probe_endpoint_handshake() { return 0; }
get_trace_colo() { echo HEL; }
colo_is_damped() { return 0; }
record_probe_result() { :; }
check_iface_strict() { return 0; }
node_status() { return 0; }
awg() { :; }
ping_avg_ms_dev() { echo 20; }
speed_kbps_dev() { echo 1000; }
STOP_REQ=0
PROBE_IFACE=zzprobe
PROBE_PEER_PUB=zzpeer
_LAST_SPEED_KBPS=""
( eval_awg_profile zzif zzsect all disabled "" 1.2.3.4 4500 1 1 2 && : > "$T/eval.done" ) &
ep_pid=$!
ep_i=0
while [ "$ep_i" -lt 10 ]; do
	kill -0 "$ep_pid" 2>/dev/null || break
	sleep 1
	ep_i=$((ep_i + 1))
done
if kill -0 "$ep_pid" 2>/dev/null; then
	kill -9 "$ep_pid" 2>/dev/null || true
	fail "eval_awg_profile never returned with a damped colo"
fi
wait "$ep_pid" 2>/dev/null || true
[ -f "$T/eval.done" ] || fail "eval_awg_profile died without returning on a damped colo"

# --- the soft polish: no rekey, the next natural handshake proves the profile ---------------
load soft_wait_window
[ "$(soft_wait_window 0)" = "150" ] || fail "fresh session: wrong wait window"
[ "$(soft_wait_window 60)" = "115" ] || fail "60 s into the session: wrong wait window"
[ "$(soft_wait_window 120)" = "55" ] || fail "120 s into the session: wrong wait window"
soft_wait_window 121 && fail "a session past 120 s must not be polished"

if [ -d /proc ] && [ -d /sys/class/net/lo ]; then
	_g_lock
	load _save_awg_uci_state
	load _awg_set_profile
	load _awg_dump_field
	load apply_awg_params_soft
	load format_awg_desc
	load format_awg_tuple
	awg_supports_i_tags() { return 0; }
	awg_supports_padding() { return 1; }
	awg_supports_random_trailers() { return 0; }
	STOP_REQ=0
	get_wg_tool() { echo awg; }
	awg_applied_file() { echo "$T/applied"; }
	network_has_pending_changes() { return 1; }
	uci() { :; }
	log_warp_healer() { :; }
	# the mock state lives in files: a $(...) subshell would lose shell variables
	awg() {
		case "$1" in
			show) echo "peer $(cat "$T/hs" 2>/dev/null || echo 0)" ;;
			set) echo "$*" >> "$T/sets"; echo "$(( $(cat "$T/hs" 2>/dev/null || echo 0) + 1 ))" > "$T/hs" ;;
		esac
	}
	printf "8|300|900|<b 0x01>|||||0\n" > "$T/applied"
	echo "$(( $(date +%s) - 5 ))" > "$T/hs"
	: > "$T/sets"
	apply_awg_params_soft lo dummy 6 40 120 "<b 0x02>" "" "" "" "" 0 || fail "soft apply failed on a fresh session"
	grep -q '^6|40|120|<b 0x02>' "$T/applied" || fail "soft apply did not record the polished profile"
	[ "$(wc -l < "$T/sets" | tr -d ' ')" -eq 1 ] || fail "soft apply touched the device more than once"
	# a session that is already too old must be left alone
	echo "$(( $(date +%s) - 130 ))" > "$T/hs"
	: > "$T/sets"
	apply_awg_params_soft lo dummy 4 40 70 "<b 0x03>" "" "" "" "" 0 && fail "soft apply ran on an expiring session"
	[ ! -s "$T/sets" ] || fail "soft apply touched the device on an expiring session"
	# failed soft set must clean up its pending marker immediately
	echo "$(( $(date +%s) - 5 ))" > "$T/hs"
	awg() {
		case "$1" in
			show) echo "peer $(cat "$T/hs" 2>/dev/null || echo 0)" ;;
			set) return 1 ;;
		esac
	}
	apply_awg_params_soft lo dummy 4 40 70 "<b 0x04>" "" "" "" "" 0 && fail "soft apply succeeded although awg set failed"
	[ ! -f ${WH_STATE_DIR}/warp-healer-soft-pending.lo ] || { rm -f ${WH_STATE_DIR}/warp-healer-soft-pending.lo; fail "failed soft apply left pending file behind"; }
	rm -f "$T/applied" "$T/hs" "$T/sets"
	_g_unlock
else
	echo "WARN: /sys/class/net is missing, the soft-apply checks were skipped" >&2
fi

# --- drop queue & RAM-only registration cooldown --------------------------------------------
load is_safe_name
load is_valid_endpoint
load enqueue_drop_endpoint
load drain_drop_queue
LOCK_DIR="$T/droplock"
DRY_RUN=0
ZZQ="zzq.$$"
cache_tmp_file_for() { echo "$T/drop.pool.$1"; }
printf '%s\n' '1.1.1.1:2408|HEL|10|0|0' '2.2.2.2:500|ARN|20|0|0' '3.3.3.3:4500|FRA|30|0|0' > "$T/drop.pool.$ZZQ"
rm -f "${WH_STATE_DIR}/warp-healer-drop-queue.${ZZQ}" "${WH_STATE_DIR}/warp-healer-drop-queue.${ZZQ}.proc."* 2>/dev/null || true
enqueue_drop_endpoint "$ZZQ" "1.1.1.1:2408" || fail "enqueue_drop_endpoint failed for first endpoint"
enqueue_drop_endpoint "$ZZQ" "3.3.3.3:4500" || fail "enqueue_drop_endpoint failed for second endpoint"
[ "$(wc -l < "${WH_STATE_DIR}/warp-healer-drop-queue.${ZZQ}" | tr -d ' ')" = "2" ] || fail "drop queue lost an entry"
drain_drop_queue "$ZZQ" || fail "drain_drop_queue failed"
[ ! -f "${WH_STATE_DIR}/warp-healer-drop-queue.${ZZQ}" ] || fail "drain_drop_queue left queue file behind"
[ "$(wc -l < "$T/drop.pool.$ZZQ" | tr -d ' ')" = "1" ] || fail "drop queue did not prune both endpoints"
[ "$(cut -d'|' -f1 "$T/drop.pool.$ZZQ")" = "2.2.2.2:500" ] || fail "drop queue removed wrong endpoint"

load read_reg_cooldown
load record_reg_failure
REG_COOLDOWN_FILE="$T/reg.cd"
rm -f "$REG_COOLDOWN_FILE"
record_reg_failure
record_reg_failure
record_reg_failure
[ -f "$REG_COOLDOWN_FILE" ] || fail "record_reg_failure did not write RAM cooldown"
read_reg_cooldown
[ "$_RC_FAILS" -eq 3 ] || fail "read_reg_cooldown expected 3 fails, got $_RC_FAILS"
rm -f "$REG_COOLDOWN_FILE"

# --- periodic speed TTL, baseline & hybrid collapse guard -----------------------------------
load speed_baseline_get
load speed_baseline_update
load speed_check_mark
load speed_floor_for_check
load speed_test_dev
load should_run_periodic_speed
DRY_RUN=0
CHECK_DELAY=1
MIN_SPEED_KBPS=500
SPEED_CHECK_TTL_S=900
PROBE_IFACE=wh_probe
_SPEED_MIN_OVERRIDE=""
log_warp_healer() { :; }
get_cached_speed_for_iface() { printf "%s" "${_MOCK_SPD:-}"; }
get_speed_age_for_iface() { printf "%s" "${_MOCK_AGE:-}"; }
ZZS="zzs.$$"
ZZS2="zzs2.$$"
rm -f ${WH_STATE_DIR}/warp-healer-speedbase."$ZZS" ${WH_STATE_DIR}/warp-healer-speedcheck."$ZZS"
_MOCK_SPD=""; _MOCK_AGE=""
should_run_periodic_speed "$ZZS" 1.1.1.1:443 0 || fail "missing cached/check speed must trigger measurement"
speed_check_mark "$ZZS" 1.1.1.1:443
should_run_periodic_speed "$ZZS" 1.1.1.1:443 0 && fail "fresh speedcheck marker must skip extra download"
should_run_periodic_speed "$ZZS" 2.2.2.2:443 0 || fail "switched endpoint must trigger speed measurement"
printf "1.1.1.1:443|%s\n" "$(( $(date +%s) - 905 ))" > ${WH_STATE_DIR}/warp-healer-speedcheck."$ZZS"
should_run_periodic_speed "$ZZS" 1.1.1.1:443 0 || fail "expired speedcheck marker must trigger periodic check"
printf "1.1.1.1:443|%s\n" "$(date +%s)" > ${WH_STATE_DIR}/warp-healer-speedcheck."$ZZS"
should_run_periodic_speed "$ZZS" 1.1.1.1:443 1 || fail "manual trigger must always check speed"

# Hybrid floor: fast link gets min(baseline/5, 2000), slow link keeps min_speed_kbps
speed_baseline_update "$ZZS" 1.1.1.1:443 50000
[ "$(speed_baseline_get "$ZZS" 1.1.1.1:443)" = "50000" ] || fail "initial baseline wrong"
speed_baseline_update "$ZZS" 1.1.1.1:443 10000
[ "$(speed_baseline_get "$ZZS" 1.1.1.1:443)" = "40000" ] || fail "EWMA baseline smoothing wrong: $(speed_baseline_get "$ZZS" 1.1.1.1:443)"
[ "$(speed_floor_for_check "$ZZS" 1.1.1.1:443 1)" = "2000" ] || fail "fast link hybrid floor should cap at 2000 kbps"
[ "$(speed_floor_for_check "$ZZS" 1.1.1.1:443 0)" = "500" ] || fail "probe floor should stay at min_speed_kbps"
speed_baseline_update "$ZZS2" 9.9.9.9:443 3000
[ "$(speed_floor_for_check "$ZZS2" 9.9.9.9:443 1)" = "600" ] || fail "3 Mbps link floor should be 600 kbps (20%)"
rm -f ${WH_STATE_DIR}/warp-healer-speedbase."$ZZS2"

# Busy tunnel bypasses 1 MB probe; collapsed idle tunnel fails hybrid check
_SC_CALLS=0
speed_kbps_dev() { _SC_CALLS=$((_SC_CALLS + 1)); echo "$_MOCK_DL"; }
iface_live_rx_kbps() { echo "$_MOCK_RX"; }
_MOCK_RX=2500; _MOCK_DL=100; _LAST_SPEED_KBPS=""
speed_test_dev "$ZZDEV" "$ZZS" 1.1.1.1:443 1 || fail "active live traffic >= 2000 kbps must pass without probe"
[ "$_SC_CALLS" -eq 0 ] || fail "live traffic bypass still ran speed_kbps_dev"
_MOCK_RX=10; _MOCK_DL=900; _LAST_SPEED_KBPS=""
speed_test_dev "$ZZDEV" "$ZZS" 1.1.1.1:443 1 && fail "collapsed 900 kbps (<2000 on 40 Mbps baseline) should fail"
_MOCK_RX=10; _MOCK_DL=3500; _LAST_SPEED_KBPS=""
speed_test_dev "$ZZDEV" "$ZZS" 1.1.1.1:443 1 || fail "3500 kbps (>= 2000) should pass without flapping"
rm -f ${WH_STATE_DIR}/warp-healer-speedbase."$ZZS" ${WH_STATE_DIR}/warp-healer-speedcheck."$ZZS"

# --- version sync & GitHub latest tag parsing ------------------------------------------------
MAKEFILE_PATH="$(dirname "$0")/../Makefile"
JS_VIEW_PATH="$(dirname "$0")/../rootfs/www/luci-static/resources/view/warp-healer/warp-healer.js"
if [ -f "$MAKEFILE_PATH" ] && [ -f "$JS_VIEW_PATH" ]; then
	mk_ver=$(sed -n 's/^PKG_VERSION:=//p' "$MAKEFILE_PATH" | head -n 1)
	sh_ver=$(sed -n 's/^APP_VERSION="\([^"]*\)"/\1/p' "$SRC" | head -n 1)
	js_ver=$(sed -n "s/^[[:space:]]*appVersion:[[:space:]]*'\([^']*\)'.*/\1/p" "$JS_VIEW_PATH" | head -n 1)
	[ -n "$mk_ver" ] && [ "$mk_ver" = "$sh_ver" ] && [ "$mk_ver" = "$js_ver" ] || fail "version mismatch: Makefile=$mk_ver script=$sh_ver js=$js_ver"
fi
load parse_release_tag_url
load get_cached_latest_version
[ "$(parse_release_tag_url 'https://github.com/WIN4ig/WARP-Healer/releases/tag/v1.0.8')" = "1.0.8" ] || fail "tag URL parse failed"
[ "$(parse_release_tag_url 'https://github.com/WIN4ig/WARP-Healer/releases/tag/v1.2.0?foo=1')" = "1.2.0" ] || fail "tag URL with query failed"
[ -z "$(parse_release_tag_url 'https://github.com/WIN4ig/WARP-Healer/releases')" ] || fail "non-tag URL returned tag"
UPDATE_CACHE_FILE="$T/latest.ver"
printf "1700000000|1.0.9\n" > "$UPDATE_CACHE_FILE"
[ "$(get_cached_latest_version)" = "1.0.9" ] || fail "get_cached_latest_version failed"
rm -f "$UPDATE_CACHE_FILE"

# --- polish mode: a different draft profile must not rekey the healthy tunnel --------------
load _gen_dyn_i1_mask
load _gen_awg_tier_tuple
load run_awg_autotune
load format_awg_desc
load format_awg_tuple
load parse_awg_tuple
load split_endpoint
load rand_u32
load pick_word
load rand_hex_bytes
awg_supports_i_tags() { return 0; }
awg_supports_padding() { return 1; }
awg_supports_random_trailers() { return 0; }
awg_has_cps_realloc_bug() { return 1; }
awg_has_dyn_cps() { return 1; }
_iface_has_dyn_cps() { return 1; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { :; }
backup_initial_awg_once() { :; }
write_status() { :; }
log_warp_healer() { :; }
init_awg_history() { :; }
awg_history_file() { echo "$T/hist"; }
gen_i1_quic() { return 1; }
gen_i1_dns() { return 1; }
gen_i1_stun() { return 1; }
gen_i1_sip() { return 1; }
pick_test_endpoints() { echo "9.9.9.9:443"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { :; }
get_trace_colo() { echo HEL; }
node_status() { return 0; }
check_iface_strict() { return 0; }
record_probe_result() { :; }
rollback_live_awg_and_ep() { :; }
eval_awg_profile() { return 1; }
verify_live_after_switch() { return 0; }
APPLY_CALLS=0
apply_awg_params() { APPLY_CALLS=$((APPLY_CALLS + 1)); return 0; }
# the first candidate is the live profile and fails the probe; the next preset passes
HS_N=0
probe_endpoint_handshake() { HS_N=$((HS_N + 1)); [ "$HS_N" -ge 2 ]; }
uci() {
	case "$*" in
		*network.zz.awg_jc*) echo 8 ;;
		*network.zz.awg_jmin*) echo 300 ;;
		*network.zz.awg_jmax*) echo 900 ;;
		*network.zz.awg_i1*) echo "<b 0x01>" ;;
		*network.zz.awg_random_trailers*) echo 0 ;;
		*) : ;;
	esac
}
_POLISH_ONLY=1
_g_lock
RC=0
run_awg_autotune zz zzsect all disabled "" zzwg 1 "9.9.9.9:443" || RC=$?
[ "$RC" -eq 1 ] || { _g_unlock; fail "polish with a different draft returned $RC instead of 1"; }
[ "$APPLY_CALLS" -eq 0 ] || { _g_unlock; fail "polish rekeyed the tunnel with a different profile"; }
_POLISH_ONLY=0
rm -f ${WH_STATE_DIR}/warp-healer-awg-cands "$T/hist"
_g_unlock

# --- the probe config cache must not freeze an empty profile --------------------------------
load _load_probe_static
load _awg_dump_field
uci() { return 1; }
_PSC_IFACE=""
_load_probe_static zz "" && fail "the cache accepted a profile with no source at all"
[ -z "$_PSC_IFACE" ] || fail "the cache froze an empty profile for the whole pass"
D1="  s1: 5
  h1: 7"
_load_probe_static zz "$D1" || fail "the cache failed although the live dump has values"
[ "$_PSC_S1" = "5" ] || fail "s1 was not read from the dump (got '$_PSC_S1')"
[ "$_PSC_H1" = "7" ] || fail "h1 was not read from the dump (got '$_PSC_H1')"
[ "$_PSC_IFACE" = "zz" ] || fail "a complete profile was not cached"
# a second interface in the same pass must not inherit the first one's values
D2="  s1: 6"
_load_probe_static zz2 "$D2" || fail "the cache failed for a second interface"
[ "$_PSC_S1" = "6" ] || fail "the second interface reused the first cache"
# any awg_* value in UCI is authoritative: s1-s4/h1-h4 are optional, an empty dump is fine
uci() {
	case "$*" in
		*network.zz3.awg_jc*) echo 8 ;;
		*) : ;;
	esac
}
_load_probe_static zz3 "" || fail "UCI-only config was refused because s/h are absent"
[ "$_PSC_IFACE" = "zz3" ] || fail "UCI-only config was not cached"
_PSC_IFACE=""

# --- the lock: a stale lock and concurrent starters must yield exactly one owner -----------
# Each starter runs in its own process whose cmdline names the script, as the daemon's does:
# a shared $$ would make the PID-reuse check judge the live owner stale.
load _acquire_lock_once
load acquire_lock
LOCK_DIR="$T/locktest"
LOCK_MODE=""
DRY_RUN=0
DAEMON_MODE=0
cat > "$T/warp-healer-lockrig.sh" <<LOCK_EOF
LOCK_DIR="$T/locktest"
LOCK_MODE=""
DRY_RUN=0
DAEMON_MODE=0
$(extract _acquire_lock_once)
$(extract acquire_lock)
acquire_lock && { echo x >> "$T/owners"; sleep 1; }
LOCK_EOF
lock_round=0
while [ "$lock_round" -lt 10 ]; do
	lock_round=$((lock_round + 1))
	rm -rf "$LOCK_DIR" "${LOCK_DIR}.recover"
	: > "$T/owners"
	mkdir -p "$LOCK_DIR"
	echo 999999 > "$LOCK_DIR/pid"
	for lock_i in 1 2 3 4; do
		sh "$T/warp-healer-lockrig.sh" &
	done
	wait || true
	lock_n=$(wc -l < "$T/owners" 2>/dev/null | tr -d ' ')
	[ "$lock_n" = "1" ] || fail "round $lock_round: $lock_n lock owners instead of one"
done
rm -rf "$LOCK_DIR" "${LOCK_DIR}.recover"

# --- kill_children: the daemon runs with set -f, so a plain /proc glob would kill nobody ----
load kill_children
if [ -d /proc ]; then
	sleep 30 &
	kc_child=$!
	sleep 1
	set -f
	kill_children TERM $$
	set +f
	sleep 1
	kill -0 "$kc_child" 2>/dev/null && { kill -9 "$kc_child" 2>/dev/null; fail "kill_children missed a child while set -f was active"; }
	set -f
	kill -0 "$kc_child" 2>/dev/null && fail "kill_children left the child alive"
else
	echo "WARN: /proc is missing, the kill_children check was skipped" >&2
fi

# --- port candidates: primary by default, extended on fallback (ext=1) -------------------------
PRIMARY_PORTS="2408 500 1701 4500"
EXTENDED_PORTS="854 859 864 878 880"
load rand_u32
load pick_word
load pick_candidate_port
pk=0 pe=0 pseq=0
while [ "$pseq" -lt 20 ]; do
	pseq=$((pseq + 1))
	pk_ep=$(pick_candidate_port "$pseq")
	case " $PRIMARY_PORTS " in
		*" $pk_ep "*) : ;;
		*) pe=$((pe + 1)) ;;
	esac
done
[ "$pe" -eq 0 ] || fail "default pick_candidate_port picked an extended port $pe/20 times"
pseq=0
while [ "$pseq" -lt 20 ]; do
	pseq=$((pseq + 1))
	pk_ep=$(pick_candidate_port "$pseq" 1)
	case " $EXTENDED_PORTS " in
		*" $pk_ep "*) pk=$((pk + 1)) ;;
		*) : ;;
	esac
done
[ "$pk" -eq 20 ] || fail "fallback pick_candidate_port (ext=1) missed extended ports: $pk/20"

# --- watchdog: a hung pass must die, and it must not kill itself first ---------------------
# The real start_watchdog runs in its own process ($$ must be that process, as in the daemon);
# needs /proc for kill_children, so it runs on Linux (router, CI) and says so elsewhere.
if [ -d /proc ]; then
	cat > "$T/warp-healer-wd-child.sh" <<WATCHDOG_EOF
WATCHDOG_SECS=2
WATCHDOG_MARKER="$T/wd.pid"
LOG_FILE="$T/wd.log"
DRY_RUN=0
STOP_REQ=0
WATCHDOG_PID=""
$(extract kill_children)
$(extract start_watchdog)
# the daemon has a TERM trap, so a TERM sent while a foreground child runs is deferred until
# that child returns: only the KILL stage can end a child that ignores TERM. Without this trap
# the test would pass on the TERM stage alone and never exercise the escalation.
trap 'exit 143' TERM
start_watchdog
sh -c 'trap "" TERM; sleep 40'
WATCHDOG_EOF
	sh "$T/warp-healer-wd-child.sh" >/dev/null 2>&1 &
	wd_child=$!
	i=0
	while [ "$i" -lt 15 ]; do
		kill -0 "$wd_child" 2>/dev/null || break
		sleep 1
		i=$((i + 1))
	done
	if kill -0 "$wd_child" 2>/dev/null; then
		kill -9 "$wd_child" 2>/dev/null || true
		fail "the watchdog did not terminate a hung pass within 15 s"
	fi
	wait "$wd_child" 2>/dev/null || true
	[ -f "$T/wd.log" ] || fail "the watchdog never fired (no log line)"
	grep -q "watchdog: pass exceeded" "$T/wd.log" || fail "the watchdog log line is missing"

	# a marker that cannot be written (full /tmp) must not disable the watchdog
	cat > "$T/warp-healer-wd-nomarker.sh" <<WATCHDOG_EOF
WATCHDOG_SECS=2
WATCHDOG_MARKER="$T/no-such-dir/marker"
LOG_FILE="$T/wd2.log"
DRY_RUN=0
STOP_REQ=0
WATCHDOG_PID=""
$(extract kill_children)
$(extract start_watchdog)
trap 'exit 143' TERM
start_watchdog
sh -c 'trap "" TERM; sleep 40'
WATCHDOG_EOF
	sh "$T/warp-healer-wd-nomarker.sh" >/dev/null 2>&1 &
	wd_nm=$!
	i=0
	while [ "$i" -lt 15 ]; do
		kill -0 "$wd_nm" 2>/dev/null || break
		sleep 1
		i=$((i + 1))
	done
	if kill -0 "$wd_nm" 2>/dev/null; then
		kill -9 "$wd_nm" 2>/dev/null || true
		fail "the watchdog gave up when its marker could not be written"
	fi
	wait "$wd_nm" 2>/dev/null || true
	grep -q "watchdog: pass exceeded" "$T/wd2.log" 2>/dev/null || fail "no watchdog line without a marker"

	# after TERM fires, stop_watchdog must prevent the watchdog from escalating to KILL mid-cleanup
	cat > "$T/warp-healer-wd-cleanup.sh" <<WATCHDOG_EOF
WATCHDOG_SECS=1
WATCHDOG_MARKER="$T/wdc.pid"
LOG_FILE="$T/wdc.log"
DRY_RUN=0
STOP_REQ=0
WATCHDOG_PID=""
$(extract kill_children)
$(extract start_watchdog)
$(extract stop_watchdog)
cleanup_test() {
	stop_watchdog
	sleep 2
	: > "$T/wdc.cleaned"
	exit 143
}
trap 'cleanup_test' TERM
start_watchdog
while true; do sleep 1 2>/dev/null || true; done
WATCHDOG_EOF
	sh "$T/warp-healer-wd-cleanup.sh" >/dev/null 2>&1 &
	wd_cl=$!
	i=0
	while [ "$i" -lt 15 ]; do
		kill -0 "$wd_cl" 2>/dev/null || break
		sleep 1
		i=$((i + 1))
	done
	if kill -0 "$wd_cl" 2>/dev/null; then
		kill -9 "$wd_cl" 2>/dev/null || true
		fail "watchdog cleanup test hung"
	fi
	wait "$wd_cl" 2>/dev/null || true
	[ -f "$T/wdc.cleaned" ] || fail "watchdog killed parent mid-cleanup (sleep 10 escalation)"

	# a reused PID (kill -9 left the marker behind) must never receive this watchdog's signals;
	# the path must not contain "warp-healer" - the guard matches the daemon's own name
	FOREIGN="/tmp/wd-foreign.$$.sh"
	cat > "$FOREIGN" <<WATCHDOG_EOF
WATCHDOG_SECS=2
WATCHDOG_MARKER="$T/wd3.pid"
LOG_FILE="$T/wd3.log"
DRY_RUN=0
STOP_REQ=0
WATCHDOG_PID=""
$(extract kill_children)
$(extract start_watchdog)
trap 'exit 143' TERM
start_watchdog
sh -c 'trap "" TERM; sleep 8'
WATCHDOG_EOF
	sh "$FOREIGN" >/dev/null 2>&1 &
	wd3=$!
	sleep 5
	grep -q "watchdog:" "$T/wd3.log" 2>/dev/null && { kill -9 "$wd3" 2>/dev/null; fail "the watchdog acted for a foreign PID"; }
	kill -0 "$wd3" 2>/dev/null || { fail "the watchdog killed a pass it did not own"; }
	wait "$wd3" 2>/dev/null || true
	rm -f "$FOREIGN"
else
	echo "WARN: /proc is missing (not Linux), the watchdog check was skipped" >&2
fi

# --- install.sh: the checksum lookup accepts both "./name.apk" and "name.apk" -------------
INSTALL_SH="$(dirname "$0")/../install.sh"
if [ -f "$INSTALL_SH" ]; then
	SUM_AWK=$(sed -n "s/^SUM_AWK='//; s/'\(;.*\)\{0,1\}$//p" "$INSTALL_SH" | head -n 1)
	[ -n "$SUM_AWK" ] || fail "SUM_AWK not found in install.sh"
	SUM_DIR="$T/sums"
	mkdir -p "$SUM_DIR"
	: > "$SUM_DIR/warp-healer-1.0.2-r1-all.apk"
	printf "aaa  ./warp-healer-1.0.2-r1-all.apk\nbbb  luci-app-warp-healer-1.0.2-r1-all.apk\n" > "$SUM_DIR/SHA256SUMS"
	[ "$(awk -v n='warp-healer-1.0.2-r1-all.apk' "$SUM_AWK" "$SUM_DIR/SHA256SUMS")" = "aaa" ] || fail "lookup fails on a ./ prefixed name"
	[ "$(awk -v n='luci-app-warp-healer-1.0.2-r1-all.apk' "$SUM_AWK" "$SUM_DIR/SHA256SUMS")" = "bbb" ] || fail "lookup fails on a bare name"
else
	echo "WARN: install.sh not next to the tests, the checksum lookup check was skipped" >&2
fi

# --- target experiment budget: 5/10/15/30 minutes, first window included ---------------
load budget_window_secs
[ "$(budget_window_secs)" = "300" ] || fail "first budget window must be 5 min, got '$(budget_window_secs)'"
[ "$(budget_window_secs 0)" = "300" ] || fail "budget window 0 must be 300"
[ "$(budget_window_secs 1)" = "600" ] || fail "budget window 1 must be 600"
[ "$(budget_window_secs 2)" = "900" ] || fail "budget window 2 must be 900"
[ "$(budget_window_secs 9)" = "1800" ] || fail "budget window must cap at 1800"

# --- the running profile is what gets remembered (RT from UCI when the dump hides it) ---
load _awg_dump_field
load format_awg_tuple
load parse_awg_tuple
load normalize_awg_tuple
load read_live_awg_tuple
get_wg_proto() { echo amneziawg; }
awg() { printf 'interface: wan6\n  jc: 4\n  jmin: 50\n  jmax: 100\n  i1: <b 0x01>\n'; }
RT_UCI=""
uci() { case "$*" in *awg_random_trailers*) printf "%s" "$RT_UCI" ;; esac; }
[ "$(read_live_awg_tuple wan6)" = "4|50|100|<b 0x01>|||||0" ] || fail "live tuple without random-trailers: $(read_live_awg_tuple wan6)"
RT_UCI="1"
[ "$(read_live_awg_tuple wan6)" = "4|50|100|<b 0x01>|||||1" ] || fail "random-trailers from UCI ignored: $(read_live_awg_tuple wan6)"
awg() { printf 'interface: wan6\n  jc: 4\n  jmin: 50\n  jmax: 100\n  i1: <b 0x01>\n  random-trailers: on\n'; }
[ "$(read_live_awg_tuple wan6)" = "4|50|100|<b 0x01>|||||1" ] || fail "random-trailers from the dump ignored"
awg() { printf 'interface: wan6\n  jc: 4\n  jmin: 50\n  jmax: 100\n  i1: <b 0x01>\n  content padding addition: 16-128\n  random-trailers: on\n'; }
[ "$(read_live_awg_tuple wan6)" = "4|50|100|<b 0x01>|||||1|16-128" ] || fail "AWG 3.1 padding from dump ignored: $(read_live_awg_tuple wan6)"
[ "$(normalize_awg_tuple "4|50|100|<b 0x01>|||||1|16-128")" = "4|50|100|<b 0x01>|||||1|16-128" ] || fail "10-field AWG tuple normalize failed"
[ "$(normalize_awg_tuple "4|50|100|<b 0x01>|||||1|0")" = "4|50|100|<b 0x01>|||||1" ] || fail "zero padding must normalize to 9 fields"

# --- RFC 9001 QUIC I1 mask (Appendix A vectors) ------------------------------
# The mask builder emits raw bytes through printf "\xHH". dash prints the escape literally
# instead, so the KAT only means something where that works (busybox sh, bash, ash).
i1_ready=0
if command -v openssl >/dev/null 2>&1 && command -v hexdump >/dev/null 2>&1; then
	load _i1_h2b
	load _i1_b2h
	# one byte through the raw-byte printer and back: "ab" means it really printed 0xAB
	[ "$(_i1_h2b "ab" 2>/dev/null | _i1_b2h)" = "ab" ] && i1_ready=1
fi

if [ "$i1_ready" -eq 1 ]; then
	load _i1_h2b
	load _i1_b2h
	load _i1_hmac
	load _i1_qlabel
	load _i1_qvint
	load gen_i1_quic

	qsalt="38762cf7f55934b34d179ae6a4c80cadccbb7f0a"
	qdcid="8394c8f03e515708"
	qci=$(_i1_h2b "$qdcid" | _i1_hmac "$qsalt")
	[ "$qci" = "7db5df06e7a69e432496adedb00851923595221596ae2ae9fb8115c1e9ed0a44" ] || fail "RFC 9001 initial_secret differs: $qci"
	qclient=$(_i1_qlabel "$qci" "client in" 32)
	[ "$qclient" = "c00cf151ca5be075ed0ebfb5c80323c42d6b7db67881289af4008f1f6c357aea" ] || fail "RFC 9001 client_initial_secret differs: $qclient"

	mask=$(gen_i1_quic "www.apple.com") || fail "gen_i1_quic produced no mask"
	case "$mask" in *'www.apple.com'*) fail "mask must not leak the SNI in clear" ;; esac
	bytes=$(printf "%s" "$mask" | awk '{
		s = $0; total = 0
		while (match(s, /<b 0x[0-9a-f]+>|<r [0-9]+>/)) {
			t = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
			if (t ~ /^<b 0x/) { h = t; sub(/^<b 0x/, "", h); sub(/>$/, "", h); total += length(h) / 2 }
			else { n = t; gsub(/[^0-9]/, "", n); total += n }
		}
		printf "%d", total
	}')
	[ "$bytes" = "1200" ] || fail "QUIC Initial mask is ${bytes} bytes, expected 1200"
	load _i1_s2h
	load rand_u32
	load gen_i1_sip
	_RAND_SEQ=0
	sip_mask=$(gen_i1_sip "www.google.com") || fail "gen_i1_sip produced no mask"
	printf "%s" "$sip_mask" | grep -Eq '^(<(b 0x[0-9a-fA-F]+|r [0-9]+|rc [0-9]+|rd [0-9]+|c|t)>)+$' || fail "gen_i1_sip invalid mask syntax: $sip_mask"
	case "$sip_mask" in *"<rc 10>"*"<rc 8>"*"<rd 6>"*"<rc 16>"*"<rd 4>"*) ;; *) fail "gen_i1_sip missing expected dynamic tags" ;; esac
	echo "OK: endpoint, URL, JSON, pool, subnets, AWG tuples, IATA, speed cache, damping, canary, budget, live tuple, RFC 9001 I1"
else
	echo "WARN: openssl/hexdump missing or printf cannot emit raw bytes, RFC 9001 I1 checks were skipped" >&2
	echo "OK: endpoint, URL, JSON, pool, subnets, AWG tuples, IATA, speed cache, damping, canary, budget, live tuple (I1 skipped)"
fi

# --- hourly auto-switch cap, manual grace, and tail-drop burst parsing --------
load switch_stats_file_for
load count_auto_switches_hour
load hourly_switch_limit_reached
ZZHC="zzhcap.$$"
SWF=$(switch_stats_file_for "$ZZHC")
rm -f "$SWF"
NOW_S=$(date +%s)
printf "%s|search|1.1.1.1:2408\n%s|force-switch|1.1.1.2:2408\n%s|fallback|1.1.1.3:2408\n%s|search|1.1.1.4:2408\n%s|target|1.1.1.5:2408\n" \
	"$((NOW_S - 4000))" "$((NOW_S - 100))" "$((NOW_S - 200))" "$((NOW_S - 300))" "$((NOW_S - 50))" > "$SWF"
[ "$(count_auto_switches_hour "$ZZHC")" = "3" ] || fail "expected 3 auto switches in last hour, got $(count_auto_switches_hour "$ZZHC")"
MAX_SWITCHES_HOUR=3
hourly_switch_limit_reached "$ZZHC" || fail "hourly_switch_limit_reached should trigger at 3/3"
MAX_SWITCHES_HOUR=4
hourly_switch_limit_reached "$ZZHC" && fail "hourly_switch_limit_reached should not trigger at 3/4"
MAX_SWITCHES_HOUR=0
hourly_switch_limit_reached "$ZZHC" && fail "hourly_switch_limit_reached must disable at 0"
rm -f "$SWF"

load manual_grace_file_for
load mark_manual_grace
load manual_grace_remaining
load clear_manual_grace
DRY_RUN=0
MANUAL_GRACE_S=600
ZZMG="zzmgr.$$"
mark_manual_grace "$ZZMG"
rem_mg=$(manual_grace_remaining "$ZZMG") || fail "expected active manual grace"
[ "$rem_mg" -gt 550 ] || fail "expected ~600s remaining grace, got $rem_mg"
# load() defines clear_manual_grace at runtime; stub mock follows in process_section tests
# shellcheck disable=SC2218
clear_manual_grace "$ZZMG"
manual_grace_remaining "$ZZMG" >/dev/null && fail "clear_manual_grace did not clear"

load _ping_burst_parse
PING_BIN="mock_ping"
PING_MOCK=""
mock_ping() { printf "%s\n" "$PING_MOCK"; }
# Tail-drop suspect: seq=0,1 replied, seq=2,3 dropped (50% loss, tail_miss=2)
PING_MOCK="64 bytes from 1.1.1.1: seq=0 ttl=57 time=20.1 ms
64 bytes from 1.1.1.1: seq=1 ttl=57 time=21.2 ms
4 packets transmitted, 2 packets received, 50% packet loss
round-trip min/avg/max = 20.1/20.6/21.2 ms"
out_pb=$(_ping_burst_parse zzdev 1.1.1.1 -4) || fail "_ping_burst_parse failed on mock tail-drop"
[ "$out_pb" = "2|1|50|20|1" ] || fail "expected tail-drop suspect 2|1|50|20|1, got $out_pb"
# Clean burst: all 4 replied
PING_MOCK="64 bytes from 1.1.1.1: seq=0 ttl=57 time=20.1 ms
64 bytes from 1.1.1.1: seq=1 ttl=57 time=21.2 ms
64 bytes from 1.1.1.1: seq=2 ttl=57 time=22.0 ms
64 bytes from 1.1.1.1: seq=3 ttl=57 time=21.0 ms
4 packets transmitted, 4 packets received, 0% packet loss
round-trip min/avg/max = 20.1/21.1/22.0 ms"
out_pb=$(_ping_burst_parse zzdev 1.1.1.1 -4) || fail "_ping_burst_parse failed on clean mock"
[ "$out_pb" = "4|3|0|21|0" ] || fail "expected clean burst 4|3|0|21|0, got $out_pb"
unset -f mock_ping
PING_BIN="/bin/ping"

load _rt_tables_has
load find_free_probe_table
PROBE_TABLE_BASE=55600
PROBE_TABLE_MAX=55605
_rt_tables_has() { [ "$1" = "55600" ]; }
ip() {
	case "$*" in
		"-4 rule show") printf "50:\tfrom all oif other lookup 55601\n" ;;
		"-6 rule show") : ;;
		"-4 route show table 55602") printf "default dev other\n" ;;
		*) : ;;
	esac
}
t_alloc=$(find_free_probe_table) || fail "find_free_probe_table failed"
[ "$t_alloc" = "55603" ] || fail "expected first free probe table 55603, got $t_alloc"
unset -f ip

load run_parsed_check
load _dev_has_v4
load tcp_test_dev
load is_valid_ipv6
load url_host_is_ip
load url_host_of
log_warp_healer() { :; }
dns_forget_host() { :; }
CHECK_DELAY=1
MAX_HTTP_MS=3000
PROBE_IFACE=wh_probe
# fast ucode backend + module-probe fallback + curl fallback checks
load _tcp_has_ucode
_UCODE_TCP_OK=""
ucode() { return 1; }
# load() defines _tcp_has_ucode at runtime; static mock follows below
# shellcheck disable=SC2218
_tcp_has_ucode && fail "_tcp_has_ucode must fall back when socket module fails"
[ "$_UCODE_TCP_OK" = "1" ] || fail "_tcp_has_ucode must cache fallback state"
unset -f ucode
_UCODE_TCP_OK=""

_tcp_has_ucode() { return 0; }
_tcp_probe_ucode() { printf "12"; }
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" || fail "tcp: ucode open port must pass"
MAX_HTTP_MS=10
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" && fail "tcp: ucode slow connect must fail > MAX_HTTP_MS"
MAX_HTTP_MS=3000
_tcp_probe_ucode() { return 1; }
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" && fail "tcp: ucode failure must fail"
unset -f _tcp_probe_ucode

_tcp_has_ucode() { return 1; }
MOCK_TC="0.028"
curl() { printf "%s" "$MOCK_TC"; }
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" || fail "tcp: open port must pass"
MOCK_TC="0.000500"
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" || fail "tcp: sub-ms connect must pass (not truncate to 0)"
MOCK_TC="0.000000"
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" && fail "tcp: closed port must fail"
MOCK_TC="3.500"
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.50:443" && fail "tcp: slow connect must fail > MAX_HTTP_MS"
resolve_targets_for_url() { echo "example.com:443:1.2.3.4"; }
MOCK_TC="0.030"
run_parsed_check "$PROBE_IFACE" "tcp:example.com:443" || fail "tcp: domain target must pass"
run_parsed_check "$PROBE_IFACE" "tcp:149.154.175.100" || fail "tcp: default 443 port must pass"
load curl_test_dev
load curl_dev_probe
_HTTP_WARNED=0
_URL_SEEN="$T/http_upgrade_urls"
: > "$_URL_SEEN"
curl_dev_probe() { printf "%s\n" "$2" >> "$_URL_SEEN"; echo "204 0.050"; }
MAX_HTTP_MS=3000
run_parsed_check "$PROBE_IFACE" "http://cp.cloudflare.com/generate_204" || fail "legacy http:// check should upgrade to https://"
run_parsed_check "$PROBE_IFACE" "curl:http://example.com/test" || fail "curl:http:// check should upgrade to https://"
run_parsed_check "$PROBE_IFACE" "http://example.org:80/ping" || fail "http://:80 check should strip explicit :80"
run_parsed_check "$PROBE_IFACE" "http://localhost:80/x" || fail "http://localhost:80 check should strip explicit :80"
run_parsed_check "$PROBE_IFACE" "http://[2001:db8::1]:80/x" || fail "http://[v6]:80 check should strip explicit :80"
run_parsed_check "$PROBE_IFACE" "http://example.org/a?u=x:80/y" || fail "http:// query with :80/ must stay intact"
run_parsed_check "$PROBE_IFACE" "http://example.org?u=x:80/y" || fail "http:// ?query with :80/ must stay intact"
run_parsed_check "$PROBE_IFACE" "http://example.org:80?u=x/y" || fail "http://:80?query with / must strip :80 and keep query"
run_parsed_check "$PROBE_IFACE" "http://example.org:8080/x" || fail "http://:8080 check should preserve port"
grep -qxF "https://cp.cloudflare.com/generate_204" "$_URL_SEEN" || fail "http:// was not upgraded to https://: $(cat "$_URL_SEEN")"
grep -qxF "https://example.com/test" "$_URL_SEEN" || fail "curl:http:// was not upgraded to https://: $(cat "$_URL_SEEN")"
grep -qxF "https://example.org/ping" "$_URL_SEEN" || fail "http://:80 did not strip explicit port 80: $(cat "$_URL_SEEN")"
grep -qxF "https://localhost/x" "$_URL_SEEN" || fail "http://localhost:80 did not strip :80: $(cat "$_URL_SEEN")"
grep -qxF "https://[2001:db8::1]/x" "$_URL_SEEN" || fail "http://[v6]:80 did not strip :80: $(cat "$_URL_SEEN")"
grep -qxF "https://example.org/a?u=x:80/y" "$_URL_SEEN" || fail "query :80/ was corrupted: $(cat "$_URL_SEEN")"
grep -qxF "https://example.org?u=x:80/y" "$_URL_SEEN" || fail "?query :80/ was corrupted: $(cat "$_URL_SEEN")"
grep -qxF "https://example.org?u=x/y" "$_URL_SEEN" || fail "host:80?query/ was corrupted: $(cat "$_URL_SEEN")"
grep -qxF "https://example.org:8080/x" "$_URL_SEEN" || fail "non-80 port was dropped: $(cat "$_URL_SEEN")"
grep -q "^http://" "$_URL_SEEN" && fail "plaintext http:// URL was passed to curl: $(cat "$_URL_SEEN")"
rm -f "$_URL_SEEN"
unset -f curl _tcp_has_ucode resolve_targets_for_url log_warp_healer dns_forget_host curl_test_dev curl_dev_probe

# Dual-stack curl_dev_probe: IPv4 outage must not be masked by AAAA on IPv4-capable tunnels
load curl_dev_probe
_dev_has_v4() { return "${MOCK_HAS_V4:-0}"; }
resolve_targets_for_url() { printf "tg.example:443:149.154.167.99\ntg.example:443:2001:67c:4e8:f004::9\n"; }
dns_forget_host() { :; }
curl() {
	case "$*" in
		*149.154.167.99*) printf "000" ;;
		*2001:67c:4e8:f004::9*) printf "200 0.300" ;;
	esac
}
MOCK_HAS_V4=0
cdp_res=$(curl_dev_probe wg0 "https://tg.example/" "%{http_code} %{time_total}" 2 3 1)
[ "$cdp_res" = "000" ] || fail "curl_dev_probe masked broken IPv4 via AAAA: $cdp_res"
MOCK_HAS_V4=1
cdp_res=$(curl_dev_probe wg0 "https://tg.example/" "%{http_code} %{time_total}" 2 3 1)
[ "$cdp_res" = "200 0.300" ] || fail "curl_dev_probe failed IPv6-only fallback when tunnel has no IPv4: $cdp_res"
unset -f curl _dev_has_v4 resolve_targets_for_url dns_forget_host

load _awg_set_profile
load revert_soft_pendings
if [ -d /sys/class/net/lo ]; then
	_g_lock
	get_wg_tool() { printf "awg"; }
	awg_supports_i_tags() { return 0; }
	awg_supports_padding() { return 0; }
	awg_supports_random_trailers() { return 0; }
	log_warp_healer() { :; }
	: > "$T/rst_called"
	awg() { printf "%s" "$*" > "$T/rst_called"; return 0; }
	printf "4|40|70|<b 0x01>|||||1|16-128\n" > ${WH_STATE_DIR}/warp-healer-soft-pending.lo
	revert_soft_pendings
	_RST_CALLED=$(cat "$T/rst_called")
	case "$_RST_CALLED" in
		*"set lo "*content-padding-addition\ 16-128*"random-trailers on"*) ;;
		*) rm -f "$T/rst_called"; _g_unlock; fail "revert_soft_pendings failed 10-field parse: $_RST_CALLED" ;;
	esac
	awg_supports_i_tags() { return 1; }
	awg_supports_padding() { return 1; }
	awg_supports_random_trailers() { return 1; }
	: > "$T/rst_called"
	printf "6|150|600|<b 0x01>|||||1|16-128\n" > ${WH_STATE_DIR}/warp-healer-soft-pending.lo
	revert_soft_pendings
	_RST_CALLED=$(cat "$T/rst_called")
	case "$_RST_CALLED" in
		*" i1 "*|*"content-padding-addition"*|*"random-trailers"*)
			rm -f "$T/rst_called"; _g_unlock; fail "revert_soft_pendings leaked 1.5/3.x flags on AWG 1.0: $_RST_CALLED" ;;
		"set lo jc 6 jmin 150 jmax 600") ;;
		*) rm -f "$T/rst_called"; _g_unlock; fail "revert_soft_pendings AWG 1.0 mismatch: $_RST_CALLED" ;;
	esac
	rm -f "$T/rst_called"
	[ ! -f ${WH_STATE_DIR}/warp-healer-soft-pending.lo ] || { _g_unlock; fail "revert_soft_pendings did not remove marker"; }
	_g_unlock
	unset -f get_wg_tool awg_supports_i_tags awg_supports_padding awg_supports_random_trailers log_warp_healer awg
fi

load has_pending_action_flags
_g_lock
rm -f ${WH_STATE_DIR}/warp-healer-trigger.zzact ${WH_STATE_DIR}/warp-healer-drop-queue.zzact
: > ${WH_STATE_DIR}/warp-healer-drop-queue.zzact
has_pending_action_flags && { _g_unlock; fail "drop-queue must not trigger has_pending_action_flags"; }
: > ${WH_STATE_DIR}/warp-healer-trigger.zzact
has_pending_action_flags || { _g_unlock; fail "has_pending_action_flags missed trigger flag"; }
case "$-" in *f*) ;; *) _g_unlock; fail "has_pending_action_flags cleared set -f" ;; esac
rm -f ${WH_STATE_DIR}/warp-healer-trigger.zzact ${WH_STATE_DIR}/warp-healer-drop-queue.zzact
_g_unlock

# --- process_section stubbed integration flows -------------------------------
load is_safe_name
load _setup_search_probe
load _apply_and_verify_candidate
load _fb_pool_add
load _fb_pool_remove
load _select_best_of_worst
load process_section

_g_lock
_ps_if="zzps$$"
_ps_cleanup_files() {
	rm -f \
		"${WH_STATE_DIR}/warp-healer-awg-fail-${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-awg-cooldown-${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-search-backoff-${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-target-budget-${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-upgrace.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-iface.${_ps_if}.json" \
		"${WH_STATE_DIR}/warp-healer-trigger.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-force-switch.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-force-switch.__ALL__" \
		"${WH_STATE_DIR}/warp-healer-force-switch-node.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-force-switch-node.__ALL__" \
		"${WH_STATE_DIR}/warp-healer-force-autotune.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-force-autotune.__ALL__" \
		"${WH_STATE_DIR}/warp-healer-restore-awg.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-polish.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-use-endpoint.${_ps_if}" \
		"${WH_STATE_DIR}/warp-healer-drop-queue.${_ps_if}"
}
_ps_reset_state() {
	_ps_cleanup_files
	_PROCESSED_IFACES=""
	DRY_RUN=0
	STOP_REQ=0
	_PASS_NUM=1
	_PASS_HAS_ALL_TR=0
	_PASS_HAS_ALL_ACT=0
	_PASS_ACTION_LIST=""
	IFACE_UP_GRACE_S=0
	MAX_SWITCHES_HOUR=3
	_SPEED_FAILED=0
	_LAST_SPEED_KBPS=""
	_CHK_LAST_FAIL=""
	_TARGET_NO_HS=0
	_TARGET_NO_WORK=0
	_PROBE_ERR=""
	_PS_STATE=""
	_PS_MSG=""
	_PS_SAVED=0
	_PS_VERIFIED=0
	_PS_SEARCHED=0
	_PS_TARGET_REC=0
}

stop_watchdog() { :; }
start_watchdog() { :; }
_setup_live_probe_rule() { :; }
_cleanup_live_probe_rule() { :; }
config_get() {
	case "$3" in
		iface) eval "$1=\"\$_ps_if\"" ;;
		node_mode) eval "$1=\"disabled\"" ;;
		awg_autotune) eval "$1=\"0\"" ;;
		*) eval "$1=\"\${4:-}\"" ;;
	esac
}
config_list_foreach() { :; }
get_wg_section() { echo "$_ps_if"; }
get_wg_proto() { echo "amneziawg"; }
get_wg_tool() { echo "awg"; }
resolve_dev() { echo "$_ps_if"; }
section_has_checks() { return 0; }
awg() { printf 'peerX\t1.2.3.4:2408\n'; }
drain_drop_queue() { :; }
refresh_status_pool_json() { :; }
clear_manual_grace() { :; }
should_run_periodic_speed() { return 1; }
ping_metrics_dev() { echo "15|0"; }
get_cached_speed_for_iface() { echo "25000"; }
speed_or_cached() { echo "25000"; }
speed_floor_for_check() { echo ""; }
log_warp_healer() { :; }
node_status() { return 0; }
normalize_nodes() { echo ""; }
save_good_endpoint() { _PS_SAVED=$((_PS_SAVED + 1)); }
mark_verified() { _PS_VERIFIED=$((_PS_VERIFIED + 1)); }
write_status() { _PS_STATE="$2"; _PS_MSG="$7"; }
sleep_interruptible() { return 0; }
restore_verified() { return 1; }
target_recovery() { _PS_TARGET_REC=$((_PS_TARGET_REC + 1)); return 1; }
cleanup_probe_iface() { :; }
setup_probe_iface() { _PS_SEARCHED=$((_PS_SEARCHED + 1)); return 1; }

# 1) Healthy path -> status ok, saved + verified, no search
_ps_reset_state
check_iface_strict() { return 0; }
get_trace_colo() { echo "HEL"; }
try_rebind_udp_port() { return 1; }
hourly_switch_limit_reached() { return 1; }
manual_grace_remaining() { echo "0"; }
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "process_section healthy path returned error"; }
[ "$_PS_STATE" = "ok" ] && [ "$_PS_SAVED" -eq 1 ] && [ "$_PS_VERIFIED" -eq 1 ] && [ "$_PS_SEARCHED" -eq 0 ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section healthy path wrong outcome: state=$_PS_STATE saved=$_PS_SAVED verified=$_PS_VERIFIED searched=$_PS_SEARCHED"
}

# 2) Dead transport -> UDP rebind recovery clears fail/backoff and skips search
_ps_reset_state
: > "${WH_STATE_DIR}/warp-healer-awg-fail-${_ps_if}"
check_iface_strict() { return 1; }
get_trace_colo() { return 1; }
try_rebind_udp_port() { _PS_STATE="ok"; _PS_MSG="Recovered via UDP port rebind"; return 0; }
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "process_section rebind recovery returned error"; }
[ "$_PS_STATE" = "ok" ] && [ "$_PS_SEARCHED" -eq 0 ] && [ ! -f "${WH_STATE_DIR}/warp-healer-awg-fail-${_ps_if}" ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section rebind recovery wrong outcome: state=$_PS_STATE searched=$_PS_SEARCHED"
}

# 3) Dead transport ignores hourly_switch_limit_reached and still enters search
_ps_reset_state
check_iface_strict() { return 1; }
get_trace_colo() { return 1; }
try_rebind_udp_port() { return 1; }
hourly_switch_limit_reached() { return 0; }
ps_rc=0
process_section "cfg0" || ps_rc=$?
[ "$ps_rc" -ne 0 ] && [ "$_PS_SEARCHED" -eq 1 ] && [ "$_PS_STATE" = "error" ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section dead transport blocked by hourly limit: rc=$ps_rc searched=$_PS_SEARCHED state=$_PS_STATE"
}

# 3b) Dead transport ignores active manual_grace and still enters search
_ps_reset_state
check_iface_strict() { return 1; }
get_trace_colo() { return 1; }
try_rebind_udp_port() { return 1; }
manual_grace_remaining() { echo "600"; }
hourly_switch_limit_reached() { return 1; }
ps_rc=0
process_section "cfg0" || ps_rc=$?
[ "$ps_rc" -ne 0 ] && [ "$_PS_SEARCHED" -eq 1 ] && [ "$_PS_STATE" = "error" ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section dead transport blocked by manual grace: rc=$ps_rc searched=$_PS_SEARCHED state=$_PS_STATE"
}

# 4) Target failure with active manual_grace keeps tunnel in fallback without target_recovery or search
_ps_reset_state
_CHK_LAST_FAIL="ntc.party"
check_iface_strict() { return 1; }
get_trace_colo() { echo "HEL"; }
manual_grace_remaining() { echo "600"; }
hourly_switch_limit_reached() { return 1; }
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "process_section manual grace returned error"; }
[ "$_PS_STATE" = "fallback" ] && [ "$_PS_TARGET_REC" -eq 0 ] && [ "$_PS_SEARCHED" -eq 0 ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section manual grace wrong outcome: state=$_PS_STATE target_rec=$_PS_TARGET_REC searched=$_PS_SEARCHED"
}
case "$_PS_MSG" in *"Manual selection grace active"*) ;; *) _ps_cleanup_files; _g_unlock; fail "manual grace message wrong: $_PS_MSG" ;; esac

# 5) Target failure without grace -> target_recovery attempted, then fallback kept
_ps_reset_state
_CHK_LAST_FAIL="ntc.party"
check_iface_strict() { return 1; }
get_trace_colo() { echo "HEL"; }
manual_grace_remaining() { echo "0"; }
hourly_switch_limit_reached() { return 1; }
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "process_section fallback path returned error"; }
[ "$_PS_STATE" = "fallback" ] && [ "$_PS_TARGET_REC" -eq 1 ] && [ "$_PS_SEARCHED" -eq 0 ] || {
	_ps_cleanup_files; _g_unlock
	fail "process_section fallback wrong outcome: state=$_PS_STATE target_rec=$_PS_TARGET_REC searched=$_PS_SEARCHED"
}
case "$_PS_MSG" in *"Checks fail on this path; tunnel kept"*) ;; *) _ps_cleanup_files; _g_unlock; fail "fallback message wrong: $_PS_MSG" ;; esac

# 6) switch-node with single-node include keeps current node without searching
_ps_reset_state
: > "${WH_STATE_DIR}/warp-healer-force-switch-node.${_ps_if}"
_ps_nm="include"
_ps_nodes="HEL"
config_get() {
	case "$3" in
		iface) eval "$1=\"\$_ps_if\"" ;;
		node_mode) eval "$1=\"\$_ps_nm\"" ;;
		awg_autotune) eval "$1=\"0\"" ;;
		*) eval "$1=\"\${4:-}\"" ;;
	esac
}
config_list_foreach() {
	if [ "$2" = "nodes" ]; then
		_collect_node "$_ps_nodes"
	fi
}
get_trace_colo() { echo "HEL"; }
check_iface_strict() { return 0; }
load _collect_node
load normalize_nodes
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "process_section single-node switch-node returned error"; }
[ "$_PS_STATE" = "ok" ] && [ "$_PS_SEARCHED" -eq 0 ] || {
	_ps_cleanup_files; _g_unlock
	fail "single-node switch-node wrong outcome: state=$_PS_STATE searched=$_PS_SEARCHED"
}
case "$_PS_MSG" in *"No other node found; kept current"*) ;; *) _ps_cleanup_files; _g_unlock; fail "single-node switch-node message wrong: $_ps_MSG" ;; esac

# 7) Smart startup grace: skips immediately when handshake > 0, waits in starting when handshake = 0
_ps_reset_state
IFACE_UP_GRACE_S=60
iface_uptime_s() { echo "5"; }
awg() {
	if [ "${3:-}" = "latest-handshakes" ]; then printf 'peerX\t1700000000\n'; else printf 'peerX\t1.2.3.4:2408\n'; fi
}
check_iface_strict() { return 0; }
get_trace_colo() { echo "HEL"; }
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "smart startup with live hs failed"; }
[ "$_PS_STATE" = "ok" ] || { _ps_cleanup_files; _g_unlock; fail "smart startup skipped check despite live handshake: $_PS_STATE"; }
_ps_reset_state
IFACE_UP_GRACE_S=60
awg() {
	if [ "${3:-}" = "latest-handshakes" ]; then printf 'peerX\t0\n'; else printf 'peerX\t1.2.3.4:2408\n'; fi
}
process_section "cfg0" || { _ps_cleanup_files; _g_unlock; fail "smart startup with zero hs failed"; }
[ "$_PS_STATE" = "starting" ] || { _ps_cleanup_files; _g_unlock; fail "smart startup did not enter starting when hs=0: $_PS_STATE"; }
unset -f iface_uptime_s

_ps_cleanup_files
unset -f _ps_cleanup_files _ps_reset_state stop_watchdog start_watchdog config_get config_list_foreach \
	get_wg_section get_wg_proto get_wg_tool resolve_dev section_has_checks awg drain_drop_queue \
	refresh_status_pool_json clear_manual_grace should_run_periodic_speed ping_metrics_dev \
	get_cached_speed_for_iface speed_or_cached speed_floor_for_check log_warp_healer node_status \
	normalize_nodes save_good_endpoint mark_verified write_status sleep_interruptible restore_verified \
	target_recovery cleanup_probe_iface setup_probe_iface _setup_search_probe _apply_and_verify_candidate _fb_pool_add _fb_pool_remove _select_best_of_worst check_iface_strict get_trace_colo \
	try_rebind_udp_port hourly_switch_limit_reached manual_grace_remaining _collect_node normalize_nodes
stop_watchdog() { :; }
start_watchdog() { :; }
network_has_pending_changes() { return 1; }
_save_awg_uci_state() { :; }
save_good_endpoint() { :; }
mark_verified() { :; }
resolve_dev() { printf "%s" "$1"; }
check_iface_strict() { return 0; }
_g_unlock

# --- rpcd plugin (POSIX sh, no ucode required for OpenWrt 21.02+) ------------
RPCD_BIN="$(dirname "$0")/../rootfs/usr/libexec/rpcd/warp-healer"
if [ -f "$RPCD_BIN" ]; then
	_rpcd_t="$T/rpcd"
	mkdir -p "$_rpcd_t/bin"
	if ! command -v jsonfilter >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
		cat > "$_rpcd_t/bin/jsonfilter" <<'JEOF'
#!/bin/sh
exec python3 -c '
import json, sys
args = sys.argv[1:]
inp, expr = None, None
i = 0
while i < len(args):
    if args[i] == "-i" and i + 1 < len(args): inp = args[i+1]; i += 2
    elif args[i] == "-e" and i + 1 < len(args): expr = args[i+1]; i += 2
    else: i += 1
raw = open(inp).read() if inp else sys.stdin.read()
obj = json.loads(raw)
if not isinstance(obj, dict): sys.exit(1)
if expr == "@.interfaces":
    if "interfaces" not in obj: sys.exit(1)
    print(json.dumps(obj["interfaces"]))
elif expr and expr.startswith("@."):
    k = expr[2:]
    if k not in obj or obj[k] is None: sys.exit(1)
    print(obj[k])
else:
    sys.exit(1)
' "$@"
JEOF
		chmod +x "$_rpcd_t/bin/jsonfilter"
	fi
	cat > "$_rpcd_t/mock_bin" <<'BEOF'
#!/bin/sh
case "${1:-}" in
	--status) printf '{"version":"1.1.3","interfaces":[]}\n' ;;
	--diag) printf 'line "quoted" \\ backslash\tand\ttab\nline2\n' ;;
	--use-endpoint|--drop-endpoint) printf '%s|%s|%s\n' "$1" "$2" "$3" > "${WH_RPCD_ACT_LOG}" ;;
	--trigger|--force-switch|--force-switch-node|--force-autotune|--restore-awg|--clear-log)
		printf '%s|%s\n' "$1" "${2:-}" > "${WH_RPCD_ACT_LOG}" ;;
	*) exit 2 ;;
esac
BEOF
	cat > "$_rpcd_t/mock_uci" <<'UEOF'
#!/bin/sh
printf "network.wan6=interface\n"
printf "network.wan6.proto='amneziawg'\n"
printf "network.wan=interface\n"
printf "network.wan.proto='dhcp'\n"
printf "network.wg0.proto='wireguard'\n"
printf "network.wan6.proto='amneziawg'\n"
printf "network.bad/if.proto='wireguard'\n"
UEOF
	chmod +x "$_rpcd_t/mock_bin" "$_rpcd_t/mock_uci"
	printf '{"version":"1.1.3","interfaces":[{"iface":"wan6"}]}\n' > "$_rpcd_t/status.json"
	printf 'hello "world" \\ test\nsecond\tline\n' > "$_rpcd_t/log.txt"
	printf 'ctrl:\001\007end\r\n' >> "$_rpcd_t/log.txt"

	if command -v jsonfilter >/dev/null 2>&1 || [ -x "$_rpcd_t/bin/jsonfilter" ]; then
		_rpcd_out=$(PATH="$_rpcd_t/bin:$PATH" WH_RPCD_BIN="$_rpcd_t/mock_bin" \
			WH_RPCD_STATUS="$_rpcd_t/status.json" WH_RPCD_LOG="$_rpcd_t/log.txt" \
			WH_RPCD_UCI="$_rpcd_t/mock_uci" WH_RPCD_ACT_LOG="$_rpcd_t/act.log" \
			sh -c '
				set -e
				r_list=$(sh "$1" list)
				case "$r_list" in *"\"ifaces\":{}"*"\"action\":{"*) ;; *) exit 10 ;; esac
				r_st=$(sh "$1" call status)
				case "$r_st" in *"\"wan6\""*) ;; *) exit 11 ;; esac
				r_log=$(sh "$1" call log)
				case "$r_log" in *"\"log\":\"hello \\\"world\\\" \\\\ test\\nsecond\\tline\\nctrl:end\\r\""*) ;; *) exit 12 ;; esac
				r_diag=$(sh "$1" call diag)
				case "$r_diag" in *"\"report\":\"line \\\"quoted\\\" \\\\ backslash\\tand\\ttab\\nline2\""*) ;; *) exit 13 ;; esac
				r_if=$(sh "$1" call ifaces)
				[ "$r_if" = "{\"interfaces\":[{\"iface\":\"wan6\",\"proto\":\"amneziawg\"},{\"iface\":\"wg0\",\"proto\":\"wireguard\"}]}" ] || exit 14
				r_bad=$(printf "{\"op\":\"trigger\",\"iface\":\"../bad\"}" | sh "$1" call action)
				case "$r_bad" in *"\"invalid iface\""*) ;; *) exit 15 ;; esac
				r_bad_ep=$(printf "{\"op\":\"use-endpoint\",\"iface\":\"wan6\",\"endpoint\":\"1.2.3.4;rm\"}" | sh "$1" call action)
				case "$r_bad_ep" in *"\"invalid arguments\""*) ;; *) exit 16 ;; esac
				r_ok=$(printf "{\"op\":\"use-endpoint\",\"iface\":\"wan6\",\"endpoint\":\"[2a06:98c0:3600::1]:2408\"}" | sh "$1" call action)
				[ "$r_ok" = "{\"ok\":true,\"code\":0}" ] || exit 17
				[ "$(cat "$WH_RPCD_ACT_LOG")" = "--use-endpoint|wan6|[2a06:98c0:3600::1]:2408" ] || exit 18
			' _ "$RPCD_BIN") || fail "rpcd POSIX plugin check failed ($?)"
	fi
fi

# --- AWG 1.0 / 1.5 / 2.0 / 3.0 / 3.1 capability matrix & autotune / opkg install --------
load _awg_help_has
load awg_supports_i_tags
load awg_supports_padding
load awg_supports_random_trailers
load _awg_kmod_version
load awg_has_cps_realloc_bug
load awg_has_dyn_cps
load _iface_has_dyn_cps
load _probe_awg_unsafe_reuse
load _probe_clear_peer
load _awg_set_profile

_reset_awg_caps() {
	_AWG_HELP_TEXT=""
	_AWG_HAS_ITAGS=""
	_AWG_HAS_PADDING=""
	_AWG_HAS_RT=""
	_AWG_CPS_BUG_FOUND=""
}

# AWG 1.0: jc/jmin/jmax/s1/s2/h1..h4 only
awg() {
	echo "Usage: awg set <interface> [listen-port <port>] [fwmark <mark>] [private-key <file path>] [jc <junk_count>] [jmin <min_value>] [jmax <max_value>] [s1 <init_junk>] [s2 <resp_junk>] [h1 <init_header>] [h2 <resp_header>] [h3 <cookie_header>] [h4 <transp_header>]"
}
_reset_awg_caps
awg_supports_i_tags && fail "AWG 1.0 must not report i1..i5 support"
awg_supports_padding && fail "AWG 1.0 must not report padding support"
awg_supports_random_trailers && fail "AWG 1.0 must not report random-trailers support"
_awg_help_has '(^|[^[:alnum:]_-])s3([^[:alnum:]_-]|$)' && fail "AWG 1.0 must not report s3 support"

_SET_LOG_F="$T/awg_set.log"
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo "Usage: awg set <interface> [jc <junk>] [jmin <min>] [jmax <max>] [s1 <v>] [s2 <v>] [h1 <v>] [h2 <v>] [h3 <v>] [h4 <v>]"
		return 0
	fi
	printf "%s\n" "$*" > "$_SET_LOG_F"
}
: > "$_SET_LOG_F"
_awg_set_profile wg0 6 150 600 "<b 0x01>" "<r 8>" "" "" "" 1 "16-128"
_SET_LOG=$(cat "$_SET_LOG_F")
case "$_SET_LOG" in
	*" i1 "*|*"content-padding-addition"*|*"random-trailers"*) fail "AWG 1.0 received unsupported flags: $_SET_LOG" ;;
	"set wg0 jc 6 jmin 150 jmax 600") ;;
	*) fail "AWG 1.0 set mismatch: $_SET_LOG" ;;
esac

# AWG 1.5 / 2.0: adds s3/s4 and i1..i5, still no padding or random-trailers
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [s1 <v>] [s2 <v>] [s3 <v>] [s4 <v>] [h1 <v>] [h2 <v>] [h3 <v>] [h4 <v>] [i1 "<t>"] [i2 "<t>"] [i3 "<t>"] [i4 "<t>"] [i5 "<t>"]'
		return 0
	fi
	printf "%s\n" "$*" > "$_SET_LOG_F"
}
_reset_awg_caps
awg_supports_i_tags || fail "AWG 2.0 must report i1..i5 support"
awg_supports_padding && fail "AWG 2.0 must not report padding support"
awg_supports_random_trailers && fail "AWG 2.0 must not report random-trailers support"
_awg_help_has '(^|[^[:alnum:]_-])s3([^[:alnum:]_-]|$)' || fail "AWG 2.0 must report s3 support"
: > "$_SET_LOG_F"
_awg_set_profile wg0 5 60 220 "<b 0x01>" "" "" "" "" 1 "16-128"
_SET_LOG=$(cat "$_SET_LOG_F")
case "$_SET_LOG" in
	*"content-padding-addition"*|*"random-trailers"*) fail "AWG 2.0 received 3.x flags: $_SET_LOG" ;;
	*"set wg0 jc 5 jmin 60 jmax 220 i1 <b 0x01>"*) ;;
	*) fail "AWG 2.0 set mismatch: $_SET_LOG" ;;
esac

# AWG 3.0: adds content-padding-addition & rekey_timeout typo in Usage, still NO random-trailers
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [s3 <v>] [s4 <v>] [i1 "<t>"] [header-protection-key "<k>"] [content-padding-addition "<r>"] [rekey-after-time "<r>"] [rekey_timeout "<r>"]'
		return 0
	fi
	printf "%s\n" "$*" > "$_SET_LOG_F"
}
_reset_awg_caps
awg_supports_i_tags || fail "AWG 3.0 must report i1..i5 support"
awg_supports_padding || fail "AWG 3.0 must report padding support"
awg_supports_random_trailers && fail "AWG 3.0 must not report random-trailers support"
_awg_help_has 'rekey[-_]after[-_]time' || fail "AWG 3.0 must detect timer options"
: > "$_SET_LOG_F"
_awg_set_profile wg0 4 40 70 "<b 0x01>" "" "" "" "" 1 "16-128"
_SET_LOG=$(cat "$_SET_LOG_F")
case "$_SET_LOG" in
	*"random-trailers"*) fail "AWG 3.0 received 3.1 random-trailers: $_SET_LOG" ;;
	*"content-padding-addition 16-128"*) ;;
	*) fail "AWG 3.0 set mismatch: $_SET_LOG" ;;
esac

# AWG 3.1: full support including random-trailers & disable-cookies
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [s3 <v>] [s4 <v>] [i1 "<t>"] [header-protection-key "<k>"] [content-padding-addition "<r>"] [rekey-after-time "<r>"] [random-trailers <on|off>] [disable-cookies <on|off>]'
		return 0
	fi
	printf "%s\n" "$*" > "$_SET_LOG_F"
}
_reset_awg_caps
awg_supports_i_tags || fail "AWG 3.1 must report i1..i5 support"
awg_supports_padding || fail "AWG 3.1 must report padding support"
awg_supports_random_trailers || fail "AWG 3.1 must report random-trailers support"
_awg_help_has 'disable-cookies' || fail "AWG 3.1 must report disable-cookies support"
: > "$_SET_LOG_F"
_awg_set_profile wg0 4 40 70 "<b 0x01>" "" "" "" "" 1 "16-128"
_SET_LOG=$(cat "$_SET_LOG_F")
case "$_SET_LOG" in
	*"content-padding-addition 16-128 random-trailers on"*) ;;
	*) fail "AWG 3.1 set mismatch: $_SET_LOG" ;;
esac
rm -f "$_SET_LOG_F"

# format_awg_desc respects installed AWG capabilities (no I1/Pad/RT leakage on 1.0)
load format_awg_desc
awg() {
	echo "Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [s1 <v>] [s2 <v>] [h1 <v>] [h2 <v>] [h3 <v>] [h4 <v>]"
}
_reset_awg_caps
[ "$(format_awg_desc 6 150 600 "<b 0x01>" "<r 8>" "1" "" "" "" "16-128")" = "Jc=6 J=150-600" ] || fail "AWG 1.0 format_awg_desc leaked extra fields"

awg() {
	echo 'Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [i1 "<t>"] [i2 "<t>"] [content-padding-addition "<r>"] [random-trailers <on|off>]'
}
_reset_awg_caps
[ "$(format_awg_desc 4 40 70 "<b 0x01>" "" "0" "" "" "" "16-128")" = "Jc=4 J=40-70 I1=8b Pad=16-128" ] || fail "AWG 3.1 format_awg_desc (RT=0) mismatch"
[ "$(format_awg_desc 4 40 70 "<b 0x01>" "" "1" "" "" "" "16-128")" = "Jc=4 J=40-70 I1=8b Pad=16-128 RT=1" ] || fail "AWG 3.1 format_awg_desc (RT=1) mismatch"

# write_status JSON "awg" field respects AWG version and hides unsupported/stale UCI keys
if [ -d /sys/class/net/lo ]; then
	load awg_backup_file
	load json_esc
	load format_endpoint
	load switch_stats_summary
	load init_iface_cache
	load cache_tmp_file_for
	load probes_file_for
	load pipe_file_to_json_array
	load rebuild_status_json
	load write_status
	_ws_old_status="$STATUS_FILE"
	STATUS_FILE="$T/ws_status.json"
	DRY_RUN=0
	_RUNTIME_ONLY=0
	wg_sec_cached() { _WG_SEC_CACHE_VAL=""; }
	get_wg_tool() { printf "awg"; }
	get_cached_speed_for_iface() { :; }
	get_speed_age_for_iface() { :; }
	switch_stats_summary() { printf "0|0|"; }
	init_iface_cache() { :; }
	cache_tmp_file_for() { echo "$T/ws_pool"; }
	probes_file_for() { echo "$T/ws_probes"; }
	pipe_file_to_json_array() { printf "[]"; }
	awg_backup_file() { echo "$T/ws_bak"; }
	_reset_awg_caps
	awg() {
		case "$*" in
			"set --help") echo "Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [s1 <v>] [s2 <v>] [h1 <v>] [h2 <v>]" ;;
			"show lo endpoints") : ;;
			"show lo latest-handshakes") : ;;
			"show lo") printf 'interface: lo\n  jc: 6\n  jmin: 150\n  jmax: 600\n' ;;
		esac
	}
	uci() {
		case "$*" in
			*awg_i1*) echo "<b 0x01>" ;;
			*awg_content_padding_addition*) echo "16-128" ;;
			*awg_random_trailers*) echo "1" ;;
		esac
	}
	write_status lo ok "1.2.3.4:2408" "HEL" "20" "" "All checks OK" "0"
	grep -q '"awg":"Jc=6 J=150-600"' "${WH_STATE_DIR}/warp-healer-iface.lo.json" || fail "AWG 1.0 write_status leaked I1/Pad/RT: $(cat "${WH_STATE_DIR}/warp-healer-iface.lo.json")"

	_reset_awg_caps
	awg() {
		case "$*" in
			"set --help") echo 'Usage: awg set <interface> [jc <v>] [i1 "<t>"] [content-padding-addition "<r>"] [random-trailers <on|off>]' ;;
			"show lo endpoints") : ;;
			"show lo latest-handshakes") : ;;
			"show lo") printf 'interface: lo\n  jc: 4\n  jmin: 40\n  jmax: 70\n  i1: <b 0x01>\n  content padding addition: 16-128\n  random-trailers: off\n' ;;
		esac
	}
	write_status lo ok "1.2.3.4:2408" "HEL" "20" "" "All checks OK" "0"
	grep -q '"awg":"Jc=4 J=40-70 I1=8b Pad=16-128"' "${WH_STATE_DIR}/warp-healer-iface.lo.json" || fail "AWG 3.1 write_status (RT=off) mismatch: $(cat "${WH_STATE_DIR}/warp-healer-iface.lo.json")"

	rm -f "${WH_STATE_DIR}/warp-healer-iface.lo.json" "$T/ws_status.json"
	STATUS_FILE="$_ws_old_status"
	unset -f wg_sec_cached get_wg_tool get_cached_speed_for_iface get_speed_age_for_iface \
		switch_stats_summary init_iface_cache cache_tmp_file_for probes_file_for \
		pipe_file_to_json_array awg_backup_file uci
fi

# Autotune candidate generation on AWG 1.0 must skip I1/CPS, padding and random-trailers
_reset_awg_caps
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo "Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [s1 <v>] [s2 <v>] [h1 <v>] [h2 <v>] [h3 <v>] [h4 <v>]"
		return 0
	fi
}
load run_awg_autotune
_AWG1_SEEN="$T/awg1_cands"
: > "$_AWG1_SEEN"
_probe_clear_peer() { :; }
_iface_has_dyn_cps() { return 1; }
setup_probe_iface() {
	printf "%s|%s|%s|%s|%s|%s\n" "$_OVR_JC" "$_OVR_JMIN" "$_OVR_JMAX" "$_OVR_I1" "$_OVR_RT" "$_OVR_PAD" >> "$_AWG1_SEEN"
	return 1
}
probe_endpoint_handshake() { return 1; }
check_iface_strict() { return 1; }
random_warp_ip() { echo "162.159.192.1"; }
pick_candidate_port() { echo "500"; }
cleanup_probe_iface() { :; }
backup_initial_awg_once() { :; }
write_status() { :; }
log_warp_healer() { :; }
init_awg_history() { :; }
awg_history_file() { echo "$T/empty_hist"; }
pick_test_endpoints() { echo "9.9.9.9:443"; }
uci() { return 1; }
_g_lock
STOP_REQ=0
_POLISH_ONLY=0
run_awg_autotune zz10 zzsect all disabled "" zzwg 0 "" && { _g_unlock; fail "expected autotune failure when all probes fail"; }
[ -s "$_AWG1_SEEN" ] || { _g_unlock; fail "AWG 1.0 autotune generated no candidates"; }
awk -F'|' '$4 != "" || $5 != "0" || $6 != "" { exit 1 }' "$_AWG1_SEEN" || { _g_unlock; fail "AWG 1.0 autotune leaked I1/RT/Pad: $(cat "$_AWG1_SEEN")"; }

# Autotune on AWG 3.1 must test dynamically generated Padding ranges and keep random-trailers off
_reset_awg_caps
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [i1 "<t>"] [content-padding-addition "<r>"] [random-trailers <on|off>]'
		return 0
	fi
}
: > "$_AWG1_SEEN"
run_awg_autotune zz31 zzsect all disabled "" zzwg 0 "" && { _g_unlock; fail "expected autotune failure on AWG 3.1"; }
[ -s "$_AWG1_SEEN" ] || { _g_unlock; fail "AWG 3.1 autotune generated no candidates"; }
awk -F'|' '$5 != "0" { exit 1 }' "$_AWG1_SEEN" || { _g_unlock; fail "AWG 3.1 autotune enabled random-trailers against WARP: $(cat "$_AWG1_SEEN")"; }
grep -Eq '\|[0-9]+-[0-9]+$' "$_AWG1_SEEN" || { _g_unlock; fail "AWG 3.1 autotune dropped generated Pad candidates: $(cat "$_AWG1_SEEN")"; }
[ "$(grep -Ec '\|[0-9]+-[0-9]+$' "$_AWG1_SEEN")" -ge 2 ] || { _g_unlock; fail "AWG 3.1 autotune should test multiple Pad candidates: $(cat "$_AWG1_SEEN")"; }

# Stage 2 must preserve Pad=10-20 instead of deleting content-padding-addition
load eval_awg_profile
awg_has_cps_realloc_bug() { return 1; }
awg_has_dyn_cps() { return 1; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { "$1" set "$PROBE_IFACE" peer "$PROBE_PEER_PUB" remove 2>/dev/null || true; }
load is_polish_acceptable
load apply_awg_params
load apply_awg_params_soft
load verify_live_after_switch
load save_awg_history
load soak_confirmed
uci() {
	case "$*" in
		*network.zz31p.awg_jc*) echo "6" ;;
		*network.zz31p.awg_jmin*) echo "40" ;;
		*network.zz31p.awg_jmax*) echo "120" ;;
		*network.zz31p.awg_i1*) echo "<b 0x01>" ;;
		*network.zz31p.awg_content_padding_addition*) echo "10-20" ;;
		*) return 1 ;;
	esac
}
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [i1 "<t>"] [content-padding-addition "<r>"]'
		return 0
	fi
}
resolve_dev() { echo "zz31p"; }
setup_probe_iface() { return 0; }
probe_endpoint_handshake() { return 0; }
check_iface_strict() { return 0; }
node_status() { return 0; }
sleep_interruptible() { return 0; }
soak_confirmed() { return 0; }
eval_awg_profile() {
	[ -n "${_OVR_PAD:-}" ] || return 1
	_EVAL_RTT_MS=30
	_EVAL_SPEED_KBPS=50000
	return 0
}
verify_live_after_switch() { return 0; }
get_trace_colo() { echo "HEL"; }
ping_metrics_dev() { echo "30|0"; }
speed_kbps_dev() { echo "50000"; }
save_awg_history() { printf "%s\n" "$2" > "$T/hist_pad"; }
apply_awg_params() { return 0; }
apply_awg_params_soft() { printf "%s\n" "${12:-}" > "$T/soft_pad"; return 0; }
_POLISH_ONLY=1
run_awg_autotune zz31p zzsect all disabled "" zzwg 1 "1.2.3.4:500" || { _g_unlock; fail "Stage 2 Pad preservation run failed"; }
grep -q '|10-20$' "$T/hist_pad" || { _g_unlock; fail "Stage 2 dropped Pad=10-20: $(cat "$T/hist_pad" 2>/dev/null || true)"; }
[ ! -f "$T/soft_pad" ] || [ "$(cat "$T/soft_pad")" = "10-20" ] || { _g_unlock; fail "Stage 2 soft-applied stripped Pad: $(cat "$T/soft_pad")"; }
rm -f "$T/hist_pad" "$T/soft_pad"
# Stage 2 compacts wide Pad=16-128 to 10-20 when acceptable, and falls back to 16-128 if compacting fails
uci() {
	case "$*" in
		*network.zz31w.awg_jc*) echo "6" ;;
		*network.zz31w.awg_jmin*) echo "40" ;;
		*network.zz31w.awg_jmax*) echo "120" ;;
		*network.zz31w.awg_i1*) echo "<b 0x01>" ;;
		*network.zz31w.awg_content_padding_addition*) echo "16-128" ;;
		*) return 1 ;;
	esac
}
run_awg_autotune zz31w zzsect all disabled "" zzwg 1 "1.2.3.4:500" || { _g_unlock; fail "Stage 2 Pad compaction run failed"; }
grep -q '|10-20$' "$T/hist_pad" || { _g_unlock; fail "Stage 2 did not compact wide Pad=16-128 to 10-20: $(cat "$T/hist_pad" 2>/dev/null || true)"; }
[ "$(cat "$T/soft_pad" 2>/dev/null || true)" = "10-20" ] || { _g_unlock; fail "Stage 2 soft-apply did not receive compacted Pad=10-20"; }
rm -f "$T/hist_pad" "$T/soft_pad"
eval_awg_profile() {
	[ "${_OVR_PAD:-}" = "16-128" ] || return 1
	_EVAL_RTT_MS=30
	_EVAL_SPEED_KBPS=50000
	return 0
}
run_awg_autotune zz31w zzsect all disabled "" zzwg 1 "1.2.3.4:500" || { _g_unlock; fail "Stage 2 Pad fallback run failed"; }
grep -q '|16-128$' "$T/hist_pad" || { _g_unlock; fail "Stage 2 failed to keep fallback Pad=16-128: $(cat "$T/hist_pad" 2>/dev/null || true)"; }
rm -f "$T/hist_pad" "$T/soft_pad"
_POLISH_ONLY=0
unset -f resolve_dev eval_awg_profile verify_live_after_switch get_trace_colo ping_metrics_dev speed_kbps_dev apply_awg_params apply_awg_params_soft node_status sleep_interruptible soak_confirmed

rm -f ${WH_STATE_DIR}/warp-healer-awg-cands "$_AWG1_SEEN" "$T/empty_hist"
_g_unlock
unset -f _reset_awg_caps awg setup_probe_iface probe_endpoint_handshake check_iface_strict random_warp_ip pick_candidate_port cleanup_probe_iface backup_initial_awg_once write_status log_warp_healer init_awg_history awg_history_file pick_test_endpoints uci
stop_watchdog() { :; }
start_watchdog() { :; }
network_has_pending_changes() { return 1; }
_save_awg_uci_state() { :; }
save_good_endpoint() { :; }
mark_verified() { :; }
resolve_dev() { printf "%s" "$1"; }
check_iface_strict() { return 0; }

# --- AWG 1.5 kernel jp_spec realloc guard: 1 awg set per wh_probe netdev + safe live switch ---
_AWG_HELP_TEXT="" _AWG_HAS_ITAGS="" _AWG_HAS_PADDING="" _AWG_HAS_RT="" _AWG_CPS_BUG_FOUND=""
load _awg_kmod_version
load awg_has_cps_realloc_bug
load awg_has_dyn_cps
load _iface_has_dyn_cps
load _probe_awg_unsafe_reuse
load _probe_clear_peer
load _probe_apply_cfg_and_peer
load setup_probe_iface
load probe_endpoint_handshake
load cleanup_probe_iface
load apply_endpoint_runtime
load apply_awg_params_soft
load try_rebind_udp_port
load backup_initial_awg_once
load read_uci_awg_tuple
load normalize_awg_tuple
load soft_wait_window
load format_endpoint
load split_endpoint
_PROBE_LOG="$T/awg15_probe.log"
: > "$_PROBE_LOG"
PROBE_IFACE="zz15_probe"
PROBE_TABLE=""
PROBE_TABLE_FILE="$T/zz15_probe.table"
PROBE_KEY_FILE="$T/zz15_probe.key"
PROBE_PEER_PUB="zzpeerpub"
PROBE_V4="172.16.0.2"
PROBE_V6=""
_AWG_DYN_SETS=0
_PROBE_CUR_IFACE=""
_PROBE_MODE="from_uci"
_PROBE_HAS_DYN_CPS=0
_PROBE_DEV_APPLIED=0
STOP_REQ=0
_NO_UCI_COMMIT=0
awg() {
	if [ "${2:-}" = "--help" ]; then
		echo 'Usage: awg set <interface> [jc <v>] [jmin <v>] [jmax <v>] [s1 <v>] [s2 <v>] [h1 <v>] [h2 <v>] [h3 <v>] [h4 <v>] [i1 "<t>"]'
		return 0
	fi
	if [ "${1:-}" = "show" ] && [ "${3:-}" = "latest-handshakes" ]; then
		printf "%s\t%s\n" "$PROBE_PEER_PUB" "1700000000"
		return 0
	fi
	if [ "${1:-}" = "show" ]; then
		echo "  i1: <b 0xc000000001><r 32>"
		return 0
	fi
	if [ "${1:-}" = "set" ] && [ "${2:-}" = "$PROBE_IFACE" ]; then
		printf "awg %s\n" "$*" >> "$_PROBE_LOG"
		return 0
	fi
	if [ "${1:-}" = "set" ] && [ "${2:-}" = "zz15live" ]; then
		fail "awg set must not mutate live AWG 1.5 iface with dynamic CPS: $*"
	fi
	return 0
}
ip() {
	printf "ip %s\n" "$*" >> "$_PROBE_LOG"
	return 0
}
sleep() { :; }
ping() { return 0; }
get_wg_proto() { echo "amneziawg"; }
get_wg_tool() { echo "awg"; }
resolve_mtu() { echo "1280"; }
resolve_dev() { echo "$1"; }
ensure_probe_account() { PROBE_PRIV="priv"; return 0; }
find_free_probe_table() { echo "55601"; }
dns_reset_dev() { :; }
log_warp_healer() { :; }
network_has_pending_changes() { return 0; }
_load_probe_static() {
	_PSC_FWMARK="0x200000"; _PSC_S1="0"; _PSC_S2="0"; _PSC_S3=""; _PSC_S4=""
	_PSC_H1="1"; _PSC_H2="2"; _PSC_H3="3"; _PSC_H4="4"; _PSC_PAD=""
	_PSC_HPK=""; _PSC_REKEY_AFTER=""; _PSC_REKEY_TO=""; _PSC_REJECT_AFTER=""
	_PSC_KA_TO=""; _PSC_MAX_HS=""; _PSC_DCOOKIES=""
	return 0
}
uci() {
	case "$*" in
		*"network.zz15live.awg_i1"*) echo "<b 0xc000000001><r 32>" ;;
		*"network.zz15live.awg_jc"*) echo "4" ;;
		*"network.zz15live.awg_jmin"*) echo "40" ;;
		*"network.zz15live.awg_jmax"*) echo "70" ;;
		*"zzwg.public_key"*) echo "$PROBE_PEER_PUB" ;;
		*) return 0 ;;
	esac
}
# P4: isolate tools-only fallback from real host kmod-amneziawg 3.x (e.g. OpenWrt 25.12 routers)
_awg_kmod_version() { return 1; }
awg_has_cps_realloc_bug || fail "AWG 1.5 must report awg_has_cps_realloc_bug=0"
# Boundary at 1.0.20260329 vs 1.0.20260329-2 / 1.0.20260611 / 3.x (jp_spec_setup fixed)
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=0
_awg_kmod_version() { echo "1.0.20251009"; }
awg_has_cps_realloc_bug || fail "kernel 1.0.20251009 must enable cps realloc guard regardless of tools"
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=0
_awg_kmod_version() { echo "1.0.20260329"; }
awg_has_cps_realloc_bug || fail "kernel 1.0.20260329 must enable cps realloc guard"
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=1
_awg_kmod_version() { echo "1.0.20260329-2"; }
awg_has_cps_realloc_bug && fail "kernel 1.0.20260329-2 is fixed and must disable cps realloc guard"
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=1
_awg_kmod_version() { echo "1.0.20260611"; }
awg_has_cps_realloc_bug && fail "kernel 1.0.20260611 is fixed and must disable cps realloc guard"
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=1
_awg_kmod_version() { echo "3.1.20260812"; }
awg_has_cps_realloc_bug && fail "kernel 3.1.20260812 must disable cps realloc guard even with older tools"
_AWG_CPS_BUG_FOUND="" _AWG_HAS_PADDING=""
# Keep stubbed _awg_kmod_version returning 1 for the AWG 1.5 probe lifecycle check below
_awg_kmod_version() { return 1; }
awg_has_dyn_cps "<b 0xc000000001><r 32>" || fail "awg_has_dyn_cps missed <r 32>"
awg_has_dyn_cps "<b 0xc000000001>" && fail "awg_has_dyn_cps misclassified static <b ...>"
_OVR_JC=4; _OVR_JMIN=40; _OVR_JMAX=70; _OVR_I1="<b 0xc000000001><r 32>"
_OVR_I2=""; _OVR_I3=""; _OVR_I4=""; _OVR_I5=""; _OVR_RT=0; _OVR_PAD=""
setup_probe_iface zz15live override 0 || fail "setup_probe_iface AWG 1.5 failed"
[ "$_PROBE_DEV_APPLIED" -eq 0 ] || fail "setup_probe_iface should defer awg set until probe_endpoint_handshake on AWG 1.5 dyn CPS"
[ "$(grep -c "^awg set $PROBE_IFACE " "$_PROBE_LOG" || true)" -eq 0 ] || fail "expected 0 awg set calls before first probe_endpoint_handshake"
probe_endpoint_handshake awg 162.159.192.10 2408 1 || fail "first probe_endpoint_handshake AWG 1.5 failed"
[ "$(grep -c "^awg set $PROBE_IFACE " "$_PROBE_LOG" || true)" -eq 1 ] || fail "expected 1 awg set call on first endpoint: $(cat "$_PROBE_LOG")"
grep -q "awg set $PROBE_IFACE .*i1 <b 0xc000000001><r 32> .*peer $PROBE_PEER_PUB .*endpoint 162.159.192.10:2408" "$_PROBE_LOG" || \
	fail "first probe_endpoint_handshake did not combine device + peer in one awg set: $(cat "$_PROBE_LOG")"
_probe_clear_peer awg
grep -q "peer $PROBE_PEER_PUB remove" "$_PROBE_LOG" && fail "_probe_clear_peer ran peer remove on AWG 1.5 dyn CPS"
probe_endpoint_handshake awg 162.159.192.11 500 1 || fail "second probe_endpoint_handshake AWG 1.5 failed"
[ "$(grep -c "^ip link add dev $PROBE_IFACE " "$_PROBE_LOG" || true)" -eq 2 ] || fail "second endpoint did not create fresh probe netdev: $(cat "$_PROBE_LOG")"
[ "$(grep -c "^awg set $PROBE_IFACE " "$_PROBE_LOG" || true)" -eq 2 ] || fail "second endpoint made wrong number of awg set calls: $(cat "$_PROBE_LOG")"
[ "$(grep -c "ip link del dev $PROBE_IFACE" "$_PROBE_LOG")" -ge 2 ] || fail "second endpoint did not tear down previous probe netdev"
cleanup_probe_iface
grep -q "ip link set dev $PROBE_IFACE down" "$_PROBE_LOG" || fail "cleanup_probe_iface did not bring probe link down before delete"

# Live interface checks for AWG 1.5 + <r>: soft apply refused, runtime endpoint/rebind skip `awg set` and cleanly bail when UCI pending
awg_applied_file() { echo "$T/zz15_applied"; }
awg_backup_file() { echo "$T/zz15_backup"; }
: > "$T/zz15_backup"
backup_initial_awg_once zz15live
[ -s "$T/zz15_backup" ] || fail "backup_initial_awg_once did not repair 0-byte backup"
printf "4|40|70|<b 0xc000000001><r 32>|||||0\n" > "$T/zz15_applied"
apply_awg_params_soft zz15live zzwg 4 40 70 "<b 0xc000000001><r 32>" "" "" "" "" 0 "" && fail "apply_awg_params_soft must refuse dyn CPS on AWG 1.5"
apply_endpoint_runtime zz15live zzwg 162.159.192.10 2408 && fail "apply_endpoint_runtime should refuse live awg set & bail when network UCI pending"
network_has_pending_changes() { return 1; }
ifdown() { printf "ifdown %s\n" "$*" >> "$_PROBE_LOG"; }
ifup() { printf "ifup %s\n" "$*" >> "$_PROBE_LOG"; return 0; }
sleep_interruptible() { return 0; }
apply_endpoint_runtime zz15live zzwg 162.159.192.10 2408 || fail "apply_endpoint_runtime via ifup failed"
grep -q "ifup zz15live" "$_PROBE_LOG" || fail "apply_endpoint_runtime did not fall back to ifup on AWG 1.5 dyn CPS"
_RLF="$T/zz15_rebind.ts"
rebind_cooldown_file() { echo "$_RLF"; }
ifup() { return 1; }
try_rebind_udp_port zz15live zzsect all awg zz15live && fail "try_rebind_udp_port should fail cleanly when ifup fails instead of awg set listen-port 0"

rm -f "$_PROBE_LOG" "$PROBE_TABLE_FILE" "$PROBE_KEY_FILE" "$T/zz15_applied" "$T/zz15_backup" "$_RLF"
unset -f awg ip sleep ping get_wg_proto get_wg_tool resolve_mtu resolve_dev ensure_probe_account find_free_probe_table dns_reset_dev log_warp_healer network_has_pending_changes _load_probe_static uci awg_applied_file awg_backup_file rebind_cooldown_file ifdown ifup sleep_interruptible
network_has_pending_changes() { return 1; }
unset -f _probe_apply_cfg_and_peer setup_probe_iface probe_endpoint_handshake cleanup_probe_iface apply_endpoint_runtime apply_awg_params_soft try_rebind_udp_port backup_initial_awg_once format_endpoint split_endpoint
PROBE_IFACE="wh_probe"

# Mocked opkg/.ipk flow check for install.sh (OpenWrt 21.02-24.10 compatibility)
INSTALL_SRC="$(dirname "$0")/../install.sh"
if [ -f "$INSTALL_SRC" ]; then
	_inst_t="$T/inst_opkg"
	mkdir -p "$_inst_t/bin" "$_inst_t/dl" "$_inst_t/opkg-lists" "$_inst_t/etc_init" "$_inst_t/cache"
	for p in warp-healer_1.1.4-1_all.ipk luci-app-warp-healer_1.1.4-1_all.ipk luci-i18n-warp-healer-ru_1.1.4-1_all.ipk; do
		printf "mock-%s\n" "$p" > "$_inst_t/dl/$p"
	done
	_bb_bin=$(command -v busybox 2>/dev/null || true)
	[ -x "$_bb_bin" ] || _bb_bin="/bin/busybox"
	for tool in sh awk sed grep sort head wc cut cat cp rm mkdir mktemp sha256sum printf ls tr; do
		tp=$(command -v "$tool" || true)
		case "$tp" in
			/*) ln -sf "$tp" "$_inst_t/bin/$tool" ;;
			*) [ -x "$_bb_bin" ] && ln -sf "$_bb_bin" "$_inst_t/bin/$tool" ;;
		esac
	done
	if [ ! -e "$_inst_t/bin/sha256sum" ] && command -v shasum >/dev/null 2>&1; then
		printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$_inst_t/bin/sha256sum"
		chmod +x "$_inst_t/bin/sha256sum"
	fi
	if [ -e "$_inst_t/bin/sha256sum" ]; then
		( cd "$_inst_t/dl" && "$_inst_t/bin/sha256sum" warp-healer_1.1.4-1_all.ipk luci-app-warp-healer_1.1.4-1_all.ipk luci-i18n-warp-healer-ru_1.1.4-1_all.ipk > SHA256SUMS )
	printf '%s\n' \
		'{"body":"ignore https://evil.example/fake_1.1.4-1_all.ipk","assets":[' \
		'{"browser_download_url":"https://github.com/WIN4ig/WARP-Healer/releases/download/v1.1.4/warp-healer_1.1.4-1_all.ipk"},' \
		'{"browser_download_url":"https://github.com/WIN4ig/WARP-Healer/releases/download/v1.1.4/luci-app-warp-healer_1.1.4-1_all.ipk"},' \
		'{"browser_download_url":"https://github.com/WIN4ig/WARP-Healer/releases/download/v1.1.4/luci-i18n-warp-healer-ru_1.1.4-1_all.ipk"}' \
		']}' > "$_inst_t/dl/release.json"
	cat > "$_inst_t/bin/curl" <<'CEOF'
#!/bin/sh
out="" wfmt="" url=""
while [ "$#" -gt 0 ]; do
	case "$1" in
		-o) out="$2"; shift 2 ;;
		-w) wfmt="$2"; shift 2 ;;
		-H) shift 2 ;;
		-*) shift ;;
		*) url="$1"; shift ;;
	esac
done
case "$url" in
	*/releases/latest) cat "${MOCK_DL}/release.json" ;;
	*/SHA256SUMS) cp "${MOCK_DL}/SHA256SUMS" "$out"; [ -n "$wfmt" ] && printf "200" ;;
	*.ipk) cp "${MOCK_DL}/${url##*/}" "$out" ;;
	*) exit 1 ;;
esac
CEOF
	cat > "$_inst_t/bin/opkg" <<'OEOF'
#!/bin/sh
echo "$*" >> "${MOCK_OPKG_LOG}"
case "${1:-}" in
	update)
		[ "${MOCK_OPKG_FAIL_UPDATE:-0}" = "1" ] && exit 4
		: > "${MOCK_OPKG_LISTS}/openwrt_base"
		exit 0
		;;
	install)
		[ "${MOCK_OPKG_FAIL_INSTALL:-0}" = "1" ] && exit 255
		: > "${MOCK_OPKG_LISTS}/.wh_installed"
		exit 0
		;;
	status)
		[ "${2:-}" = "warp-healer" ] && [ -f "${MOCK_OPKG_LISTS}/.wh_installed" ] && echo "Status: install ok installed"
		[ "${2:-}" = "luci-i18n-warp-healer-ru" ] && [ -f "${MOCK_OPKG_LISTS}/.ru_installed" ] && echo "Status: install ok installed"
		exit 0
		;;
	list-installed)
		if [ -f "${MOCK_OPKG_LISTS}/.installed_list" ]; then
			if [ -n "${2:-}" ]; then
				grep "^${2} - " "${MOCK_OPKG_LISTS}/.installed_list" || true
			else
				cat "${MOCK_OPKG_LISTS}/.installed_list"
			fi
		fi
		exit 0
		;;
esac
exit 0
OEOF
	cat > "$_inst_t/etc_init/rpcd" <<'REOF'
#!/bin/sh
exit 0
REOF
	cat > "$_inst_t/bin/ubus" <<'UBEOF'
#!/bin/sh
echo '{"warp-healer":{"instances":{"instance1":{"running":true}}}}'
UBEOF
	chmod +x "$_inst_t/bin/curl" "$_inst_t/bin/opkg" "$_inst_t/bin/ubus" "$_inst_t/etc_init/rpcd"
	sed -e "s#/var/opkg-lists#$_inst_t/opkg-lists#g" \
	    -e "s#/etc/init.d/rpcd#$_inst_t/etc_init/rpcd#g" \
	    -e "s#/tmp/luci-#$_inst_t/cache/luci-#g" \
	    "$INSTALL_SRC" > "$_inst_t/install_test.sh"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh opkg flow (default no-ru) failed"
	grep -q '^update$' "$_inst_t/opkg.log" || fail "install.sh did not run opkg update when opkg-lists was empty"
	grep -q '^install .*/warp-healer_1.1.4-1_all.ipk .*/luci-app-warp-healer_1.1.4-1_all.ipk$' "$_inst_t/opkg.log" || \
		fail "install.sh default mode should omit -ru package and --force-reinstall: $(cat "$_inst_t/opkg.log")"

	: > "$_inst_t/opkg.log"
	rm -f "$_inst_t/opkg-lists/.wh_installed"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		WARP_HEALER_RU=1 sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh opkg flow (WARP_HEALER_RU=1) failed"
	grep -q '^install .*/warp-healer_1.1.4-1_all.ipk .*/luci-app-warp-healer_1.1.4-1_all.ipk .*/luci-i18n-warp-healer-ru_1.1.4-1_all.ipk$' "$_inst_t/opkg.log" || \
		fail "install.sh wrong opkg install order with -ru: $(cat "$_inst_t/opkg.log")"

	: > "$_inst_t/opkg.log"
	rm -f "$_inst_t/opkg-lists/.wh_installed"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		WARP_HEALER_RU="$(printf '\033[I y\r')" sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh opkg flow (CR/CSI y) failed"
	grep -q 'luci-i18n-warp-healer-ru_1.1.4-1_all.ipk' "$_inst_t/opkg.log" || \
		fail "install.sh dropped -ru package on trimmed y: $(cat "$_inst_t/opkg.log")"

	: > "$_inst_t/opkg.log"
	rm -f "$_inst_t/opkg-lists/.wh_installed"
	: > "$_inst_t/opkg-lists/.ru_installed"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh opkg upgrade with existing -ru failed"
	grep -q 'luci-i18n-warp-healer-ru_1.1.4-1_all.ipk' "$_inst_t/opkg.log" || \
		fail "install.sh did not auto-upgrade existing -ru package: $(cat "$_inst_t/opkg.log")"
	rm -f "$_inst_t/opkg-lists/.ru_installed"

	# Skip up-to-date packages: only missing/outdated -ru package is downloaded & installed
	: > "$_inst_t/opkg.log"
	printf '%s\n' 'warp-healer - 1.1.4-1' 'luci-app-warp-healer - 1.1.4-1' 'luci-i18n-warp-healer-ru - 1.1.3-1' > "$_inst_t/opkg-lists/.installed_list"
	: > "$_inst_t/opkg-lists/.ru_installed"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh partial upgrade failed"
	grep -q '^install .*/luci-i18n-warp-healer-ru_1.1.4-1_all.ipk$' "$_inst_t/opkg.log" || \
		fail "install.sh did not skip already up-to-date packages: $(cat "$_inst_t/opkg.log")"

	# When all packages already match target version, opkg install must be skipped completely
	: > "$_inst_t/opkg.log"
	printf '%s\n' 'warp-healer - 1.1.4-1' 'luci-app-warp-healer - 1.1.4-1' 'luci-i18n-warp-healer-ru - 1.1.4-1' > "$_inst_t/opkg-lists/.installed_list"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh up-to-date no-op failed"
	grep -q '^install ' "$_inst_t/opkg.log" && fail "install.sh reinstalled already up-to-date packages: $(cat "$_inst_t/opkg.log")"

	# WARP_HEALER_FORCE=1 forces re-download and --force-reinstall
	: > "$_inst_t/opkg.log"
	PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		WARP_HEALER_FORCE=1 sh "$_inst_t/install_test.sh" </dev/null >/dev/null || fail "install.sh WARP_HEALER_FORCE=1 failed"
	grep -q '^install --force-reinstall .*/warp-healer_1.1.4-1_all.ipk' "$_inst_t/opkg.log" || \
		fail "install.sh WARP_HEALER_FORCE=1 did not force reinstall: $(cat "$_inst_t/opkg.log")"
	rm -f "$_inst_t/opkg-lists/.installed_list" "$_inst_t/opkg-lists/.ru_installed"

	: > "$_inst_t/opkg.log"
	rm -f "$_inst_t/opkg-lists/.wh_installed"
	if PATH="$_inst_t/bin" TMPDIR="$_inst_t" MOCK_DL="$_inst_t/dl" MOCK_OPKG_LOG="$_inst_t/opkg.log" MOCK_OPKG_LISTS="$_inst_t/opkg-lists" \
		MOCK_OPKG_FAIL_UPDATE=1 MOCK_OPKG_FAIL_INSTALL=1 sh "$_inst_t/install_test.sh" </dev/null >/dev/null 2>&1; then
		fail "install.sh exited 0 even when opkg update and opkg install failed"
	fi
	fi
fi

# --- dynamic AWG generation, escalated search probe, and smart switch-node ----
load _gen_dyn_i1_mask
load _gen_awg_tier_tuple
load _setup_search_probe
load _apply_and_verify_candidate
load _fb_pool_add
load _fb_pool_remove
load _select_best_of_worst
load eval_partial_checks_dev
load _eval_check_item
load parse_awg_tuple
load format_awg_tuple
load format_awg_desc
load rand_u32
load rand_hex_bytes
load pick_word
load nth_word
load shuffle_words
load split_endpoint
load format_endpoint
load awg_sweep_needed
load run_awg_autotune
load process_section
_RAND_SEQ=0
I1_HOSTS="www.apple.com"
PRIMARY_PORTS="2408 500 1701 4500"
EXTENDED_PORTS="854 859"
DEFAULT_WARP_SUBNETS="8.6.112 162.159.195 162.159.198"
WARP_SUBNETS="$DEFAULT_WARP_SUBNETS"
PROBE_IFACE="wh_probe"
awg_supports_i_tags() { return 0; }
awg_supports_padding() { return 1; }
awg_supports_random_trailers() { return 0; }
gen_i1_dns() { return 1; }
gen_i1_stun() { printf '<b 0x000100182112a442><r 12>'; }
gen_i1_sip() { return 1; }
gen_i1_quic() { return 1; }

for _tier in light medium heavy max; do
	_gt=$(_gen_awg_tier_tuple "$_tier" 1 1 "" 0 1)
	parse_awg_tuple "$_gt" || fail "generated $_tier tuple invalid: $_gt"
	[ "$_T_RT" = "0" ] || fail "generated $_tier tuple enabled RT=1: $_gt"
	[ -n "$_T_I1" ] || fail "generated $_tier tuple missing I1: $_gt"
	[ "$_T_JMIN" -le "$_T_JMAX" ] && [ "$_T_JMAX" -le 1280 ] || fail "generated $_tier bounds wrong: $_gt"
done
_gt_max=$(_gen_awg_tier_tuple "max" 1 0 "" 0 0)
parse_awg_tuple "$_gt_max" || fail "max tuple invalid: $_gt_max"
[ "$_T_JC" -ge 10 ] && [ "$_T_JMIN" -ge 260 ] || fail "max tier not aggressive enough: $_gt_max"

# Search probe uses override+heavy when autotune!=0 (even if live had tiny params) and from_uci when autotune=0
_SSP_MODES=""
_SSP_TIERS=""
setup_probe_iface() { _SSP_MODES="$_SSP_MODES $2"; _SSP_TIERS="$_SSP_TIERS ${_OVR_JC:-none}"; return 0; }
log_warp_healer() { :; }
_OVR_JC=""
_setup_search_probe "zzssp" "amneziawg" "2" "heavy" || fail "_setup_search_probe escalated failed"
[ "$_SEARCH_ESC_USED" -eq 1 ] || fail "_setup_search_probe did not mark escalated"
case "$_SSP_MODES" in *" override"*) ;; *) fail "_setup_search_probe did not use override mode: $_SSP_MODES" ;; esac
[ "${_OVR_JC:-0}" -ge 8 ] && [ "${_OVR_JMIN:-0}" -ge 200 ] || fail "_setup_search_probe did not generate heavy Jc/Jmin: $_OVR_JC/$_OVR_JMIN"
_setup_search_probe "zzssp" "amneziawg" "0" "heavy" || fail "_setup_search_probe autotune=0 failed"
[ "$_SEARCH_ESC_USED" -eq 0 ] || fail "_setup_search_probe escalated when awg_autotune=0"
case "$_SSP_MODES" in *" from_uci"*) ;; *) fail "_setup_search_probe did not use from_uci when autotune=0: $_SSP_MODES" ;; esac

# _apply_and_verify_candidate tries escalated AWG only when live transport failed (no trace)
_AVC_AWG_APPLIED=0
_AVC_HIST=""
resolve_dev() { echo "$1"; }
apply_endpoint_runtime() { return 0; }
backup_initial_awg_once() { :; }
save_awg_history() { _AVC_HIST="$2"; }
apply_awg_params() { _AVC_AWG_APPLIED=$((_AVC_AWG_APPLIED + 1)); return 0; }
_SEARCH_ESC_USED=1
_SEARCH_ESC_TUPLE="8|200|600|<b 0x000100182112a442><r 24>|||||0"
_AVC_CALL=0
verify_live_after_switch() { _AVC_CALL=$((_AVC_CALL + 1)); [ "$_AVC_CALL" -ge 2 ]; }
get_trace_colo() { return 1; }
ping_avg_ms_dev() { return 1; }
_apply_and_verify_candidate "zzavc" "zzavc" "cfg0" "all" "exclude" "DME" "8.6.112.1" "2408" || fail "_apply_and_verify_candidate failed escalated recovery"
[ "$_AVC_AWG_APPLIED" -eq 1 ] && [ "$_AVC_HIST" = "$_SEARCH_ESC_TUPLE" ] || fail "_apply_and_verify_candidate did not apply/save escalated AWG"

# When live trace works (tunnel up, only check failed), do not apply escalated AWG
_AVC_AWG_APPLIED=0
verify_live_after_switch() { return 1; }
get_trace_colo() { echo "HEL"; return 0; }
if _apply_and_verify_candidate "zzavc" "zzavc" "cfg0" "all" "exclude" "DME" "8.6.112.1" "2408"; then
	fail "_apply_and_verify_candidate succeeded despite verify failure"
fi
[ "$_AVC_AWG_APPLIED" -eq 0 ] || fail "_apply_and_verify_candidate overwrote AWG when live tunnel was already up"

# Stage 1 logging must not leak stale _CHK_LAST_FAIL when handshake fails
_g_lock
_S1_LOGS=""
log_warp_healer() { _S1_LOGS="${_S1_LOGS}
$1"; }
init_awg_history() { :; }
awg_history_file() { echo "$T/s1_hist"; }
pick_test_endpoints() { echo "9.9.9.9:2408"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { :; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { :; }
write_status() { :; }
uci() { return 1; }
probe_endpoint_handshake() { return 1; }
random_warp_ip() { echo "162.159.192.1"; }
pick_candidate_port() { echo "500"; }
_CHK_LAST_FAIL="api.telegram.org"
_POLISH_ONLY=0
run_awg_autotune zz zzsect all disabled "" zzwg 0 "9.9.9.9:2408" && { _g_unlock; fail "run_awg_autotune with no handshake succeeded"; }
case "$_S1_LOGS" in
	*"did not pass strict check on 'api.telegram.org'"*) _g_unlock; fail "Stage 1 leaked stale _CHK_LAST_FAIL: $_S1_LOGS" ;;
	*"no handshake"*) ;;
	*) _g_unlock; fail "Stage 1 did not log no handshake: $_S1_LOGS" ;;
esac
_g_unlock

# Smart switch-node: skips 5/6 port rotation spam, escalates Round 2 to heavy, stops after Round 2,
# and avoids false auto_awg_sweep when endpoints handshook (node_reject)
_g_lock
_SN_IF="zzsn$$"
_SN_LOG=""
_SN_PROBED=""
_SN_SWEEPS=0
_SN_TIERS=""
rm -f "${WH_STATE_DIR}/warp-healer-force-switch-node.${_SN_IF}" "${WH_STATE_DIR}/warp-healer-awg-fail-${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-awg-cooldown-${_SN_IF}" "${WH_STATE_DIR}/warp-healer-search-backoff-${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-iface.${_SN_IF}.json" "${WH_STATE_DIR}/warp-healer-probes.${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-cache.${_SN_IF}" "${WH_STATE_DIR}/warp-healer-good.${_SN_IF}"
: > "${WH_STATE_DIR}/warp-healer-force-switch-node.${_SN_IF}"
_PROCESSED_IFACES=""; DRY_RUN=0; STOP_REQ=0; _PASS_NUM=1; _PASS_HAS_ALL_TR=0; _PASS_HAS_ALL_ACT=0
_PASS_ACTION_LIST=""; IFACE_UP_GRACE_S=0; MAX_SWITCHES_HOUR=3
config_get() {
	case "$3" in
		iface) eval "$1=\"\$_SN_IF\"" ;;
		node_mode) eval "$1=\"exclude\"" ;;
		awg_autotune) eval "$1=\"2\"" ;;
		*) eval "$1=\"\${4:-}\"" ;;
	esac
}
config_list_foreach() { [ "$2" = "nodes" ] && _collect_node "DME"; }
load _collect_node
load normalize_nodes
get_wg_section() { echo "$_SN_IF"; }
get_wg_proto() { echo "amneziawg"; }
get_wg_tool() { echo "awg"; }
resolve_dev() { echo "$_SN_IF"; }
section_has_checks() { return 0; }
stop_watchdog() { :; }
start_watchdog() { :; }
_setup_live_probe_rule() { :; }
_cleanup_live_probe_rule() { :; }
awg() { printf 'peerX\t162.159.192.10:2408\n'; }
drain_drop_queue() { :; }
refresh_status_pool_json() { :; }
clear_manual_grace() { :; }
should_run_periodic_speed() { return 1; }
ping_metrics_dev() { echo "30|0"; }
get_cached_speed_for_iface() { echo "50000"; }
speed_or_cached() { echo "50000"; }
speed_floor_for_check() { echo ""; }
log_warp_healer() { _SN_LOG="${_SN_LOG}
$1"; }
node_status() { [ "$1" != "DME" ] && [ "$1" != "HEL" ]; }
save_good_endpoint() { :; }
mark_verified() { :; }
write_status() { _SN_STATE="$2"; _SN_MSG="$7"; }
sleep_interruptible() { return 0; }
restore_verified() { return 1; }
cleanup_probe_iface() { :; }
setup_probe_iface() { _SN_TIERS="$_SN_TIERS ${_OVR_JC:-from_uci}"; return 0; }
init_iface_cache() { :; }
cache_tmp_file_for() { echo "$T/sn_cache"; }
reset_probes_log() { :; }
record_probe_result() { :; }
_probe_clear_peer() { :; }
check_iface_strict() { return 1; }
try_cached_endpoints() { return 1; }
auto_awg_sweep() { _SN_SWEEPS=$((_SN_SWEEPS + 1)); return 1; }
# Make get_trace_colo deterministic by tracking last probed IP
probe_endpoint_handshake() {
	_SN_LAST_IP="$2"
	_SN_PROBED="$_SN_PROBED $2:$3"
	case "$2" in
		162.159.198.*) return 1 ;;
		*) return 0 ;;
	esac
}
get_trace_colo() {
	[ "$1" = "$_SN_IF" ] && { echo "HEL"; return 0; }
	case "$_SN_LAST_IP" in
		162.159.192.*) echo "HEL" ;;
		*) echo "DME" ;;
	esac
}
process_section "cfg0" || { _g_unlock; fail "smart switch-node process_section returned error"; }
[ "$_SN_SWEEPS" -eq 0 ] || { _g_unlock; fail "smart switch-node triggered false auto_awg_sweep despite live handshakes ($_SN_SWEEPS)"; }
# With live tunnel working, port rotation on current IP (162.159.192.10) is skipped in favor of unique subnets
_cur_ip_cnt=$(printf '%s\n' $_SN_PROBED | grep -c '^162\.159\.192\.10:' || true)
[ "$_cur_ip_cnt" -eq 0 ] || { _g_unlock; fail "switch-node probed current IP $_cur_ip_cnt times despite working live tunnel (expected 0): $_SN_PROBED"; }
# Must have run at least 2 setup_probe_iface calls (Round 1 heavy + Round 2 max escalation)
_tier_cnt=$(printf '%s\n' $_SN_TIERS | wc -l | tr -d ' ')
[ "$_tier_cnt" -ge 2 ] || { _g_unlock; fail "switch-node did not escalate probe AWG for Round 2: $_SN_TIERS"; }
rm -f "${WH_STATE_DIR}/warp-healer-force-switch-node.${_SN_IF}" "${WH_STATE_DIR}/warp-healer-awg-fail-${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-awg-cooldown-${_SN_IF}" "${WH_STATE_DIR}/warp-healer-search-backoff-${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-iface.${_SN_IF}.json" "${WH_STATE_DIR}/warp-healer-probes.${_SN_IF}" \
	"${WH_STATE_DIR}/warp-healer-cache.${_SN_IF}" "${WH_STATE_DIR}/warp-healer-good.${_SN_IF}"
_g_unlock

# Stage 1 -> Stage 2 must polish strictly on wh_probe in RAM and transfer to live ONLY once after Stage 2
_g_lock
_RAM_APPLY_LOG=""
_RAM_VERIFY_CALLS=0
awg_supports_i_tags() { return 1; }
awg_supports_padding() { return 1; }
awg_supports_random_trailers() { return 0; }
awg_has_cps_realloc_bug() { return 1; }
awg_has_dyn_cps() { return 1; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { :; }
load is_polish_acceptable
uci() { return 1; }
awg() { :; }
resolve_dev() { echo "zzram"; }
init_awg_history() { :; }
awg_history_file() { echo "$T/empty_ram_hist"; }
pick_test_endpoints() { echo "9.9.9.9:2408"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { :; }
probe_endpoint_handshake() { return 0; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
check_iface_strict() { return 0; }
backup_initial_awg_once() { :; }
write_status() { :; }
log_warp_healer() { :; }
sleep_interruptible() { return 0; }
soak_confirmed() { return 0; }
save_awg_history() { :; }
verify_live_after_switch() { _RAM_VERIFY_CALLS=$((_RAM_VERIFY_CALLS + 1)); return 0; }
ping_metrics_dev() { echo "25|0"; }
speed_kbps_dev() { echo "50000"; }
eval_awg_profile() {
	# Stage 2 sees polish steps in RAM before any live apply
	[ -z "$_RAM_APPLY_LOG" ] || fail "live interface modified before Stage 2 finished: $_RAM_APPLY_LOG"
	_EVAL_RTT_MS=25
	_EVAL_SPEED_KBPS=50000
	return 0
}
apply_awg_params_soft() { return 1; }
apply_awg_params() { _RAM_APPLY_LOG="${_RAM_APPLY_LOG} jc=$5"; return 0; }
_POLISH_ONLY=0
STOP_REQ=0
run_awg_autotune zzram zzsect all disabled "" zzwg 0 "1.2.3.4:2408" || { _g_unlock; fail "RAM-only Stage 1->2 failed"; }
_apply_cnt=$(printf '%s\n' $_RAM_APPLY_LOG | wc -l | tr -d ' ')
[ "$_apply_cnt" -eq 1 ] || { _g_unlock; fail "Stage 1->2 applied $_apply_cnt times instead of 1: $_RAM_APPLY_LOG"; }
rm -f ${WH_STATE_DIR}/warp-healer-awg-cands
_g_unlock

# Best-of-worst partial check evaluation and selector
_g_lock
_BOW_IF="zzbow$$"
_BOW_MSG=""
_BOW_EP="1.1.1.1:2408"
config_list_foreach() {
	if [ "$2" = "checks" ]; then
		_eval_check_item "a.example"
		_eval_check_item "b.example"
		_eval_check_item "c.example"
	fi
}
check_or_group() {
	local _ep="$_BOW_CUR"
	[ "$1" = "$PROBE_IFACE" ] && _ep="$_BOW_PROBE"
	case "$_ep:$2" in
		1.1.1.1:2408:a.example) return 0 ;;
		1.1.1.1:2408:*) return 1 ;;
		2.2.2.2:500:a.example|2.2.2.2:500:b.example) return 0 ;;
		2.2.2.2:500:*) return 1 ;;
		*) return 1 ;;
	esac
}
PROBE_IFACE="wh_probe"
resolve_dev() { echo "$_BOW_IF"; }
get_wg_tool() { echo "awg"; }
awg() { printf 'peerX\t%s\n' "$_BOW_CUR"; }
setup_probe_iface() { _BOW_PROBE_SETUP=$((_BOW_PROBE_SETUP + 1)); return 0; }
cleanup_probe_iface() { _BOW_PROBE_CLEAN=$((_BOW_PROBE_CLEAN + 1)); return 0; }
_probe_clear_peer() { _BOW_PROBE=""; return 0; }
probe_endpoint_handshake() { _BOW_PROBE="$2:$3"; return 0; }
apply_endpoint_runtime() { _BOW_LIVE_APPLIES=$((_BOW_LIVE_APPLIES + 1)); _BOW_CUR="$3:$4"; return 0; }
commit_endpoint_uci() { :; }
record_switch() { _BOW_REC="$2:$3"; }
save_good_endpoint() { :; }
rollback_live_endpoint() { _BOW_CUR="$3"; return 0; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
normalize_nodes() { echo ""; }
ping_metrics_dev() { echo "30|0"; }
speed_or_cached() { echo "50000"; }
log_warp_healer() { :; }
write_status() { _BOW_EP="$3"; _BOW_MSG="$7"; }
STOP_REQ=0
_BOW_CUR="1.1.1.1:2408"
_BOW_PROBE=""
_BOW_PROBE_SETUP=0
_BOW_PROBE_CLEAN=0
_BOW_LIVE_APPLIES=0
_part=$(eval_partial_checks_dev "$_BOW_IF" "cfg0")
[ "$_part" = "1|3" ] || { _g_unlock; fail "eval_partial_checks_dev wrong count on 1.1.1.1: $_part"; }
_FB_POOL=""
_fb_pool_add "2.2.2.2:500" "HEL" "28" "0" "60000" "20"
_fb_pool_add "3.3.3.3:1701" "HEL" "50" "0" "30000" "40"
_BOW_REC=""
_select_best_of_worst "$_BOW_IF" "cfg0" "wg" "1.1.1.1:2408" "0" "" "1" "disabled" "" || { _g_unlock; fail "_select_best_of_worst did not pick 2/3 candidate over 1/3 current"; }
[ "$_BOW_EP" = "2.2.2.2:500" ] && [ "$_BOW_REC" = "fallback-best:2.2.2.2:500" ] || { _g_unlock; fail "_select_best_of_worst wrong winner: ep=$_BOW_EP rec=$_BOW_REC"; }
[ "$_BOW_PROBE_SETUP" -eq 1 ] && [ "$_BOW_PROBE_CLEAN" -eq 1 ] || { _g_unlock; fail "_select_best_of_worst did not use/clean RAM probe (setup=$_BOW_PROBE_SETUP clean=$_BOW_PROBE_CLEAN)"; }
[ "$_BOW_LIVE_APPLIES" -eq 1 ] || { _g_unlock; fail "_select_best_of_worst touched live interface $_BOW_LIVE_APPLIES times instead of 1"; }
case "$_BOW_MSG" in *"Best partial match active (2/3 checks)"*) ;; *) _g_unlock; fail "_select_best_of_worst wrong status msg: $_BOW_MSG" ;; esac
_BOW_CUR="1.1.1.1:2408"
_BOW_PROBE=""
_BOW_LIVE_APPLIES=0
_FB_POOL=""
_fb_pool_add "3.3.3.3:1701" "HEL" "50" "0" "30000" "40"
if _select_best_of_worst "$_BOW_IF" "cfg0" "wg" "1.1.1.1:2408" "0" "" "1" "disabled" ""; then
	_g_unlock; fail "_select_best_of_worst switched to worse 0/3 candidate"
fi
[ "$_BOW_LIVE_APPLIES" -eq 0 ] || { _g_unlock; fail "_select_best_of_worst touched live interface $_BOW_LIVE_APPLIES times with no winner"; }
_g_unlock

# Unique-IP pool deduplication (sort_good_pool_file + save_good_endpoint + _fb_pool_add)
load sort_good_pool_file
load save_good_endpoint
load cache_tmp_file_for
_UIP_F="$T/uip_pool"
printf '%s\n' '1.2.3.4:2408|HEL|40|0|0' '1.2.3.4:500|HEL|30|0|0' '1.2.3.4:1701|HEL|35|0|0' '5.6.7.8:2408|HEL|25|0|0' > "$_UIP_F"
sort_good_pool_file "$_UIP_F" "${_UIP_F}.s" 8 || fail "sort_good_pool_file unique IP failed"
[ "$(wc -l < "${_UIP_F}.s" | tr -d ' \n')" = "2" ] || fail "sort_good_pool_file kept duplicate IP ports: $(cat "${_UIP_F}.s")"
[ "$(sed -n '2s/|.*//p' "${_UIP_F}.s")" = "1.2.3.4:500" ] || fail "sort_good_pool_file did not keep lowest RTT port for same IP: $(cat "${_UIP_F}.s")"
_FB_POOL=""
_fb_pool_add "10.0.0.1:2408" "HEL" "40" "0" "50000" "30"
_fb_pool_add "10.0.0.1:500" "HEL" "25" "0" "90000" "15"
[ "$(printf '%s\n' $_FB_POOL | wc -l | tr -d ' \n')" = "1" ] || fail "_fb_pool_add kept duplicate IP: $_FB_POOL"
case "$_FB_POOL" in *"10.0.0.1:500"*) ;; *) fail "_fb_pool_add did not keep better score for same IP: $_FB_POOL" ;; esac

# Manual use-endpoint stays in fallback if tunnel is alive and node allowed, rolls back only if dead/rejected
_g_lock
_UE_IF="zzue$$"
_UE_CUR="1.1.1.1:2408"
_UE_STATE=""
_UE_MSG=""
_UE_EP=""
_UE_GRACE=0
_UE_COMMIT=""
rm -f "${WH_STATE_DIR}/warp-healer-use-endpoint.${_UE_IF}" "${WH_STATE_DIR}/warp-healer-awg-fail-${_UE_IF}" \
	"${WH_STATE_DIR}/warp-healer-awg-cooldown-${_UE_IF}" "${WH_STATE_DIR}/warp-healer-search-backoff-${_UE_IF}" \
	"${WH_STATE_DIR}/warp-healer-iface.${_UE_IF}.json" "${WH_STATE_DIR}/warp-healer-good.${_UE_IF}"
: > "${WH_STATE_DIR}/warp-healer-use-endpoint.${_UE_IF}"
printf "2.2.2.2:500\n" > "${WH_STATE_DIR}/warp-healer-use-endpoint.${_UE_IF}"
_PROCESSED_IFACES=""; DRY_RUN=0; STOP_REQ=0; _PASS_NUM=1; _PASS_HAS_ALL_TR=0; _PASS_HAS_ALL_ACT=0
_PASS_ACTION_LIST=""; IFACE_UP_GRACE_S=0; MAX_SWITCHES_HOUR=3; _RUNTIME_ONLY=0
config_get() {
	case "$3" in
		iface) eval "$1=\"\$_UE_IF\"" ;;
		node_mode) eval "$1=\"exclude\"" ;;
		awg_autotune) eval "$1=\"0\"" ;;
		*) eval "$1=\"\${4:-}\"" ;;
	esac
}
config_list_foreach() { [ "$2" = "checks" ] && _eval_check_item "a.example" && _eval_check_item "b.example"; }
check_or_group() { [ "$2" = "a.example" ]; }
get_wg_section() { echo "$_UE_IF"; }
get_wg_proto() { echo "amneziawg"; }
get_wg_tool() { echo "awg"; }
resolve_dev() { echo "$_UE_IF"; }
section_has_checks() { return 0; }
awg() { printf 'peerX\t%s\n' "$_UE_CUR"; }
drain_drop_queue() { :; }
refresh_status_pool_json() { :; }
clear_manual_grace() { :; }
should_run_periodic_speed() { return 1; }
apply_endpoint_runtime() { _UE_CUR="$3:$4"; return 0; }
verify_live_after_switch() { return 1; }
commit_endpoint_uci() { _UE_COMMIT="$3:$4"; }
record_switch() { :; }
mark_manual_grace() { _UE_GRACE=$((_UE_GRACE + 1)); }
rollback_live_endpoint() { _UE_CUR="$3"; return 0; }
recover_verified() { return 1; }
check_iface_strict() { return 1; }
get_trace_colo() { echo "HEL"; }
node_status() { [ "$1" = "HEL" ]; }
normalize_nodes() { echo "DME"; }
ping_metrics_dev() { echo "31|0"; }
speed_kbps_dev() { echo "85000"; }
get_cached_speed_for_iface() { echo "85000"; }
save_good_endpoint() { :; }
log_warp_healer() { :; }
write_status() { _UE_STATE="$2"; _UE_EP="$3"; _UE_MSG="$7"; }
process_section "cfg0" || { _g_unlock; fail "manual use-endpoint fallback failed"; }
[ "$_UE_STATE" = "fallback" ] && [ "$_UE_EP" = "2.2.2.2:500" ] && [ "$_UE_COMMIT" = "2.2.2.2:500" ] && [ "$_UE_GRACE" -eq 1 ] || {
	_g_unlock; fail "manual use-endpoint did not stay in fallback: state=$_UE_STATE ep=$_UE_EP commit=$_UE_COMMIT grace=$_UE_GRACE"
}
case "$_UE_MSG" in *"Best partial match active (1/2 checks)"*) ;; *) _g_unlock; fail "manual use-endpoint wrong msg: $_UE_MSG" ;; esac
rm -f "${WH_STATE_DIR}/warp-healer-use-endpoint.${_UE_IF}" "${WH_STATE_DIR}/warp-healer-awg-fail-${_UE_IF}" \
	"${WH_STATE_DIR}/warp-healer-awg-cooldown-${_UE_IF}" "${WH_STATE_DIR}/warp-healer-search-backoff-${_UE_IF}" \
	"${WH_STATE_DIR}/warp-healer-iface.${_UE_IF}.json" "${WH_STATE_DIR}/warp-healer-good.${_UE_IF}"
_g_unlock

# Test pure-shell url_host_is_ip and is_valid_ipv4 edge cases
load is_valid_ipv4
url_host_is_ip "https://1.2.3.4/path" || fail "url_host_is_ip IPv4"
url_host_is_ip "https://[2606:4700::1]:443/cdn-cgi/trace" || fail "url_host_is_ip IPv6"
url_host_is_ip "https://1.2.3.4.5/" && fail "url_host_is_ip 5 octets"
url_host_is_ip "https://1..3.4/" && fail "url_host_is_ip empty octet"
url_host_is_ip "https://api.telegram.org/" && fail "url_host_is_ip domain"
is_valid_ipv4 "188.114.96.227" || fail "is_valid_ipv4 valid"
is_valid_ipv4 "188.114.96." && fail "is_valid_ipv4 trailing dot"
is_valid_ipv4 "not.an.ip.1" && fail "is_valid_ipv4 alpha"

# Glob helpers handle 0 matches and clean matching flags without find
load _rm_f
load clear_pending_action_flags
load drain_orphan_drop_queues
load cleanup_stale_iface_status
load revert_soft_pendings
_g_lock
clear_pending_action_flags || { _g_unlock; fail "clear_pending_action_flags on empty failed"; }
: > "${WH_STATE_DIR}/warp-healer-trigger.zzglob$$"
: > "${WH_STATE_DIR}/warp-healer-use-endpoint.zzglob$$"
clear_pending_action_flags || { _g_unlock; fail "clear_pending_action_flags with files failed"; }
[ ! -e "${WH_STATE_DIR}/warp-healer-trigger.zzglob$$" ] && [ ! -e "${WH_STATE_DIR}/warp-healer-use-endpoint.zzglob$$" ] || {
	_g_unlock; fail "clear_pending_action_flags left files behind"
}
: > "${WH_STATE_DIR}/warp-healer-iface.zzstale$$.json"
_ACTIVE_IFACES="awg_keep"
_CS_REBUILT=0
rebuild_status_json() { _CS_REBUILT=$((_CS_REBUILT + 1)); }
cleanup_stale_iface_status
[ ! -e "${WH_STATE_DIR}/warp-healer-iface.zzstale$$.json" ] || { _g_unlock; fail "cleanup_stale_iface_status left stale file"; }
[ "$_CS_REBUILT" -eq 1 ] || { _g_unlock; fail "L9: cleanup_stale_iface_status did not call rebuild_status_json"; }

# Affected kmod-amneziawg (1.0.20260329) vs fixed (1.0.20260329-2) protects _probe_awg_unsafe_reuse
_AWG_CPS_BUG_FOUND=""
_PROBE_HAS_DYN_CPS=0
_PROBE_DEV_APPLIED=0
_PROBE_MODE="from_uci"
_OVR_I1="<b 0x01><r 8>"
_OVR_I2=""; _OVR_I3=""; _OVR_I4=""; _OVR_I5=""
PROBE_IFACE="wh_probe"
load awg_has_cps_realloc_bug
load awg_has_dyn_cps
load _probe_awg_unsafe_reuse
load _iface_has_dyn_cps
_awg_kmod_version() { echo "1.0.20260329"; }
_AWG_CPS_BUG_FOUND=""
_PROBE_HAS_DYN_CPS=1
awg_has_cps_realloc_bug || { _g_unlock; fail "kmod 1.0.20260329 must trigger CPS realloc protection"; }
_PROBE_MODE="override"
_PROBE_DEV_APPLIED=1
_probe_awg_unsafe_reuse || { _g_unlock; fail "_probe_awg_unsafe_reuse must block reuse on vulnerable kmod + dynamic CPS"; }
_awg_kmod_version() { echo "1.0.20260329-2"; }
_AWG_CPS_BUG_FOUND=""
_probe_awg_unsafe_reuse && { _g_unlock; fail "_probe_awg_unsafe_reuse must allow reuse on fixed kmod 1.0.20260329-2"; }
awg_has_cps_realloc_bug && { _g_unlock; fail "kmod 1.0.20260329-2 must not trigger CPS realloc bug"; }
unset -f _awg_kmod_version
_AWG_CPS_BUG_FOUND=""
_PROBE_HAS_DYN_CPS=0

# Multi-interface pass resets per-interface runtime caches cleanly
load get_wg_proto
_CACHED_PROTO_IFACE="stale_if"
_CACHED_PROTO_VAL="wireguard"
uci() {
	case "$*" in
		"-q get network.zzm1.proto") echo "amneziawg" ;;
		"-q get network.zzm2.proto") echo "wireguard" ;;
	esac
}
[ "$(get_wg_proto zzm1)" = "amneziawg" ] || { _g_unlock; fail "get_wg_proto did not bypass mismatched cache"; }
_CACHED_PROTO_IFACE="zzm1"
_CACHED_PROTO_VAL="amneziawg"
[ "$(get_wg_proto zzm1)" = "amneziawg" ] || { _g_unlock; fail "get_wg_proto cached hit failed"; }
[ "$(get_wg_proto zzm2)" = "wireguard" ] || { _g_unlock; fail "get_wg_proto leaked zzm1 cache onto zzm2"; }
_CACHED_PROTO_IFACE=""
_CACHED_PROTO_VAL=""
unset -f uci
_g_unlock

# --- New regression tests: D1, D5, D7, D8, D9, N1, N2, N4, N5, Stage 2, upstream, wget installer ---

# D1: _tcp_has_ucode passes trailing semicolon required by ucode import syntax
load _tcp_has_ucode
_UCODE_TCP_OK=""
_UC_ARG="$T/ucode_arg"
ucode() { printf "%s" "$*" > "$_UC_ARG"; return 0; }
# shellcheck disable=SC2218
_tcp_has_ucode || fail "D1: _tcp_has_ucode failed with valid mock"
grep -q 'import \* as s from "socket";' "$_UC_ARG" || fail "D1: _tcp_has_ucode missing semicolon: $(cat "$_UC_ARG")"
unset -f ucode
_UCODE_TCP_OK=""
rm -f "$_UC_ARG"

# D5: _awg_pkg_kmod_version parses opkg and apk package versions & overrides stale 1.0.20251009
apk() { return 1; }
opkg() {
	[ "$1" = "list-installed" ] && echo "kmod-amneziawg - 6.6.119+1.0.20260329-r2"
}
[ "$(_awg_pkg_kmod_version)" = "1.0.20260329-2" ] || fail "D5: opkg kmod version parse failed: $(_awg_pkg_kmod_version)"
opkg() { return 1; }
apk() {
	case "$1" in
		list) echo "kmod-amneziawg-6.12.112.3.1.20260906-r1 aarch64_cortex-a53 {feeds/base/kmod-amneziawg} () [installed]" ;;
		info) echo "kmod-amneziawg: AmneziaWG VPN Kernel Module" ;;
	esac
}
[ "$(_awg_pkg_kmod_version)" = "3.1.20260906-1" ] || fail "D5: apk3 kmod version parse failed: $(_awg_pkg_kmod_version)"
unset -f apk opkg

# D7: now_ts produces monotonic epoch close to date +%s
now_ts
_d7_ref=$(date +%s)
_d7_diff=$(( _NOW - _d7_ref ))
[ "$_d7_diff" -ge -5 ] && [ "$_d7_diff" -le 5 ] || fail "D7: now_ts drifted from date +%s: _NOW=$_NOW ref=$_d7_ref"

# D8: trap '' USR1 must be installed before acquire_lock
_d8_trap=$(awk '/^trap .* USR1/{print NR; exit}' "$SRC")
_d8_lock=$(awk '/^acquire_lock/{print NR; exit}' "$SRC")
[ -n "$_d8_trap" ] && [ -n "$_d8_lock" ] && [ "$_d8_trap" -lt "$_d8_lock" ] || fail "D8: trap '' USR1 ($_d8_trap) not before acquire_lock ($_d8_lock)"

# D9: _classify_reg_error, fallback host api.cloudflareclient.com, and CF_WARP_PEER_PUB pinning
load _classify_reg_error
load read_reg_cooldown
load record_reg_failure
load read_probe_acct_file
load is_valid_b64_key
load ensure_probe_account
[ "$(_classify_reg_error 000 "")" = "API unreachable" ] || fail "D9: classify 000"
[ "$(_classify_reg_error 429 "")" = "rate-limited (HTTP 429)" ] || fail "D9: classify 429"
[ "$(_classify_reg_error 429 '{"code":1015}')" = "rate-limited (CF 1015)" ] || fail "D9: classify 1015"
[ "$(_classify_reg_error 403 "")" = "blocked (HTTP 403)" ] || fail "D9: classify 403"
[ "$(_classify_reg_error 503 "")" = "API error (HTTP 503)" ] || fail "D9: classify 503"

_g_lock
_D9_OLD_ACCT="${PROBE_ACCT:-}"
_D9_OLD_CD="${REG_COOLDOWN_FILE:-}"
PROBE_ACCT="$T/d9.acct"
REG_COOLDOWN_FILE="$T/d9.cd"
CF_REG_URLS="https://api.devices.cloudflare.com/v0a4005/reg https://api.cloudflareclient.com/v0a4005/reg"
CF_REG_RELAY_URL=""
CF_WARP_PEER_PUB="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
CF_REG_UA="okhttp/3.12.1"
CF_REG_VERSION="a-6.11-2223"
DRY_RUN=0
PROBE_PRIV="" PROBE_PEER_PUB="" PROBE_V4="" PROBE_V6=""
_D9_URLS="$T/d9_urls"
: > "$_D9_URLS"
_D9_PUB_MOCK="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
log_warp_healer() { :; }
awg() {
	case "$1" in
		genkey) echo "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=" ;;
		pubkey) echo "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=" ;;
	esac
}
curl() {
	_cu=""
	for _a in "$@"; do
		case "$_a" in http://*|https://*) _cu="$_a" ;; esac
	done
	printf "%s\n" "$_cu" >> "$_D9_URLS"
	case "$_cu" in
		*api.devices.cloudflare.com*) printf "\n000" ;;
		*api.cloudflareclient.com*)
			printf '{"id":"mockid","token":"mocktok","config":{"peers":[{"public_key":"%s"}],"interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}}}}\n200' "$_D9_PUB_MOCK"
			;;
	esac
}
jsonfilter() {
	case "$2" in
		*@.id*) printf "mockid" ;;
		*@.token*) printf "mocktok" ;;
		*public_key*) printf "%s" "$_D9_PUB_MOCK" ;;
		*addresses.v4*) printf "172.16.0.2" ;;
		*addresses.v6*) printf "2606:4700:110::2" ;;
	esac
}
# Wrong peer_pub must be rejected
ensure_probe_account awg && { _g_unlock; fail "D9: accepted mismatched peer_pub"; }
rm -f "$REG_COOLDOWN_FILE" "$PROBE_ACCT"
# Correct CF_WARP_PEER_PUB on fallback host must succeed
_D9_PUB_MOCK="$CF_WARP_PEER_PUB"
ensure_probe_account awg || { _g_unlock; fail "D9: fallback api.cloudflareclient.com failed"; }
grep -q "api.cloudflareclient.com/v0a4005/reg" "$_D9_URLS" || { _g_unlock; fail "D9: did not try fallback host"; }
[ "$PROBE_PEER_PUB" = "$CF_WARP_PEER_PUB" ] || { _g_unlock; fail "D9: wrong PROBE_PEER_PUB=$PROBE_PEER_PUB"; }
rm -f "$PROBE_ACCT" "$REG_COOLDOWN_FILE" "$_D9_URLS"
PROBE_ACCT="$_D9_OLD_ACCT"
REG_COOLDOWN_FILE="$_D9_OLD_CD"
unset -f awg curl jsonfilter log_warp_healer
_g_unlock

# N1: _format_node_reject_reason includes user list and current colo
load normalize_nodes
[ "$(_format_node_reject_reason exclude "DME" "HEL")" = " (user: DME; current: HEL)" ] || fail "N1: exclude+current format"
[ "$(_format_node_reject_reason exclude "" "HEL")" = " (current: HEL)" ] || fail "N1: current-only format"
[ "$(_format_node_reject_reason include "ARN FRA" "")" = " (allowed: ARN, FRA)" ] || fail "N1: include format"

# N2: static listen_port skips redundant ECMP rehash retries in verify_live_after_switch
load verify_live_after_switch
_N2_APPLIES=0
_N2_LOGS=""
_LAST_STATIC_PORT="51820"
_LAST_PORT_CHANGE="51820->51820"
_LAST_HS_AGE="1s"
_USER_NODES_LOG="DME"
_CUR_EXCL_COLO_LOG="HEL"
STOP_REQ=0
resolve_dev() { echo "zzn2"; }
get_trace_colo() { echo "HEL"; }
node_status() { return 1; }
apply_endpoint_runtime() { _N2_APPLIES=$((_N2_APPLIES + 1)); return 0; }
log_warp_healer() { _N2_LOGS="$_N2_LOGS
$1"; }
verify_live_after_switch zzn2 zzwg cfg0 all exclude "DME HEL" 1.2.3.4 2408 && fail "N2: verify should fail on rejected node"
[ "$_N2_APPLIES" -eq 0 ] || fail "N2: static listen_port performed $_N2_APPLIES useless ECMP rehash retries"
case "$_N2_LOGS" in *"static listen_port=51820"*) ;; *) fail "N2: did not log static listen_port skip: $_N2_LOGS" ;; esac
_LAST_STATIC_PORT="" _LAST_PORT_CHANGE="" _LAST_HS_AGE="" _USER_NODES_LOG="" _CUR_EXCL_COLO_LOG=""
unset -f resolve_dev get_trace_colo node_status apply_endpoint_runtime log_warp_healer

# N4: MTU clamping and compact light-tier I1
gen_i1_dns() { printf '<b 0x1122><r 8>'; }
gen_i1_stun() { printf '<b 0x000100182112a442><r 12>'; }
gen_i1_sip() { printf '<b 0x534950><r 12>'; }
gen_i1_quic() { printf '<b 0xc000000001><r 1180>'; }
awg_supports_i_tags() { return 0; }
awg_supports_padding() { return 1; }
awg_supports_random_trailers() { return 0; }
_n4_t=$(_gen_awg_tier_tuple "max" 1 0 "" 0 0 1280)
parse_awg_tuple "$_n4_t" || fail "N4: max tuple with mtu=1280 invalid: $_n4_t"
[ "$_T_JMAX" -le 1160 ] || fail "N4: jmax=$_T_JMAX exceeded mtu-120 (1160): $_n4_t"
_n4_l=$(_gen_awg_tier_tuple "light" 1 0 "" 0 0 1280)
parse_awg_tuple "$_n4_l" || fail "N4: light tuple invalid: $_n4_l"
case "$_T_I1" in *"<r 1180>"*) fail "N4: light tier emitted huge QUIC I1: $_n4_l" ;; esac
unset -f gen_i1_dns gen_i1_stun gen_i1_sip gen_i1_quic awg_supports_i_tags awg_supports_padding awg_supports_random_trailers

# N5: _select_best_of_worst speed tie-breaker when checks, loss, and RTT (±10ms) tie
_g_lock
_BOW2_IF="zzbow2$$"
_BOW2_CUR="1.1.1.1:2408"
_BOW2_PROBE=""
_BOW2_EP=""
_BOW2_LIVE_APPLIES=0
PROBE_IFACE="wh_probe"
config_list_foreach() { [ "$2" = "checks" ] && { _eval_check_item "a.example"; _eval_check_item "b.example"; }; }
check_or_group() { [ "$2" = "a.example" ]; }
resolve_dev() { echo "$_BOW2_IF"; }
get_wg_tool() { echo "awg"; }
awg() { printf 'peerX\t%s\n' "$_BOW2_CUR"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { return 0; }
_probe_clear_peer() { _BOW2_PROBE=""; return 0; }
probe_endpoint_handshake() { _BOW2_PROBE="$2:$3"; return 0; }
apply_endpoint_runtime() { _BOW2_LIVE_APPLIES=$((_BOW2_LIVE_APPLIES + 1)); _BOW2_CUR="$3:$4"; return 0; }
commit_endpoint_uci() { :; }
record_switch() { :; }
save_good_endpoint() { :; }
rollback_live_endpoint() { _BOW2_CUR="$3"; return 0; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
normalize_nodes() { echo ""; }
ping_metrics_dev() { echo "32|0"; }
speed_or_cached() { echo "30000"; }
log_warp_healer() { :; }
write_status() { _BOW2_EP="$3"; }
STOP_REQ=0
_FB_POOL=""
_fb_pool_add "2.2.2.2:500" "HEL" "30" "0" "90000" "15"
_select_best_of_worst "$_BOW2_IF" "cfg0" "wg" "1.1.1.1:2408" "0" "" "1" "disabled" "" || { _g_unlock; fail "N5: speed tie-breaker failed"; }
[ "$_BOW2_EP" = "2.2.2.2:500" ] || { _g_unlock; fail "N5: faster candidate (90 vs 30 Mbps) did not win tie: $_BOW2_EP"; }
[ "$_BOW2_LIVE_APPLIES" -eq 1 ] || { _g_unlock; fail "N5: expected 1 live apply, got $_BOW2_LIVE_APPLIES"; }
_g_unlock

# Upstream: MASQUE subnets removed, weighted subnet stats, sibling interface IP exclusion
_def_subs=$(sed -n 's/^DEFAULT_WARP_SUBNETS="\(.*\)"$/\1/p' "$SRC")
case " $_def_subs " in
	*" 162.159.198 "*|*" 162.159.199 "*) fail "Upstream: MASQUE subnets still in DEFAULT_WARP_SUBNETS: $_def_subs" ;;
esac
_OLD_SSF="$SUBNET_STATS_FILE"
SUBNET_STATS_FILE="$T/sub_stats"
DRY_RUN=0
subnet_stat_record "162.159.192" 1
subnet_stat_record "162.159.192" 1
subnet_stat_record "162.159.195" 0
subnet_stat_record "162.159.195" 0
subnet_stat_record "162.159.195" 0
_sqw=$(subnet_queue_weighted "162.159.195 162.159.192")
case "$_sqw" in
	"162.159.192 162.159.195") ;;
	*) fail "Upstream: subnet_queue_weighted wrong order: $_sqw" ;;
esac
rm -f "$SUBNET_STATS_FILE"
SUBNET_STATS_FILE="$_OLD_SSF"

if [ -d /sys/class/net/lo ]; then
	_ACTIVE_IFACES="awg10 lo"
	get_wg_tool() { echo "awg"; }
	awg() {
		case "$2" in
			awg10) printf 'p1\t162.159.192.10:2408\n' ;;
			lo) printf 'p2\t188.114.96.5:500\n' ;;
		esac
	}
	_sib_ips=$(collect_other_iface_ips "awg10")
	[ "$_sib_ips" = "188.114.96.5" ] || fail "Upstream: collect_other_iface_ips wrong result: $_sib_ips"
	unset -f get_wg_tool awg
fi

# Stage 2 baseline repeats=1 fallback (fixes Stage 1->only bug when repeats=2 has transient miss)
_g_lock
_S2F_APPLY=0
_S2F_EVAL_CALLS=0
awg_supports_i_tags() { return 1; }
awg_supports_padding() { return 1; }
awg_supports_random_trailers() { return 0; }
awg_has_cps_realloc_bug() { return 1; }
awg_has_dyn_cps() { return 1; }
_probe_awg_unsafe_reuse() { return 1; }
_probe_clear_peer() { :; }
uci() { return 1; }
awg() { :; }
resolve_dev() { echo "zzs2f"; }
init_awg_history() { :; }
awg_history_file() { echo "$T/empty_s2f_hist"; }
printf "8|200|600|<b 0x000100282112a442><r 16>|||||0|\n" > "$T/empty_s2f_hist"
pick_test_endpoints() { echo "9.9.9.9:2408"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { :; }
probe_endpoint_handshake() { [ "${_OVR_JC:-0}" -ge 8 ]; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
check_iface_strict() { return 0; }
backup_initial_awg_once() { :; }
write_status() { :; }
log_warp_healer() { :; }
sleep_interruptible() { return 0; }
soak_confirmed() { return 0; }
save_awg_history() { :; }
verify_live_after_switch() { return 0; }
ping_metrics_dev() { echo "25|0"; }
speed_kbps_dev() { echo "50000"; }
eval_awg_profile() {
	_S2F_EVAL_CALLS=$((_S2F_EVAL_CALLS + 1))
	# Fail first baseline repeats=2 (${10}=2), succeed when retried with repeats=1 (${10}=1)
	[ "${10:-1}" -eq 2 ] && return 1
	_EVAL_RTT_MS=25
	_EVAL_SPEED_KBPS=50000
	return 0
}
apply_awg_params_soft() { return 1; }
apply_awg_params() { _S2F_APPLY=$((_S2F_APPLY + 1)); return 0; }
_POLISH_ONLY=0
STOP_REQ=0
run_awg_autotune zzs2f zzsect all disabled "" zzwg 0 "1.2.3.4:2408" || { _g_unlock; fail "Stage 2 repeats=1 baseline fallback failed"; }
[ "$_S2F_EVAL_CALLS" -ge 3 ] || { _g_unlock; fail "Stage 2 aborted instead of falling back to repeats=1 (eval calls=$_S2F_EVAL_CALLS)"; }
rm -f ${WH_STATE_DIR}/warp-healer-awg-cands
_g_unlock

# install.sh wget-only flow (direct SHA256SUMS without curl or GitHub API)
if [ -f "$INSTALL_SRC" ] && [ -e "$T/inst_opkg/bin/sha256sum" ]; then
	_iw="$T/inst_wget"
	mkdir -p "$_iw/bin" "$_iw/dl" "$_iw/opkg-lists" "$_iw/etc_init" "$_iw/cache"
	cp -a "$T/inst_opkg/bin/." "$_iw/bin/"
	rm -f "$_iw/bin/curl"
	cp -a "$T/inst_opkg/dl/." "$_iw/dl/"
	cp "$T/inst_opkg/etc_init/rpcd" "$_iw/etc_init/rpcd"
	cat > "$_iw/bin/wget" <<'WEOF'
#!/bin/sh
out="" url=""
while [ "$#" -gt 0 ]; do
	case "$1" in
		-O) out="$2"; shift 2 ;;
		-q) shift ;;
		--header=*) shift ;;
		*) url="$1"; shift ;;
	esac
done
case "$url" in
	*/releases/latest/download/SHA256SUMS) cp "${MOCK_DL}/SHA256SUMS" "$out" ;;
	*/releases/latest/download/*.ipk) cp "${MOCK_DL}/${url##*/}" "$out" ;;
	*) exit 1 ;;
esac
WEOF
	chmod +x "$_iw/bin/wget"
	sed -e "s#/var/opkg-lists#$_iw/opkg-lists#g" \
	    -e "s#/etc/init.d/rpcd#$_iw/etc_init/rpcd#g" \
	    -e "s#/tmp/luci-#$_iw/cache/luci-#g" \
	    -e "s#wget -q#$_iw/bin/wget -q#g" \
	    -e "s#wget --help#$_iw/bin/wget --help#g" \
	    "$INSTALL_SRC" > "$_iw/install_wget.sh"
	: > "$_iw/opkg.log"
	PATH="$_iw/bin" TMPDIR="$_iw" MOCK_DL="$_iw/dl" MOCK_OPKG_LOG="$_iw/opkg.log" MOCK_OPKG_LISTS="$_iw/opkg-lists" \
		sh "$_iw/install_wget.sh" </dev/null >/dev/null || fail "install.sh wget-only direct SHA256SUMS flow failed"
	grep -q '^install .*/warp-healer_1.1.4-1_all.ipk .*/luci-app-warp-healer_1.1.4-1_all.ipk$' "$_iw/opkg.log" || \
		fail "install.sh wget-only install list wrong: $(cat "$_iw/opkg.log")"
fi

# --- v1.1.12 audit regression checks (K1-K14, L5, L6, P1, P3) ------------------------------
# K2: _tcp_probe_ucode must reject synchronous connect errors and POLLERR/POLLHUP/missing peername
_tcp_src=$(extract _tcp_probe_ucode)
printf "%s" "$_tcp_src" | grep -q 'EINPROGRESS' || fail "K2: _tcp_probe_ucode missing EINPROGRESS check"
printf "%s" "$_tcp_src" | grep -q 'POLLERR' || fail "K2: _tcp_probe_ucode missing POLLERR check"
printf "%s" "$_tcp_src" | grep -q 'peername' || fail "K2: _tcp_probe_ucode missing peername check"

# K3: is_valid_ipv6 must be defined before is_valid_endpoint for POSIX sh CLI parsing
_v6_ln=$(grep -n '^is_valid_ipv6() {' "$SRC" | head -n1 | cut -d: -f1)
_ep_ln=$(grep -n '^is_valid_endpoint() {' "$SRC" | head -n1 | cut -d: -f1)
[ -n "$_v6_ln" ] && [ -n "$_ep_ln" ] && [ "$_v6_ln" -lt "$_ep_ln" ] || fail "K3: is_valid_ipv6 ($_v6_ln) must precede is_valid_endpoint ($_ep_ln)"

# K4: _awg_set_profile must skip empty i2..i5 and record rc when stderr is empty
load _awg_set_profile
_awg_dump_field() { echo ""; }
awg_supports_i_tags() { return 0; }
awg_supports_random_trailers() { return 0; }
awg_supports_padding() { return 0; }
_k4_log="$T/k4.log"
awg() { printf "%s\n" "$*" > "$_k4_log"; return 7; }
_AWG_SET_ERR=""
_awg_set_profile awg0 4 40 70 "" "" "" "" "" 0 "" && fail "K4: expected failure rc=7"
[ "$_AWG_SET_ERR" = "rc=7" ] || fail "K4: expected _AWG_SET_ERR='rc=7', got '$_AWG_SET_ERR'"
grep -q ' i1 ' "$_k4_log" && fail "K4: _awg_set_profile passed empty i1: $(cat "$_k4_log")"
grep -q ' i2 ' "$_k4_log" && fail "K4: _awg_set_profile passed empty i2: $(cat "$_k4_log")"

# K5: verify_live_after_switch must not gate node_status behind retry_c == 0
extract verify_live_after_switch | grep -q 'retry_c.*-eq 0.*node_status' && fail "K5: verify_live_after_switch still skips node_status on retry_c=1"

# K8: _save_awg_uci_state with clear_awg=1 deletes awg_* keys even when jc is empty
load _save_awg_uci_state
_k8_log="$T/k8.log"
: > "$_k8_log"
uci() { printf "%s\n" "$*" >> "$_k8_log"; return 0; }
awg_applied_file() { echo "$T/k8.applied"; }
: > "$T/k8.applied"
_save_awg_uci_state zz8 zzwg8 "" "" "" "" "" "" "" "" "" "" "0" "" 1
grep -q '^-q delete network.zz8.awg_jc$' "$_k8_log" || fail "K8: clear_awg=1 did not delete awg_jc"
grep -q '^commit network$' "$_k8_log" || fail "K8: clear_awg=1 did not commit network"
[ ! -e "$T/k8.applied" ] || fail "K8: clear_awg=1 did not remove .applied file"

# K13: --diag and --drop-endpoint dispatch must sit above the ENABLED != 1 exit guard
_diag_ln=$(grep -n '^if \[ "\$_CLI_DIAG" -eq 1 \]; then' "$SRC" | head -n1 | cut -d: -f1)
_drop_ln=$(grep -n '^if \[ -n "\$_CLI_DROP_IFACE" \]; then' "$SRC" | head -n1 | cut -d: -f1)
_en_ln=$(grep -n '^if \[ "\$ENABLED" != "1" \] && \[ "\$DRY_RUN" -eq 0 \]; then' "$SRC" | head -n1 | cut -d: -f1)
[ -n "$_diag_ln" ] && [ -n "$_drop_ln" ] && [ -n "$_en_ln" ] && [ "$_diag_ln" -lt "$_en_ln" ] && [ "$_drop_ln" -lt "$_en_ln" ] || \
	fail "K13: CLI --diag/--drop-endpoint ($_diag_ln/$_drop_ln) must precede ENABLED guard ($_en_ln)"

# L5: dns_cache_get NEG check & dns_forget_host preserves NEG/NEG_AAAA
load dns_cache_get
load dns_forget_host
_l5_dev="zzdns$$"
_l5_f="${WH_STATE_DIR}/warp-healer-dns.${_l5_dev}"
now_ts
DNS_TTL_S=60; DNS_NEG_TTL_S=60; DNS_NA_TTL_S=300
printf "example.test|NEG|-|%s\nexample.test|NEG_AAAA|-|%s\nexample.test|A|1.2.3.4|%s\n" "$_NOW" "$_NOW" "$_NOW" > "$_l5_f"
_got_a=$(dns_cache_get "$_l5_dev" "example.test" "A") || { rm -f "$_l5_f"; fail "L5: dns_cache_get A failed with valid A entry"; }
[ "$_got_a" = "1.2.3.4" ] || { rm -f "$_l5_f"; fail "L5: dns_cache_get A returned '$_got_a' instead of 1.2.3.4"; }
dns_forget_host "$_l5_dev" "example.test"
grep -q '^example.test|NEG|-' "$_l5_f" || { rm -f "$_l5_f"; fail "L5: dns_forget_host wiped NEG entry"; }
grep -q '^example.test|NEG_AAAA|-' "$_l5_f" || { rm -f "$_l5_f"; fail "L5: dns_forget_host wiped NEG_AAAA entry"; }
grep -q '^example.test|A|1.2.3.4' "$_l5_f" && { rm -f "$_l5_f"; fail "L5: dns_forget_host kept stale A entry"; }
if _got_a=$(dns_cache_get "$_l5_dev" "example.test" "A" 2>/dev/null); then
	rm -f "$_l5_f"; fail "L5: dns_cache_get A matched NEG row and returned '$_got_a'"
fi
rm -f "$_l5_f"

# L6: subnet_queue_weighted uses ratio tiers so 1 ok / 50 fails is NOT stuck in good
load subnet_queue_weighted
SUBNET_STATS_FILE="$T/substats"
printf "198.51.100|1|50\n203.0.113|5|0\n192.0.2|1|1\n" > "$SUBNET_STATS_FILE"
_sq_out=$(subnet_queue_weighted "198.51.100 192.0.2 203.0.113")
[ "$_sq_out" = "192.0.2 203.0.113 198.51.100" ] || [ "$_sq_out" = "203.0.113 192.0.2 198.51.100" ] || fail "L6: unexpected ratio ordering '$_sq_out'"

# P3: target_recovery uses adaptive max_n=15 on fails=0 when WARP_SUBNETS is populated
load target_recovery
load budget_window_secs
load rand_u32
load pick_word
load shuffle_words
setup_probe_iface() { return 0; }
cleanup_probe_iface() { :; }
_probe_clear_peer() { :; }
resolve_dev() { echo "$1"; }
endpoint_is_damped() { return 1; }
log_warp_healer() { :; }
record_probe_result() { :; }
awg() { return 0; }
pick_test_endpoints() { echo "1.1.1.1:443 2.2.2.2:443 3.3.3.3:443 4.4.4.4:443 5.5.5.5:443 6.6.6.6:443"; }
WARP_SUBNETS="162.159.192 162.159.193 162.159.195 188.114.96 188.114.97 188.114.98 188.114.99 8.6.112 8.34.70 8.34.146 8.35.211 8.39.125 8.39.204 8.39.214 8.47.69 162.159.194"
PRIMARY_PORTS="2408 500 1701 4500"
_p3_n=0
probe_endpoint_handshake() { _p3_n=$((_p3_n + 1)); return 1; }
rm -f "$TBF"
target_recovery "$ZZTGT" zzsect all disabled "" zzwg awg "9.9.9.9:443" || true
[ "$_p3_n" -eq 15 ] || fail "P3: expected fails=0 target_recovery to probe 15 subnets, got $_p3_n"
printf "0|1\n" > "$TBF"
_p3_n=0
target_recovery "$ZZTGT" zzsect all disabled "" zzwg awg "9.9.9.9:443" || true
[ "$_p3_n" -eq 5 ] || fail "P3: expected fails=1 target_recovery to probe 5 endpoints, got $_p3_n"
printf "0|2\n" > "$TBF"
_p3_n=0
target_recovery "$ZZTGT" zzsect all disabled "" zzwg awg "9.9.9.9:443" || true
[ "$_p3_n" -eq 3 ] || fail "P3: expected fails=2 target_recovery to probe 3 endpoints, got $_p3_n"
rm -f "$TBF"
WARP_SUBNETS=""

# K14: install.sh apk branch includes apk update and --reinstall check
grep -q 'apk update' "$INSTALL_SRC" || fail "K14: install.sh missing apk update"
grep -q -- '--reinstall' "$INSTALL_SRC" || fail "K14: install.sh missing --reinstall handling"

# v1.1.13: restore_verified must not thrash a live tunnel retrying a failed goodstate every pass
load restore_verified
load goodstate_file_for
_rv_if="zzrv$$"
_rv_gs=$(goodstate_file_for "$_rv_if")
_rv_rf="${WH_STATE_DIR}/warp-healer-restore-fail.${_rv_if}"
now_ts
printf "%s|1.2.3.4:4500|HEL|6|40|120|<b 0x01><r 8>|||||0\n" "$_NOW" > "$_rv_gs"
rm -f "$_rv_rf"
DRY_RUN=0
_RV_APPLIES=0
current_state_matches() { return 1; }
network_has_pending_changes() { return 1; }
get_wg_tool() { echo "awg"; }
awg() { printf 'peerX\t9.9.9.9:2408\n'; }
read_live_awg_tuple() { echo "6|40|120|<b 0x01><r 8>|||||0"; }
read_uci_awg_tuple() { echo "6|40|120|<b 0x01><r 8>|||||0"; }
awg_has_cps_realloc_bug() { return 0; }
awg_has_dyn_cps() { return 0; }
_iface_has_dyn_cps() { return 0; }
apply_awg_params() { _RV_APPLIES=$((_RV_APPLIES + 1)); return 0; }
check_iface_strict() { return 1; }
log_warp_healer() { :; }
restore_verified "$_rv_if" "zzwg" "cfg0" "all" && { rm -f "$_rv_gs" "$_rv_rf"; fail "restore_verified unexpectedly succeeded"; }
[ "$_RV_APPLIES" -eq 2 ] || { rm -f "$_rv_gs" "$_rv_rf"; fail "expected 1 apply + 1 rollback on first restore_verified fail, got $_RV_APPLIES"; }
[ -f "$_rv_rf" ] || { rm -f "$_rv_gs" "$_rv_rf"; fail "restore_verified did not write cooldown file"; }
restore_verified "$_rv_if" "zzwg" "cfg0" "all" && { rm -f "$_rv_gs" "$_rv_rf"; fail "restore_verified unexpectedly succeeded on cooldown"; }
[ "$_RV_APPLIES" -eq 2 ] || { rm -f "$_rv_gs" "$_rv_rf"; fail "restore_verified retried failed goodstate during cooldown ($_RV_APPLIES applies)"; }
rm -f "$_rv_gs" "$_rv_rf"

# v1.1.13: auto_awg_sweep propagates use_checks=1 safely and restores _PROBE_USE_CHECKS
load auto_awg_sweep
check_internet() { return 0; }
_SW_PUC_SEEN=""
run_awg_autotune() { _SW_PUC_SEEN="$_PROBE_USE_CHECKS"; return 1; }
_PROBE_USE_CHECKS=0
_sw_cd="$T/sw_cd"
rm -f "$_sw_cd"
auto_awg_sweep "$_rv_if" "cfg0" "all" "disabled" "" "zzwg" "9.9.9.9:2408" "$_sw_cd" 0 1 && fail "auto_awg_sweep should return 1"
[ "$_SW_PUC_SEEN" = "1" ] || fail "auto_awg_sweep did not pass _PROBE_USE_CHECKS=1 (got '$_SW_PUC_SEEN')"
[ "$_PROBE_USE_CHECKS" = "0" ] || fail "auto_awg_sweep leaked _PROBE_USE_CHECKS=$_PROBE_USE_CHECKS"
rm -f "$_sw_cd"

# v1.1.14: get_trace_colo requires a valid 3-letter IATA code and never returns '?' with rc=0
load get_trace_colo
_dev_has_v4() { return 0; }
curl_dev_body() {
	case "$2" in
		*1.1.1.1*) printf "warp=on\ncolo=??\n" ;;
		*1.0.0.1*) printf "warp=on\ncolo=arn\n" ;;
		*) return 1 ;;
	esac
}
_gc_out=$(get_trace_colo zzt 1) || fail "get_trace_colo failed to fall back to 1.0.0.1"
[ "$_gc_out" = "ARN" ] || fail "get_trace_colo expected ARN, got '$_gc_out'"
curl_dev_body() { printf "warp=on\n"; }
# shellcheck disable=SC2218
if _gc_out=$(get_trace_colo zzt 1 2>/dev/null); then
	fail "get_trace_colo returned rc=0 ('$_gc_out') without valid colo"
fi

# v1.1.14: _apply_and_verify_candidate must not escalate AWG live when ping responds
load _apply_and_verify_candidate
_SEARCH_ESC_USED=1
_SEARCH_ESC_TUPLE="9|200|600|<b 0x01><r 8>|||||0"
_AVC_AWG_CALLED=0
resolve_dev() { echo "$1"; }
apply_endpoint_runtime() { return 0; }
verify_live_after_switch() { return 1; }
get_trace_colo() { return 1; }
ping_avg_ms_dev() { echo "210"; }
apply_awg_params() { _AVC_AWG_CALLED=1; return 0; }
_apply_and_verify_candidate zzavc zzwg cfg0 all disabled "" 1.2.3.4 4500 && fail "_apply_and_verify_candidate unexpectedly succeeded"
[ "$_AVC_AWG_CALLED" -eq 0 ] || fail "_apply_and_verify_candidate escalated AWG live despite responding ping"

# No colo=? or colo=unknown in verify_live_after_switch logs when trace fails
load verify_live_after_switch
_VL_LOG=""
STOP_REQ=0
_LAST_PORT_CHANGE=""
_LAST_HS_AGE=""
_LAST_STATIC_PORT="12345"
_CHK_LAST_FAIL="api.telegram.org"
resolve_dev() { echo "$1"; }
format_endpoint() { printf "%s:%s" "$1" "$2"; }
_format_node_reject_reason() { echo ""; }
normalize_nodes() { echo "DME"; }
get_trace_colo() { return 1; }
node_status() { return 2; }
check_iface_strict() { return 1; }
log_warp_healer() { _VL_LOG="${_VL_LOG}${1}\n"; }
verify_live_after_switch zzvl cfg0 all exclude DME zzwg 1.2.3.4 4500 && fail "verify_live_after_switch unexpectedly succeeded"
case "$_VL_LOG" in
	*"colo=?"*|*"colo=unknown"*|*"trace colo unknown"*) fail "verify_live_after_switch emitted forbidden colo placeholder: $_VL_LOG" ;;
esac

# H1-H10 regressions
# H2: sort_good_pool_file must not inject '?' for empty colo and deduplicates bracketed IPv6
_h2_in="$T/h2.in"; _h2_out="$T/h2.out"
printf "1.1.1.1:500||30|0|0\n[2606:4700::1]:500|ARN|20|0|0\n[2606:4700::1]:2408|ARN|40|0|0\n" > "$_h2_in"
sort_good_pool_file "$_h2_in" "$_h2_out" 8 || fail "H2: sort_good_pool_file failed"
grep -q '|?|' "$_h2_out" && fail "H2: sort_good_pool_file injected '?': $(cat "$_h2_out")"
[ "$(grep -c '2606:4700::1' "$_h2_out")" = "1" ] || fail "H2: bracketed IPv6 duplicate kept: $(cat "$_h2_out")"

# H3: _fb_pool_remove drops ECMP-failed candidate
load _fb_pool_add
load _fb_pool_remove
_FB_POOL=""
_fb_pool_add "1.1.1.1:500" "HEL" "30" "0" "50000" "10"
_fb_pool_add "2.2.2.2:500" "HEL" "40" "0" "40000" "20"
_fb_pool_remove "1.1.1.1:500"
case "$_FB_POOL" in *"1.1.1.1:500"*) fail "H3: _fb_pool_remove kept failed candidate: $_FB_POOL" ;; *"2.2.2.2:500"*) ;; *) fail "H3: _fb_pool_remove dropped good candidate: $_FB_POOL" ;; esac

# H7: dns_cache_put deduplicates (host, type) so fresh answer wins before TTL expiry
(
	load dns_cache_get
	load dns_cache_put
	_h7_if="zzh7$$"
	rm -f "${WH_STATE_DIR}/warp-healer-dns.${_h7_if}"
	DNS_TTL_S=300; DNS_NEG_TTL_S=10; DNS_NA_TTL_S=300
	now_ts() { _NOW=1000; }
	dns_path_id() { echo "p1"; }
	dns_cache_put "$_h7_if" "api.example" "A" "1.1.1.1"
	dns_cache_put "$_h7_if" "api.example" "A" "2.2.2.2"
	_h7_val=$(dns_cache_get "$_h7_if" "api.example" "A") || fail "H7: dns_cache_get failed"
	[ "$_h7_val" = "2.2.2.2" ] || fail "H7: stale DNS entry shadowed fresh value: $_h7_val"
	rm -f "${WH_STATE_DIR}/warp-healer-dns.${_h7_if}"
) || exit 1

# H9: http:// upgrade strips :80 cleanly with userinfo and #fragment
load curl_test_dev
_h9_f="$T/h9_url"
rm -f "$_h9_f"
_HTTP_WARNED=0
CHECK_DELAY=0
MAX_HTTP_MS=0
PROBE_IFACE="wh_probe"
curl_dev_probe() { printf "%s" "$2" > "$_h9_f"; echo "204 0.1"; }
log_warp_healer() { :; }
curl_test_dev zzh9 "http://user:pw@example.org:80/a#frag" || fail "H9: curl_test_dev failed on userinfo+#frag"
_h9_url=$(cat "$_h9_f" 2>/dev/null || true)
[ "$_h9_url" = "https://user:pw@example.org/a#frag" ] || fail "H9: bad upgraded URL: $_h9_url"

# H10b: split_endpoint rejects bare IPv6 without brackets
if split_endpoint "2606:4700::1"; then
	fail "H10b: split_endpoint accepted bare IPv6 as host=$_EP_HOST port=$_EP_PORT"
fi

# H1: _select_best_of_worst rolls back when live partial checks score worse than current
_g_lock
load _select_best_of_worst
load eval_partial_checks_dev
_H1_CUR="1.1.1.1:2408"
_H1_PROBE=""
_H1_RB=""
PROBE_IFACE="wh_probe"
STOP_REQ=0
config_list_foreach() { [ "$2" = "checks" ] && { _eval_check_item "a.example"; _eval_check_item "b.example"; }; }
check_or_group() {
	if [ "$1" = "$PROBE_IFACE" ]; then return 0; fi
	case "$_H1_CUR:$2" in
		1.1.1.1:2408:a.example) return 0 ;;
		*) return 1 ;;
	esac
}
resolve_dev() { echo "$1"; }
get_wg_tool() { echo "awg"; }
setup_probe_iface() { return 0; }
cleanup_probe_iface() { return 0; }
_probe_clear_peer() { _H1_PROBE=""; return 0; }
probe_endpoint_handshake() { _H1_PROBE="$2:$3"; return 0; }
apply_endpoint_runtime() { _H1_CUR="$3:$4"; return 0; }
rollback_live_endpoint() { _H1_RB="$3"; _H1_CUR="$3"; return 0; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
normalize_nodes() { echo ""; }
ping_metrics_dev() { echo "30|0"; }
speed_or_cached() { echo "0"; }
log_warp_healer() { :; }
_FB_POOL=""
_fb_pool_add "2.2.2.2:500" "HEL" "25" "0" "50000" "15"
if _select_best_of_worst zzh1 cfg0 wg "1.1.1.1:2408" "0" "" "1" "disabled" ""; then
	_g_unlock; fail "H1: _select_best_of_worst committed worse live candidate"
fi
[ "$_H1_RB" = "1.1.1.1:2408" ] || { _g_unlock; fail "H1: _select_best_of_worst did not roll back (rb='$_H1_RB')"; }
# Dead-transport 0/N must not be selected
check_or_group() { return 1; }
_H1_LIVE=0
apply_endpoint_runtime() { _H1_LIVE=1; return 0; }
if _select_best_of_worst zzh1 cfg0 wg "1.1.1.1:2408" "0" "" "0" "disabled" ""; then
	_g_unlock; fail "M1: _select_best_of_worst selected 0/N candidate on dead transport"
fi
[ "$_H1_LIVE" -eq 0 ] || { _g_unlock; fail "M1: _select_best_of_worst applied 0/N candidate live"; }
_g_unlock

# Next iteration regressions: sort fails key, json_esc CR->space, _fb_pool_add signed int, eval_awg_profile run_speed=0
_f_in="$T/fails.in"; _f_out="$T/fails.out"
printf "1.1.1.1:500|HEL|20|0|2\n2.2.2.2:500|HEL|25|0|0\n" > "$_f_in"
sort_good_pool_file "$_f_in" "$_f_out" 8 || fail "fails sort failed"
[ "$(sed -n '1s/|.*//p' "$_f_out")" = "2.2.2.2:500" ] || fail "fails=2 beat fails=0: $(cat "$_f_out")"

load json_esc
_cr_out=$(json_esc "$(printf 'a\rb')")
[ "$_cr_out" = "a b" ] || fail "json_esc dropped CR instead of space: '$_cr_out'"

_FB_POOL=""
_fb_pool_add "3.3.3.3:500" "HEL" "30" "0" "10000" "--"
_fb_pool_add "3.3.3.3:2408" "HEL" "20" "0" "10000" "1-2"
case "$_FB_POOL" in *"3.3.3.3:500"*) ;; *) fail "_fb_pool_add broke on malformed score: $_FB_POOL" ;; esac

load eval_awg_profile
_EV_SPD_CALLED=0
PROBE_IFACE="wh_probe"
STOP_REQ=0
_OVR_JC=4; _OVR_JMIN=40; _OVR_JMAX=70; _OVR_I1=""; _OVR_I2=""; _OVR_I3=""; _OVR_I4=""; _OVR_I5=""
setup_probe_iface() { return 0; }
_probe_awg_unsafe_reuse() { return 1; }
awg_has_cps_realloc_bug() { return 1; }
awg() { return 0; }
_probe_clear_peer() { return 0; }
probe_endpoint_handshake() { return 0; }
get_trace_colo() { echo "HEL"; }
node_status() { return 0; }
normalize_nodes() { echo ""; }
check_iface_strict() { _EV_RUN_SPD="$5"; return 0; }
ping_avg_ms_dev() { echo "30"; }
speed_kbps_dev() { _EV_SPD_CALLED=1; echo "50000"; }
eval_awg_profile zzev cfg0 all disabled "" 1.1.1.1 500 1 0 1 0 || fail "eval_awg_profile run_speed=0 failed"
[ "$_EV_SPD_CALLED" -eq 0 ] && [ "${_EV_RUN_SPD:-}" = "0" ] && [ "$_EVAL_SPEED_KBPS" -eq 0 ] || fail "eval_awg_profile run_speed=0 still ran speed test (called=$_EV_SPD_CALLED arg=${_EV_RUN_SPD:-} spd=$_EVAL_SPEED_KBPS)"

# --- Review regressions (SEC-1/2/4, HEAL-1..7, IMP-1/2, REL-1/4, TEST-1) ----
# SEC-2: undocumented third-party relay must be absent from daemon
grep -q "edge-client-api\.vercel\.app" "$SRC" && fail "SEC-2: third-party relay URL still present"

# SEC-1: LuCI renders rawLog via createTextNode (self.txt), never raw innerHTML string
_JS_SRC="$(dirname "$0")/../rootfs/www/luci-static/resources/view/warp-healer/warp-healer.js"
if [ -f "$_JS_SRC" ]; then
	grep -q 'self\.txt(rawLog' "$_JS_SRC" || fail "SEC-1: warp-healer.js must wrap rawLog in self.txt()"
	grep -q "E('pre'.*rawLog ||" "$_JS_SRC" && ! grep -q "self\.txt(rawLog" "$_JS_SRC" && fail "SEC-1: rawLog passed raw to E('pre')"
fi

# SEC-1 & SEC-4: ensure_probe_account must not log raw response body, must use curl -K -, and skip non-WARP tunnels
(
	load _classify_reg_error
	load url_host_of
	load is_valid_b64_key
	load is_valid_ipv4
	load is_valid_ipv6
	load read_reg_cooldown
	load record_reg_failure
	load read_probe_acct_file
	load ensure_probe_account
	CF_REG_URL="https://api.devices.cloudflare.com/v0a4005/reg"
	CF_REG_URLS="$CF_REG_URL"
	CF_REG_RESOLVE_IPS=""
	CF_WARP_PEER_PUB="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
	CF_REG_UA="test"
	CF_REG_VERSION="test"
	PROBE_ACCT="$T/reg.acct"
	REG_COOLDOWN_FILE="$T/reg.cd"
	STOP_REQ=0
	PROBE_IFACE="wh_probe"
	_REG_LOGS=""
	log_warp_healer() { _REG_LOGS="${_REG_LOGS}
$1"; }
	jsonfilter() {
		local _q="$2"
		case "$_q" in
			'@.id') echo "id1" ;;
			'@.token') echo "secret_tok_999" ;;
			'@.config.peers[0].public_key') echo "$CF_WARP_PEER_PUB" ;;
			'@.config.interface.addresses.v4') echo "172.16.0.2/32" ;;
			'@.config.interface.addresses.v6') echo "2606:4700::2/128" ;;
		esac
	}
	now_ts
	_SEC4_NOW="$_NOW"
	awg() {
		case "$1:$2:$3" in
			genkey:*) echo "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" ;;
			pubkey:*) echo "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=" ;;
			show:interfaces:*) echo "nonwarp0" ;;
			show:nonwarp0:peers) echo "OTHER_NON_WARP_PEER_KEY=" ;;
			show:nonwarp0:latest-handshakes) printf 'OTHER_NON_WARP_PEER_KEY=\t%s\n' "$_SEC4_NOW" ;;
		esac
	}
	wg() { return 0; }
	iface_is_up() { return 0; }
	get_wg_tool() { echo "awg"; }
	_REG_NONWARP_USED=0
	curl() {
		case "$*" in *"--interface nonwarp0"*) _REG_NONWARP_USED=1 ;; esac
		printf '<img src=x onerror=alert(1)>\n500'
	}
	ensure_probe_account awg && fail "SEC-1: HTTP 500 registration must fail"
	case "$_REG_LOGS" in *"<img"*|*"onerror"*) fail "SEC-1: raw HTML response leaked to log: $_REG_LOGS" ;; esac
	[ "$_REG_NONWARP_USED" -eq 0 ] || fail "SEC-4: registration leaked through non-WARP tunnel"
	# Verify PATCH passes Authorization via stdin (-K -), never argv
	rm -f "$T/patch.argv" "$T/patch.stdin"
	curl() {
		case "$*" in
			*"-X PATCH"*)
				printf "%s" "$*" > "$T/patch.argv"
				cat > "$T/patch.stdin"
				return 0
				;;
			*)
				printf '{"id":"id1","token":"secret_tok_999","config":{"peers":[{"public_key":"%s"}],"interface":{"addresses":{"v4":"172.16.0.2/32","v6":"2606:4700::2/128"}}}}\n200' "$CF_WARP_PEER_PUB"
				;;
		esac
	}
	rm -f "$REG_COOLDOWN_FILE" "$PROBE_ACCT"
	ensure_probe_account awg || fail "SEC-4: valid registration failed"
	_PATCH_ARGV=$(cat "$T/patch.argv" 2>/dev/null || true)
	_PATCH_STDIN=$(cat "$T/patch.stdin" 2>/dev/null || true)
	case "$_PATCH_ARGV" in *"secret_tok_999"*) fail "SEC-4: bearer token leaked in curl argv: $_PATCH_ARGV" ;; esac
	case "$_PATCH_ARGV" in *"-K -"*) ;; *) fail "SEC-4: curl PATCH did not use -K -" ;; esac
	case "$_PATCH_STDIN" in *"Authorization: Bearer secret_tok_999"*) ;; *) fail "SEC-4: bearer token missing from -K - stdin" ;; esac
	# HIGH-3: hostile reg_tok with quote/newline or reg_id with path traversal must be rejected before curl -K -
	jsonfilter() {
		case "$2" in
			'@.id') echo "id1" ;;
			'@.token') printf 'bad"\noutput = "/tmp/pwned' ;;
			'@.config.peers[0].public_key') echo "$CF_WARP_PEER_PUB" ;;
			'@.config.interface.addresses.v4') echo "172.16.0.2/32" ;;
			'@.config.interface.addresses.v6') echo "2606:4700::2/128" ;;
		esac
	}
	rm -f "$REG_COOLDOWN_FILE" "$PROBE_ACCT" "$T/patch.argv"
	ensure_probe_account awg && fail "HIGH-3: hostile reg_tok was not rejected"
	[ ! -f "$T/patch.argv" ] || fail "HIGH-3: curl PATCH invoked with hostile reg_tok"
) || exit 1

# HEAL-1 & HIGH-2 (Scenario F): speed.cloudflare.com HTTP 429 backs off across BOTH speed_test_dev AND direct speed_kbps_dev / speed_or_cached
(
	load _speed_err_active
	load _speed_err_record
	load speed_floor_for_check
	load speed_kbps_dev
	load speed_or_cached
	load speed_test_dev
	load check_iface_strict
	load _eval_check_item
	load check_or_group
	CHECK_DELAY=1
	MIN_SPEED_KBPS=5000
	DRY_RUN=0
	PROBE_IFACE="wh_probe"
	_PROBE_USE_CHECKS=0
	_SPD_CALLS=0
	rm -f "${WH_STATE_DIR}/warp-healer-speed-err" "$T/spd.calls"
	resolve_dev() { echo "$1"; }
	speed_baseline_get() { echo ""; }
	speed_check_mark() { :; }
	speed_baseline_update() { :; }
	get_cached_speed_for_iface() { echo ""; }
	get_speed_age_for_iface() { echo ""; }
	url_host_is_ip() { return 0; }
	log_warp_healer() { :; }
	_speed_probe_once() { echo 1 >> "$T/spd.calls"; return 3; }
	config_list_foreach() { [ "$2" = "checks" ] && _eval_check_item "ok.example"; }
	run_parsed_check() { return 0; }
	check_iface_strict zzheal1 sec all 1 1 0 "1.1.1.1:500" || fail "HEAL-1: HTTP 429 on speed test failed healthy tunnel"
	_SPD_CALLS=$(wc -l < "$T/spd.calls" 2>/dev/null | tr -d ' \n')
	[ "${_SPD_CALLS:-0}" -eq 1 ] || fail "HEAL-1: HTTP 429 retried immediately (${_SPD_CALLS:-0} calls)"
	[ -f "${WH_STATE_DIR}/warp-healer-speed-err" ] || fail "HEAL-1: HTTP 429 did not arm speed-err backoff"
	# Direct callers (speed_kbps_dev, speed_or_cached) and repeat check_iface_strict must obey backoff
	check_iface_strict zzheal1 sec all 1 1 0 "1.1.1.1:500" || fail "HEAL-1: backoff check failed"
	speed_kbps_dev zzheal1 >/dev/null 2>&1 && fail "HIGH-2: speed_kbps_dev bypassed speed-err backoff"
	speed_or_cached zzheal1 zzheal1 "1.1.1.1:500" >/dev/null 2>&1 || true
	_SPD_CALLS=$(wc -l < "$T/spd.calls" 2>/dev/null | tr -d ' \n')
	[ "${_SPD_CALLS:-0}" -eq 1 ] || fail "HIGH-2: direct speed callers bypassed backoff (${_SPD_CALLS:-0} calls)"
) || exit 1

# HEAL-3 & HEAL-4 (Scenarios C & H): unreachable site or high RTT must NOT trigger AWG sweep or thrash live switches
(
	load target_recovery
	load budget_window_secs
	load process_section
	_H3_IF="zzh3$$"
	_H3_SWEEPS=0
	_H3_LIVE_APPLIES=0
	_PROCESSED_IFACES=""; DRY_RUN=0; STOP_REQ=0; _PASS_NUM=1; _PASS_HAS_ALL_TR=0; _PASS_HAS_ALL_ACT=0
	_PASS_ACTION_LIST=""; IFACE_UP_GRACE_S=0; MAX_SWITCHES_HOUR=4; CHECK_DELAY=1; DELAY_AVG=150
	CF_WARP_PEER_PUB="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
	WARP_SUBNETS="8.6.112 8.34.70 8.34.146 8.35.211"
	PRIMARY_PORTS="2408 500"
	PROBE_IFACE="wh_probe"
	config_get() {
		case "$3" in
			iface) eval "$1=\"\$_H3_IF\"" ;;
			node_mode) eval "$1=\"disabled\"" ;;
			awg_autotune) eval "$1=\"1\"" ;;
			*) eval "$1=\"\${4:-}\"" ;;
		esac
	}
	config_list_foreach() { :; }
	uci() {
		case "$*" in *".public_key"*) echo "$CF_WARP_PEER_PUB" ;; *) return 1 ;; esac
	}
	get_wg_section() { echo "zzh3_wg"; }
	get_wg_proto() { echo "amneziawg"; }
	get_wg_tool() { echo "awg"; }
	resolve_dev() { echo "$_H3_IF"; }
	section_has_checks() { return 0; }
	stop_watchdog() { :; }
	start_watchdog() { :; }
	_setup_live_probe_rule() { :; }
	_cleanup_live_probe_rule() { :; }
	awg() { printf '%s\t1.1.1.1:2408\n' "$CF_WARP_PEER_PUB"; }
	drain_drop_queue() { :; }
	refresh_status_pool_json() { :; }
	clear_manual_grace() { :; }
	manual_grace_remaining() { echo "0"; }
	hourly_switch_limit_reached() { return 1; }
	should_run_periodic_speed() { return 1; }
	sleep_interruptible() { return 0; }
	restore_verified() { return 1; }
	setup_probe_iface() { return 0; }
	cleanup_probe_iface() { :; }
	_probe_clear_peer() { :; }
	endpoint_is_damped() { return 1; }
	colo_is_damped() { return 1; }
	record_probe_result() { :; }
	subnet_queue_weighted() { echo "$1"; }
	shuffle_words() { echo "$1"; }
	record_cached_failure() { :; }
	probe_endpoint_handshake() { [ "$2" != "9.9.9.9" ]; }
	get_trace_colo() { echo "HEL"; }
	node_status() { return 0; }
	ping_metrics_dev() { echo "180|0"; }
	ping_avg_ms_dev() { echo "180"; }
	speed_or_cached() { echo "50000"; }
	log_warp_healer() { :; }
	write_status() { _H3_ST="$2"; }
	apply_endpoint_runtime() { _H3_LIVE_APPLIES=$((_H3_LIVE_APPLIES + 1)); return 0; }
	auto_awg_sweep() { _H3_SWEEPS=$((_H3_SWEEPS + 1)); return 1; }
	# Scenario C: alive tunnel, target fails everywhere -> 0 live switches, 0 AWG sweeps
	check_iface_strict() { _SPEED_FAILED=0; _RTT_FAILED=0; _CHK_LAST_FAIL="down.example"; return 1; }
	process_section "cfg0" || fail "HEAL-3: process_section failed"
	[ "$_H3_LIVE_APPLIES" -eq 0 ] || fail "HEAL-3: switched live endpoint on globally down site ($_H3_LIVE_APPLIES)"
	[ "$_H3_SWEEPS" -eq 0 ] || fail "HEAL-3: triggered AWG sweep when handshakes worked ($_H3_SWEEPS)"
	# Scenario H: alive tunnel, all endpoints 180ms (>150ms) -> 0 live switches, 0 AWG sweeps
	rm -f "${WH_STATE_DIR}/warp-healer-target-budget-${_H3_IF}"
	_PROCESSED_IFACES=""
	check_iface_strict() {
		if [ "$1" = "$PROBE_IFACE" ]; then return 0; fi
		_SPEED_FAILED=0; _RTT_FAILED=1; _CHK_LIVE_RTT="180"; _CHK_LAST_FAIL="1.1.1.1"; return 1
	}
	process_section "cfg0" || fail "HEAL-4: process_section high RTT failed"
	[ "$_H3_LIVE_APPLIES" -eq 0 ] || fail "HEAL-4: switched live endpoint when probe RTT was also 180ms ($_H3_LIVE_APPLIES)"
	[ "$_H3_SWEEPS" -eq 0 ] || fail "HEAL-4: triggered AWG sweep on high RTT ($_H3_SWEEPS)"
) || exit 1

# HEAL-2 (Scenario B): dead live endpoint + failing user site keeps first working live candidate without rollback to dead
(
	load process_section
	_H2_IF="zzh2$$"
	_H2_CUR="9.9.9.9:2408"
	_H2_APPLIES=0
	_H2_ROLLBACKS=0
	_H2_SWEEPS=0
	_PROCESSED_IFACES=""; DRY_RUN=0; STOP_REQ=0; _PASS_NUM=1; _PASS_HAS_ALL_TR=0; _PASS_HAS_ALL_ACT=0
	_PASS_ACTION_LIST=""; IFACE_UP_GRACE_S=0; MAX_SWITCHES_HOUR=4
	CF_WARP_PEER_PUB="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
	WARP_SUBNETS="8.6.112"
	PRIMARY_PORTS="2408"
	EXTENDED_PORTS="854"
	PROBE_IFACE="wh_probe"
	config_get() {
		case "$3" in
			iface) eval "$1=\"\$_H2_IF\"" ;;
			node_mode) eval "$1=\"disabled\"" ;;
			awg_autotune) eval "$1=\"1\"" ;;
			*) eval "$1=\"\${4:-}\"" ;;
		esac
	}
	config_list_foreach() { :; }
	uci() {
		case "$*" in *".public_key"*) echo "$CF_WARP_PEER_PUB" ;; *) return 1 ;; esac
	}
	get_wg_section() { echo "zzh2_wg"; }
	get_wg_proto() { echo "amneziawg"; }
	get_wg_tool() { echo "awg"; }
	resolve_dev() { echo "$_H2_IF"; }
	section_has_checks() { return 0; }
	stop_watchdog() { :; }
	start_watchdog() { :; }
	_setup_live_probe_rule() { :; }
	_cleanup_live_probe_rule() { :; }
	awg() { printf '%s\t%s\n' "$CF_WARP_PEER_PUB" "$_H2_CUR"; }
	drain_drop_queue() { :; }
	refresh_status_pool_json() { :; }
	clear_manual_grace() { :; }
	should_run_periodic_speed() { return 1; }
	try_rebind_udp_port() { _REBIND_BASIC_OK=0; return 1; }
	_setup_search_probe() { return 0; }
	reset_probes_log() { :; }
	init_iface_cache() { :; }
	collect_other_iface_ips() { echo ""; }
	cache_tmp_file_for() { echo "$T/h2_cache"; }
	try_cached_endpoints() { return 1; }
	cleanup_probe_iface() { :; }
	_probe_clear_peer() { :; }
	record_probe_result() { :; }
	subnet_queue_weighted() { echo "$1"; }
	shuffle_words() { echo "$1"; }
	record_cached_failure() { :; }
	probe_endpoint_handshake() { [ "$2" != "9.9.9.9" ]; }
	ping_metrics_dev() { echo "30|0"; }
	speed_kbps_dev() { echo "50000"; }
	speed_or_cached() { echo "50000"; }
	get_cached_speed_for_iface() { echo ""; }
	commit_endpoint_uci() { :; }
	record_switch() { :; }
	save_good_endpoint() { :; }
	log_warp_healer() { :; }
	write_status() { _H2_ST="$2"; _H2_EP="$3"; }
	_select_best_of_worst() { return 1; }
	auto_awg_sweep() { _H2_SWEEPS=$((_H2_SWEEPS + 1)); return 1; }
	# 9.9.9.9 is dead; any 8.6.112.* restores Cloudflare trace, while user site fails everywhere
	get_trace_colo() {
		[ "$1" = "$PROBE_IFACE" ] && { echo "HEL"; return 0; }
		case "$_H2_CUR" in 9.9.9.9:*) return 1 ;; *) echo "HEL"; return 0 ;; esac
	}
	node_status() { return 0; }
	check_iface_strict() {
		[ "$1" = "$PROBE_IFACE" ] && return 0
		_CHK_LAST_FAIL="down.example"
		return 1
	}
	_apply_and_verify_candidate() { _H2_APPLIES=$((_H2_APPLIES + 1)); _H2_CUR="$7:$8"; return 1; }
	rollback_live_endpoint() { _H2_ROLLBACKS=$((_H2_ROLLBACKS + 1)); _H2_CUR="$3"; return 0; }
	process_section "cfg0" || fail "HEAL-2: dead-transport recovery failed"
	[ "$_H2_APPLIES" -eq 1 ] || fail "HEAL-2: expected 1 live switch, got $_H2_APPLIES"
	[ "$_H2_ROLLBACKS" -eq 0 ] || fail "HEAL-2: rolled back to dead endpoint ($_H2_ROLLBACKS times)"
	[ "$_H2_SWEEPS" -eq 0 ] || fail "HEAL-2: triggered AWG sweep after transport restored ($_H2_SWEEPS)"
	[ "$_H2_ST" = "fallback" ] || fail "HEAL-2: expected fallback status, got $_H2_ST"
	case "$_H2_EP" in 8.6.112.*:2408) ;; *) fail "HEAL-2: did not keep restored endpoint ($_H2_EP)" ;; esac
) || exit 1

# HEAL-6 (Scenario D): reset_all_backoffs clears search-backoff, target-budget, speed-err, damped
: > "${WH_STATE_DIR}/warp-healer-search-backoff-zzd"
: > "${WH_STATE_DIR}/warp-healer-target-budget-zzd"
: > "${WH_STATE_DIR}/warp-healer-speed-err"
: > "${WH_STATE_DIR}/warp-healer-damped.zzd"
reset_all_backoffs
[ ! -e "${WH_STATE_DIR}/warp-healer-search-backoff-zzd" ] && \
[ ! -e "${WH_STATE_DIR}/warp-healer-target-budget-zzd" ] && \
[ ! -e "${WH_STATE_DIR}/warp-healer-speed-err" ] && \
[ ! -e "${WH_STATE_DIR}/warp-healer-damped.zzd" ] || fail "HEAL-6: reset_all_backoffs left files behind"

# HEAL-7 (Scenario I): non-WARP WireGuard interface must be refused without touching it
(
	load process_section
	_H7_IF="zznonwarp$$"
	_H7_ST=""; _H7_MSG=""
	_PROCESSED_IFACES=""; DRY_RUN=0; STOP_REQ=0
	CF_WARP_PEER_PUB="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
	stop_watchdog() { :; }
	start_watchdog() { :; }
	config_get() { [ "$3" = "iface" ] && eval "$1=\"\$_H7_IF\"" || eval "$1=\"\${4:-}\""; }
	config_list_foreach() { :; }
	get_wg_section() { echo "zznonwarp_wg"; }
	get_wg_proto() { echo "wireguard"; }
	get_wg_tool() { echo "wg"; }
	uci() { echo "OTHER_PEER_NOT_CLOUDFLARE_WARP="; }
	log_warp_healer() { :; }
	write_status() { _H7_ST="$2"; _H7_MSG="$7"; }
	process_section "cfg0" && fail "HEAL-7: accepted non-WARP WireGuard interface"
	[ "$_H7_ST" = "error" ] && [ "$_H7_MSG" = "Not a Cloudflare WARP interface" ] || fail "HEAL-7: wrong status ($_H7_ST / $_H7_MSG)"
) || exit 1

# HEAL-5, CRIT-4 & MED-2: WAN host route on live + wh_probe (including multipath nexthop) and skips nohostroute=1
(
	load _wan_default_gw_for_dev
	load _ensure_endpoint_wan_route
	load _ensure_probe_wan_route
	load _cleanup_probe_wan_route
	_H5_IPS=""
	_H5_DELS=""
	PROBE_EPROUTE_FILE="$T/probe.eproute"
	_PROBE_CUR_IFACE="wg0"
	uci() { echo "0"; }
	get_wan_bypass_devs() { echo "wan"; }
	awg() { echo "wg0"; }
	wg() { echo "wg0"; }
	ip() {
		case "$*" in
			*"route get 8.39.204.143"*) echo "8.39.204.143 dev wg0 src 172.16.0.2" ;;
			*"route show default"*) printf 'default\n\tnexthop via 100.117.128.1 dev wan weight 1\n\tnexthop via 192.168.8.1 dev wan2 weight 1\n' ;;
			*"route replace"*) _H5_IPS="$*" ;;
			*"route del"*) _H5_DELS="$*" ;;
		esac
	}
	_ensure_endpoint_wan_route wg0 8.39.204.143 ""
	case "$_H5_IPS" in *"route replace 8.39.204.143/32 via 100.117.128.1 dev wan"*) ;; *) fail "HEAL-5: missing multipath WAN route: $_H5_IPS" ;; esac
	_H5_IPS=""
	_ensure_probe_wan_route 8.39.204.143
	case "$_H5_IPS" in *"route replace 8.39.204.143/32 via 100.117.128.1 dev wan"*) ;; *) fail "CRIT-4: missing wh_probe WAN route: $_H5_IPS" ;; esac
	_cleanup_probe_wan_route
	case "$_H5_DELS" in *"route del 8.39.204.143/32"*) ;; *) fail "CRIT-4: _cleanup_probe_wan_route did not delete probe route: $_H5_DELS" ;; esac
	_H5_IPS=""
	uci() { echo "1"; }
	_ensure_endpoint_wan_route wg0 8.39.204.144 ""
	[ -z "$_H5_IPS" ] || fail "HEAL-5: modified route despite nohostroute=1: $_H5_IPS"
) || exit 1

# IMP-1 (Scenario E) & IMP-2: _commit_verified_switch must not arm auto-polish; Stage 2 never drops Jc below 4
(
	load _commit_verified_switch
	_IMP_IF="zzimp$$"
	_DEFER_VERIFY_MARK=0; _SWITCH_REASON="search"; _RUNTIME_ONLY=0
	commit_endpoint_uci() { :; }
	ping_metrics_dev() { echo "30|0"; }
	speed_kbps_dev() { echo "50000"; }
	speed_check_mark() { :; }
	speed_baseline_update() { :; }
	record_switch() { :; }
	clear_manual_grace() { :; }
	save_good_endpoint() { :; }
	mark_verified() { :; }
	write_status() { :; }
	_commit_verified_switch "$_IMP_IF" "$_IMP_IF" zzwg 1.1.1.1 2408 "1.1.1.1:2408" HEL
	[ ! -e "${WH_STATE_DIR}/warp-healer-polish.${_IMP_IF}" ] || fail "IMP-1: _commit_verified_switch armed auto-polish"
	if grep -q 'for try_jc in 2 3 ' "$SRC"; then fail "IMP-2: Stage 2 still tries Jc=2/3 below recommended 4"; fi
) || exit 1

# REL-1 & REL-4: .processing flag preserves mid-pass click; clear_pending_action_flags 1 keeps restore-awg; unknown kmod fails safe
: > "${WH_STATE_DIR}/warp-healer-trigger.zzrel1.processing"
has_pending_action_flags && fail "REL-1: .processing file falsely counted as new pending flag"
: > "${WH_STATE_DIR}/warp-healer-trigger.zzrel1"
has_pending_action_flags || fail "REL-1: fresh click during .processing missed"
rm -f "${WH_STATE_DIR}/warp-healer-trigger.zzrel1" "${WH_STATE_DIR}/warp-healer-trigger.zzrel1.processing"

: > "${WH_STATE_DIR}/warp-healer-trigger.zzrel4"
: > "${WH_STATE_DIR}/warp-healer-restore-awg.zzrel4"
clear_pending_action_flags 1
[ ! -e "${WH_STATE_DIR}/warp-healer-trigger.zzrel4" ] || fail "REL-4: online flag not cleared"
[ -f "${WH_STATE_DIR}/warp-healer-restore-awg.zzrel4" ] || fail "REL-4: offline restore-awg flag wiped during no_inet"
rm -f "${WH_STATE_DIR}/warp-healer-restore-awg.zzrel4"

(
	load awg_has_cps_realloc_bug
	_AWG_CPS_BUG_FOUND=""
	_awg_kmod_version() { return 1; }
	awg_supports_i_tags() { return 0; }
	awg_supports_padding() { return 0; }
	awg_has_cps_realloc_bug || fail "REL-4: unknown kmod with I-tags must fail safe (CPS guard ON)"
) || exit 1

# CRIT-1 & HIGH-4: orphaned *.processing cleanup + strict _has_flag / _rm_flag mid-pass isolation
(
	_f="${WH_STATE_DIR}/warp-healer-use-endpoint.zzc1"
	printf '1.1.1.1:2408\n' > "${_f}.processing"
	printf '2.2.2.2:500\n' > "$_f"
	_IN_DAEMON_PASS=1
	_has_flag "$_f" || fail "HIGH-4: _has_flag missed .processing during pass"
	_read_flag "$_f"
	[ "$_FLAG_VAL" = "1.1.1.1:2408" ] || fail "HIGH-4: _read_flag read wrong value: $_FLAG_VAL"
	_rm_flag "$_f"
	[ ! -e "${_f}.processing" ] || fail "HIGH-4: _rm_flag left .processing behind"
	[ -f "$_f" ] || fail "HIGH-4: _rm_flag destroyed fresh mid-pass click"
	_has_flag "$_f" && fail "HIGH-4: _has_flag matched un-claimed bare flag mid-pass"
	: > "${WH_STATE_DIR}/warp-healer-force-switch.__ALL__.processing"
	_cleanup_processing_flags
	[ ! -e "${WH_STATE_DIR}/warp-healer-force-switch.__ALL__.processing" ] || fail "CRIT-1: orphaned __ALL__.processing survived cleanup"
	rm -f "$_f"
) || exit 1

# CRIT-2: restore-awg during no_inet must NOT busy-loop daemon_idle_sleep
: > "${WH_STATE_DIR}/warp-healer-was-noinet"
: > "${WH_STATE_DIR}/warp-healer-restore-awg.zzc2"
has_pending_action_flags && fail "CRIT-2: restore-awg woke idle sleep during no_inet (busy-loop)"
rm -f "${WH_STATE_DIR}/warp-healer-was-noinet"
has_pending_action_flags || fail "CRIT-2: restore-awg did not trigger after Internet returned"
rm -f "${WH_STATE_DIR}/warp-healer-restore-awg.zzc2"

# CRIT-3 & HIGH-1: verify_live_after_switch stops after 1 attempt with node_mode=disabled; try_cached_endpoints keeps restored tunnel
(
	load verify_live_after_switch
	load try_cached_endpoints
	_C3_REHASH=0; _C3_RB=0
	STOP_REQ=0; DRY_RUN=0; _LIVE_WAS_DEAD=1; _LAST_STATIC_PORT=""; _LAST_PORT_CHANGE=""; _LAST_HS_AGE=""
	resolve_dev() { echo "$1"; }
	_format_node_reject_reason() { echo ""; }
	normalize_nodes() { echo "$1"; }
	node_status() { return 0; }
	get_trace_colo() { echo "HEL"; }
	check_iface_strict() { _CHK_LAST_FAIL="down.example"; return 1; }
	apply_endpoint_runtime() { _C3_REHASH=$((_C3_REHASH + 1)); return 0; }
	log_warp_healer() { :; }
	verify_live_after_switch zzc3 sec all disabled "" wg0 1.2.3.4 2408 && fail "HIGH-1: unexpected pass"
	[ "$_C3_REHASH" -eq 0 ] || fail "HIGH-1: verify_live_after_switch burned $_C3_REHASH rehashes with node_mode=disabled"

	# try_cached_endpoints with live_basic_ok=0 keeps first working candidate (rc=2) with 0 rollbacks
	_cfile="$T/c3.cache"
	printf '1.2.3.4:2408|HEL|25|0|0\n' > "$_cfile"
	printf '100|9.9.9.9:2408|HEL|4|40|70||||||0\n' > "${WH_STATE_DIR}/warp-healer-goodstate.zzc3"
	init_iface_cache() { :; }
	cache_tmp_file_for() { echo "$_cfile"; }
	endpoint_is_damped() { return 1; }
	_probe_clear_peer() { :; }
	probe_endpoint_handshake() { return 0; }
	record_probe_result() { :; }
	_fb_pool_add() { :; }
	_fb_pool_remove() { :; }
	check_iface_strict() { [ "$1" = "wh_probe" ] && return 0; _CHK_LAST_FAIL="down.example"; return 1; }
	_apply_and_verify_candidate() { return 1; }
	commit_endpoint_uci() { :; }
	record_switch() { :; }
	save_good_endpoint() { :; }
	goodstate_file_for() { echo "${WH_STATE_DIR}/warp-healer-goodstate.$1"; }
	rollback_live_endpoint() { _C3_RB=$((_C3_RB + 1)); return 0; }
	_rc=0
	try_cached_endpoints zzc3 sec all disabled "" wg0 awg "9.9.9.9:2408" 0 "" 0 || _rc=$?
	[ "$_rc" -eq 2 ] || fail "CRIT-3: try_cached_endpoints expected rc=2, got $_rc"
	[ "$_C3_RB" -eq 0 ] || fail "CRIT-3: try_cached_endpoints rolled back to dead endpoint ($_C3_RB)"
	[ ! -f "${WH_STATE_DIR}/warp-healer-goodstate.zzc3" ] || fail "MED-1: dead goodstate was not cleared after HEAL-2"
) || exit 1

# HIGH-5: commit_endpoint_uci honors _NO_UCI_COMMIT=1
(
	load commit_endpoint_uci
	_H5_UCI=0
	uci() { _H5_UCI=$((_H5_UCI + 1)); return 0; }
	_NO_UCI_COMMIT=1
	commit_endpoint_uci wg0 "network.wg0" "1.2.3.4" "2408"
	[ "$_H5_UCI" -eq 0 ] || fail "HIGH-5: commit_endpoint_uci touched UCI despite _NO_UCI_COMMIT=1"
) || exit 1

# HIGH-6 (Scenario G): OR-group symmetry and check_logic=all non-quality check behind RTT failure
(
	load check_or_group
	load _eval_check_item
	load check_iface_strict
	resolve_dev() { echo "$1"; }
	log_warp_healer() { :; }
	PROBE_IFACE="wh_probe"; _PROBE_USE_CHECKS=1
	run_parsed_check() {
		case "$2" in
			1.1.1.1) _PING_FAIL_RTT=1; _PING_LAST_RTT=180; _PING_FAIL_TARGET="1.1.1.1"; return 1 ;;
			8.8.8.8|https://blocked.example) _PING_FAIL_RTT=0; return 1 ;;
			*) return 0 ;;
		esac
	}
	config_list_foreach() { [ "$2" = "checks" ] && _eval_check_item "1.1.1.1 | 8.8.8.8"; }
	check_iface_strict zzg sec all 1 0 && fail "HIGH-6: OR group unexpectedly passed"
	[ "$_RTT_FAILED" -eq 1 ] || fail "HIGH-6: '1.1.1.1 | 8.8.8.8' lost _RTT_FAILED"
	config_list_foreach() { [ "$2" = "checks" ] && _eval_check_item "8.8.8.8 | 1.1.1.1"; }
	check_iface_strict zzg sec all 1 0 && fail "HIGH-6: reversed OR group unexpectedly passed"
	[ "$_RTT_FAILED" -eq 1 ] || fail "HIGH-6: '8.8.8.8 | 1.1.1.1' was asymmetric"
	config_list_foreach() {
		if [ "$2" = "checks" ]; then
			_eval_check_item "1.1.1.1"
			_eval_check_item "https://blocked.example"
		fi
	}
	check_iface_strict zzg sec all 1 0 && fail "HIGH-6: all-mode unexpectedly passed"
	[ "$_RTT_FAILED" -eq 0 ] || fail "HIGH-6: check_logic=all misclassified unreachable 2nd site as _RTT_FAILED=1"
) || exit 1

# HIGH-7: restore_verified force=1 stays on goodstate instead of reverting to broken trial profile
(
	load restore_verified
	_H7_APPLIES=0
	DRY_RUN=0; _NO_UCI_COMMIT=0
	_gs="${WH_STATE_DIR}/warp-healer-goodstate.zzh7f"
	printf '100|1.1.1.1:2408|HEL|4|40|70||||||0\n' > "$_gs"
	goodstate_file_for() { echo "$_gs"; }
	current_state_matches() { return 1; }
	network_has_pending_changes() { return 1; }
	get_wg_tool() { echo "awg"; }
	awg() { printf 'k\t2.2.2.2:500\n'; }
	read_live_awg_tuple() { echo "9|90|180||||||0"; }
	awg_has_cps_realloc_bug() { return 1; }
	format_awg_desc() { echo "desc"; }
	log_warp_healer() { :; }
	apply_awg_params() { _H7_APPLIES=$((_H7_APPLIES + 1)); return 0; }
	check_iface_strict() { return 1; }
	restore_verified zzh7f wg0 sec all 1 && fail "HIGH-7: expected restore_verified fail"
	[ "$_H7_APPLIES" -eq 1 ] || fail "HIGH-7: force=1 rolled back to broken trial profile ($_H7_APPLIES applies)"
	rm -f "$_gs" "${WH_STATE_DIR}/warp-healer-restore-fail.zzh7f"
) || exit 1

# MED-4 & MED-8: check_internet IPv6 fallback + strict endpoint validation against bracket/multiline injection
(
	load check_internet
	CHECK_INET1="8.8.8.8"; CHECK_INET2="1.1.1.1"
	ping_inet_target() { return 1; }
	get_wan_bypass_devs() { [ "$1" = "6" ] && echo "wan6" || echo ""; }
	curl() {
		case "$*" in *"2606:4700:4700::1111"*) printf "200" ;; *) printf "000" ;; esac
	}
	log_warp_healer() { :; }
	check_internet || fail "MED-4: IPv6-only WAN HTTPS fallback failed"

	is_valid_endpoint "[::1]]junk]:443" && fail "MED-8: is_valid_endpoint accepted bracket junk"
	split_endpoint "[::1]]junk]:443" && fail "MED-8: split_endpoint accepted bracket junk"
	is_valid_endpoint "$(printf '1.2.3.4\n5:443')" && fail "MED-8: is_valid_endpoint accepted multiline"
	:
) || exit 1

echo "OK: switch cap, manual grace, tail-drop burst, dynamic probe table, and tcp check passed"