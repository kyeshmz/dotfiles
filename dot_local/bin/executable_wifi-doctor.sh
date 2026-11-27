#!/usr/bin/env bash
# wifi-doctor — diagnose macOS Wi-Fi / public-network (captive portal) failures.
#
# Usage:
#   wifi-doctor.sh              # read-only diagnosis
#   wifi-doctor.sh --logs       # also show recent Wi-Fi association/disassociation events
#   wifi-doctor.sh --open       # open the portal probe pages in your browser
#   wifi-doctor.sh --clear-dns  # remove custom DNS from the Wi-Fi service (asks for sudo)
#
# Run this while connected to the network that is failing.
set -uo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "wifi-doctor: macOS only (uses airportd/networksetup/ipconfig)." >&2
  exit 1
fi

SHOW_LOGS=0
OPEN_PORTAL=0
CLEAR_DNS=0
for arg in "$@"; do
  case "$arg" in
    --logs) SHOW_LOGS=1 ;;
    --open) OPEN_PORTAL=1 ;;
    --clear-dns) CLEAR_DNS=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ -t 1 ]]; then
  B=$'\033[1m'; D=$'\033[2m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; N=$'\033[0m'
else
  B=; D=; R=; G=; Y=; N=
fi
section() { printf '\n%s%s%s\n' "$B" "$1" "$N"; }
ok()   { printf '  %s[ok]%s   %s\n' "$G" "$N" "$1"; }
warn() { printf '  %s[warn]%s %s\n' "$Y" "$N" "$1"; }
bad()  { printf '  %s[fail]%s %s\n' "$R" "$N" "$1"; }
note() { printf '  %s%s%s\n' "$D" "$1" "$N"; }

IF="${WIFI_IF:-$(networksetup -listallhardwareports 2>/dev/null |
  awk '/Hardware Port: (Wi-Fi|AirPort)/{getline; sub(/^ *Device: */,""); print $1; exit}')}"
if [[ -z "$IF" ]]; then
  echo "No Wi-Fi interface found." >&2
  exit 1
fi

SERVICE=$(networksetup -listnetworkserviceorder 2>/dev/null | awk -v dev="$IF" '
  /^\([0-9]+\)/ { svc=$0; sub(/^\([0-9]+\) */, "", svc) }
  $0 ~ "Device: " dev "\\)" { print svc; exit }')
SERVICE="${SERVICE:-Wi-Fi}"

IP=$(ipconfig getifaddr "$IF" 2>/dev/null)
ROUTER=$(route -n get -ifscope "$IF" default 2>/dev/null | awk '/gateway:/{print $2; exit}')
[[ -n "$ROUTER" ]] || ROUTER=$(ipconfig getoption "$IF" router 2>/dev/null)

DHCP_DNS=$(ipconfig getsummary "$IF" 2>/dev/null |
  awk -F'domain_name_server \\(ip_mult\\): ' '/domain_name_server \(ip_mult\)/{gsub(/[{}]/,""); print $2; exit}' |
  tr ',' ' ' | xargs 2>/dev/null)
MANUAL_DNS=$( { networksetup -getdnsservers "$SERVICE" 2>/dev/null || true; } | tr '\n' ' ')
[[ "$MANUAL_DNS" == *"aren't any"* ]] && MANUAL_DNS=""

printf '%s\n' "${B}wifi-doctor${N} ${D}$(date '+%Y-%m-%d %H:%M:%S')${N}"

section "1. Link"
printf '  interface: %s (%s)\n' "$IF" "$SERVICE"
if [[ -n "$IP" ]]; then
  ok "IPv4 address: $IP"
else
  bad "No IPv4 address — DHCP did not complete (association or AP problem)"
fi
if [[ -n "$ROUTER" ]]; then
  ok "default gateway: $ROUTER"
else
  bad "No default route on $IF"
fi
LINK=$(system_profiler SPAirPortDataType 2>/dev/null | awk '
  /Current Network Information:/ {f=1; next}
  f && /Other Local Wi-Fi Networks:/ {exit}
  f && /PHY Mode:|Channel:|Signal \/ Noise:|Security:|Transmit Rate:/ {sub(/^ */,""); print}')
if [[ -n "$LINK" ]]; then
  printf '%s\n' "$LINK" | while IFS= read -r l; do note "$l"; done
else
  note "Radio details unavailable (SSID is redacted by macOS without Location permission)"
fi
HW_MAC=$(networksetup -getinfo "$SERVICE" 2>/dev/null | awk -F': ' '/Wi-Fi ID/{print tolower($2)}')
CUR_MAC=$(system_profiler SPAirPortDataType 2>/dev/null | awk '/MAC Address:/{print tolower($3); exit}')
if [[ -n "$HW_MAC" && -n "$CUR_MAC" && "$HW_MAC" != "$CUR_MAC" ]]; then
  warn "Private Wi-Fi Address is ON ($CUR_MAC instead of $HW_MAC)"
  note "Some portals bind the login session to the MAC — disable it for this network if login drops on reconnect."
elif [[ -n "$CUR_MAC" ]]; then
  ok "Using the hardware MAC ($CUR_MAC)"
fi

section "2. DNS"
printf '  DHCP-provided DNS : %s\n' "${DHCP_DNS:-<none>}"
printf '  Resolver in use   : %s\n' "$(scutil --dns 2>/dev/null | awk '/nameserver\[/{print $3}' | sort -u | xargs 2>/dev/null)"
if [[ -n "$MANUAL_DNS" ]]; then
  warn "Custom DNS is pinned on the '$SERVICE' service: $MANUAL_DNS"
  warn "This is the #1 cause of captive portals that never appear. It applies to every Wi-Fi network."
  note "Temporarily undo: sudo networksetup -setdnsservers \"$SERVICE\" empty  (or run: $0 --clear-dns)"
else
  ok "No custom DNS override — using the network's DNS"
fi
if [[ -n "$ROUTER" ]]; then
  if /usr/bin/dig +short +time=2 +tries=1 captive.apple.com "@$ROUTER" >/dev/null 2>&1 &&
     [[ -n "$(/usr/bin/dig +short +time=2 +tries=1 captive.apple.com "@$ROUTER" 2>/dev/null)" ]]; then
    ok "Gateway DNS ($ROUTER) resolves captive.apple.com"
  else
    warn "Gateway DNS ($ROUTER) did not answer — pre-auth DNS may be blocked or filtered"
  fi
fi

section "3. HTTP / captive portal probes"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
AUTH_OK=0
PORTAL_HITS=0
NO_HTTP=0
PORTAL_URL=""
probe() {
  local label=$1 url=$2 expect=$3 file="$TMP/body"
  : > "$file"
  local meta code effective time req_host eff_host body
  meta=$(curl -sS -L --max-redirs 3 -m 8 -o "$file" -w '%{http_code} %{url_effective} %{time_total}' "$url" 2>/dev/null)
  code=$(printf '%s' "$meta" | awk '{print $1}')
  effective=$(printf '%s' "$meta" | awk '{print $2}')
  time=$(printf '%s' "$meta" | awk '{printf "%.2f", $3}')
  req_host=$(printf '%s' "$url" | sed -E 's#^https?://([^/]+).*#\1#')
  eff_host=$(printf '%s' "$effective" | sed -E 's#^https?://([^/]+).*#\1#')
  body=$(tr -d '\r' < "$file" | sed -e 's/<[^>]*>/ /g' | tr -s ' \n' ' ' | cut -c1-70)
  printf '  %-10s %-3s %6ss  %s\n' "$label" "${code:-000}" "${time:-?}" "${effective:-}"
  if [[ "$code" == "204" ]]; then
    AUTH_OK=$((AUTH_OK+1)); return
  fi
  if [[ "$code" == "200" ]]; then
    if [[ -n "$expect" && "$body" == *"$expect"* ]]; then
      AUTH_OK=$((AUTH_OK+1))
    else
      PORTAL_HITS=$((PORTAL_HITS+1))
      PORTAL_URL="$effective"
      [[ -n "$body" ]] && note "body: $body"
    fi
    return
  fi
  if [[ "$code" == 3* ]]; then
    PORTAL_HITS=$((PORTAL_HITS+1))
    PORTAL_URL="$effective"
    return
  fi
  NO_HTTP=$((NO_HTTP+1))
  [[ -n "$eff_host" && "$eff_host" != "$req_host" ]] && PORTAL_URL="$effective"
}
probe apple     "http://captive.apple.com/hotspot-detect.html" "Success"
probe google    "http://connectivitycheck.gstatic.com/generate_204" ""
probe microsoft "http://www.msftconnecttest.com/connecttest.txt" "Microsoft Connect Test"

section "4. Proxy, VPN and route hijack checks"
PROXY=$(scutil --proxy 2>/dev/null | awk '
  /HTTPEnable : 1|HTTPSEnable : 1|SOCKSEnable : 1|ProxyAutoConfigEnable : 1/ {print "  " $1}
  /ProxyAutoConfigURLString|HTTPSProxy|HTTPProxy|SOCKSProxy/ {print "  " $1 " " $3}')
if [[ -n "$PROXY" ]]; then
  warn "A system proxy is configured:"; printf '%s\n' "$PROXY"
else
  ok "No system HTTP/HTTPS/SOCKS proxy"
fi

ROUTE_IF=$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')
if [[ -n "$ROUTE_IF" && "$ROUTE_IF" != "$IF" ]]; then
  warn "Default route leaves via $ROUTE_IF, not Wi-Fi ($IF) — a VPN/tunnel owns your traffic"
else
  ok "Default route is on Wi-Fi ($IF)"
fi

VPN_CONNECTED=$(scutil --nc list 2>/dev/null | grep -i '(Connected)' || true)
if [[ -n "$VPN_CONNECTED" ]]; then
  warn "Connected VPN services:"; printf '%s\n' "$VPN_CONNECTED" | sed 's/^/    /'
fi
TUNNELS=$(ifconfig -l 2>/dev/null | tr ' ' '\n' |
  grep -E '^(utun|feth|tun|tap|ipsec|ppp)' | while read -r i; do
    a=$(ifconfig "$i" 2>/dev/null | awk '/inet /{print $2; exit}')
    [[ -n "$a" ]] && printf '%s=%s ' "$i" "$a"
  done)
if [[ -n "$TUNNELS" ]]; then
  warn "Tunnel interfaces with addresses: $TUNNELS"
  note "VPN kill switches and mesh VPNs (Tailscale, ZeroTier, NordVPN) can block the portal."
else
  ok "No tunnel interfaces with IPv4 addresses"
fi

SHADOW=$(grep -Ei 'captive\.apple\.com|connectivitycheck|msftconnecttest|gstatic' /etc/hosts 2>/dev/null | grep -v '^#' || true)
if [[ -n "$SHADOW" ]]; then
  warn "/etc/hosts overrides a connectivity-check hostname:"; printf '%s\n' "$SHADOW" | sed 's/^/    /'
else
  ok "/etc/hosts does not shadow portal probe hosts"
fi

section "5. Verdict"
if [[ -z "$IP" ]]; then
  bad "You do not have an IP. The café AP is not completing DHCP — this is not a DNS/portal issue."
  note "Try: forget the network, toggle Wi-Fi, rejoin. If it repeats, it is the AP or client MAC filtering."
elif [[ -z "$ROUTER" ]]; then
  bad "You have an IP but no gateway. The AP is handing out addresses without a working uplink."
elif [[ "$PORTAL_HITS" -gt 0 ]]; then
  warn "Captive portal detected${PORTAL_URL:+ — redirects to $PORTAL_URL}"
  note "Sign in there, then re-run this script. If the page won't load, clear custom DNS and turn off VPNs."
elif [[ "$AUTH_OK" -gt 0 ]]; then
  ok "Internet is reachable and authenticated — no captive portal blocking this Mac."
  note "If apps still fail, the problem is per-app (proxy, Little Snitch, VPN split-tunnel), not the network."
elif [[ "$NO_HTTP" -gt 0 ]]; then
  bad "No HTTP response at all. Either the gateway blocks pre-auth traffic or DNS resolution failed."
  note "Check section 2: if DNS is pinned, clear it. If DNS works, ask staff for the portal hostname."
else
  warn "Inconclusive probe results — see the table above."
fi

if [[ "$SHOW_LOGS" -eq 1 ]]; then
  section "6. Recent Wi-Fi events (short)"
  /usr/bin/log show --last 20m --predicate 'process == "airportd"' --style compact 2>/dev/null |
    grep -Ei 'disassoc|deauth|assoc|roam|link down|link up|reason=' | tail -12 |
    sed 's/^/  /' || note "No airportd events readable"
fi

section "Useful next actions"
note "Turn off VPNs and kill switches (Tailscale, ZeroTier, NordVPN, OpenVPN, Outline) before joining."
note "Clear custom DNS for the session:   sudo networksetup -setdnsservers \"$SERVICE\" empty"
note "Restore it later with:               sudo networksetup -setdnsservers \"$SERVICE\" 1.1.1.1 8.8.8.8"
note "Forget + rejoin: System Settings > Wi-Fi > Details > Forget This Network."
note "If it drops when you walk: turn off Private Wi-Fi Address for that network, and prefer 5 GHz if the AP roams badly."

if [[ "$CLEAR_DNS" -eq 1 ]]; then
  section "Clearing custom DNS on $SERVICE"
  if sudo -n true 2>/dev/null; then
    sudo networksetup -setdnsservers "$SERVICE" empty
    echo "  DNS cleared. Re-run without --clear-dns to verify."
  else
    echo "  This needs an administrator password."
    sudo networksetup -setdnsservers "$SERVICE" empty
  fi
fi

if [[ "$OPEN_PORTAL" -eq 1 ]]; then
  open "http://captive.apple.com/hotspot-detect.html" 2>/dev/null || true
  if [[ -n "$PORTAL_URL" && "$PORTAL_URL" == http* ]]; then
    open "$PORTAL_URL" 2>/dev/null || true
  fi
  echo "  Opened portal probes in the default browser."
fi
