#!/usr/bin/env bash
# Prints LiveKit's configuration (livekit.yaml) for a Yappa deployment, built
# only from its .env. livekit.yaml holds nothing that .env does not, so it can
# be rebuilt at any time: start-yappa.sh writes it on every start, and
# update-in-place.sh rebuilds it during a backend update, so a fix made here
# also reaches servers that only ever press the Server Updates button.
#
#   livekit-config.sh ENV_FILE [LAN_ADDRESS] > livekit.yaml
#
# LAN_ADDRESS defaults to the host's first address (hostname -I).
#
# .env is read as data and never sourced, because update-in-place.sh runs
# this as root. Every value is checked before it is written into the YAML.
set -euo pipefail
export LC_ALL=C

main() {
  local env_file="${1:-}"
  local lan_address="${2:-}"

  die() { printf '%s\n' "$*" >&2; exit 1; }

  [[ -n "$env_file" && -f "$env_file" ]] || die "Usage: livekit-config.sh ENV_FILE [LAN_ADDRESS]"

  # The last KEY=value line of .env, without surrounding quotes.
  value() {
    local line
    line="$(grep -E "^$1=" "$env_file" | tail -n 1 || true)"
    line="${line#*=}"
    line="${line%$'\r'}"
    if [[ "$line" == \"*\" || "$line" == \'*\' ]]; then
      line="${line:1:${#line}-2}"
    fi
    printf '%s' "$line"
  }
  # value KEY, or DEFAULT when .env leaves it empty.
  value_or() {
    local v
    v="$(value "$1")"
    printf '%s' "${v:-$2}"
  }
  port() {
    local name="$1" raw="$2"
    [[ "$raw" =~ ^[0-9]+$ ]] && ((10#$raw >= 1 && 10#$raw <= 65535)) \
      || die "$name must be a single port number."
    printf '%d' "$((10#$raw))"
  }

  local signal_port tcp_port turn_port node_ip external_ip api_key api_secret
  signal_port="$(port LIVEKIT_SIGNAL_PORT "$(value_or LIVEKIT_SIGNAL_PORT 7880)")"
  tcp_port="$(port LIVEKIT_TCP_PORT "$(value_or LIVEKIT_TCP_PORT 7881)")"
  turn_port="$(port LIVEKIT_TURN_UDP_PORT "$(value_or LIVEKIT_TURN_UDP_PORT 443)")"
  node_ip="$(value LIVEKIT_PUBLIC_HOST)"
  node_ip="${node_ip:-127.0.0.1}"
  [[ "$node_ip" =~ ^[0-9A-Fa-f:.,]+$ ]] \
    || die "LIVEKIT_PUBLIC_HOST must be an IP address (LiveKit takes no host names here)."
  external_ip="$(value LIVEKIT_USE_EXTERNAL_IP)"
  external_ip="${external_ip:-false}"
  [[ "$external_ip" == "true" || "$external_ip" == "false" ]] \
    || die "LIVEKIT_USE_EXTERNAL_IP must be true or false."
  api_key="$(value LIVEKIT_API_KEY)"
  api_secret="$(value LIVEKIT_API_SECRET)"
  [[ "$api_key" =~ ^[A-Za-z0-9_-]+$ && "$api_secret" =~ ^[A-Za-z0-9_-]+$ ]] \
    || die "LIVEKIT_API_KEY and LIVEKIT_API_SECRET must be set (letters, digits, - and _)."

  # One UDP port for all calls (LIVEKIT_UDP_PORT) suits routers that cannot
  # forward a port range; otherwise LiveKit uses the range. LiveKit ignores
  # the single port while a range is also set, so only one is written.
  local media udp_port interface
  udp_port="$(value LIVEKIT_UDP_PORT)"
  if [[ -n "$udp_port" ]]; then
    udp_port="$(port LIVEKIT_UDP_PORT "$udp_port")"
    # LiveKit's relay and the media port cannot share a UDP port: whichever
    # binds second fails and LiveKit restarts forever.
    if ((udp_port == turn_port)); then
      die "LIVEKIT_UDP_PORT and LIVEKIT_TURN_UDP_PORT are both ${udp_port}; they must differ.
Set LIVEKIT_TURN_UDP_PORT=3478 (and forward UDP 3478) or remove it to use 443."
    fi
    media="  udp_port: ${udp_port}"
    # LiveKit opens the single port once for every address on every
    # interface, without skipping repeats. Unraid's shim-br0 (host access to
    # custom networks) carries the same address as br0, so the second bind
    # failed with "address already in use" and LiveKit restarted every
    # minute, failing every call join (2026-12-15). Keep LiveKit on the one
    # interface holding the LAN address; LIVEKIT_RTC_INTERFACE overrides it.
    interface="$(value LIVEKIT_RTC_INTERFACE)"
    if [[ -z "$interface" ]]; then
      if [[ -z "$lan_address" ]] && command -v hostname >/dev/null 2>&1; then
        lan_address="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
      fi
      if [[ -n "$lan_address" ]] && command -v ip >/dev/null 2>&1; then
        interface="$(ip -o -4 addr show 2>/dev/null |
          awk -v want="$lan_address" '{ split($4, a, "/"); if (a[1] == want) { sub(/@.*/, "", $2); print $2; exit } }' || true)"
      fi
    fi
    if [[ -n "$interface" ]]; then
      [[ "$interface" =~ ^[A-Za-z0-9_.-]+$ ]] \
        || die "LIVEKIT_RTC_INTERFACE must be a network interface name."
      media+=$'\n  interfaces:\n    includes:\n      - '"${interface}"
    fi
  else
    local range_start range_end
    range_start="$(port LIVEKIT_UDP_PORT_RANGE_START "$(value_or LIVEKIT_UDP_PORT_RANGE_START 50000)")"
    range_end="$(port LIVEKIT_UDP_PORT_RANGE_END "$(value_or LIVEKIT_UDP_PORT_RANGE_END 50100)")"
    media="  port_range_start: ${range_start}
  port_range_end: ${range_end}"
  fi

  cat <<EOF
port: ${signal_port}
bind_addresses:
  - 0.0.0.0
log_level: info

rtc:
  node_ip: ${node_ip}
  tcp_port: ${tcp_port}
${media}
  use_external_ip: ${external_ip}

turn:
  enabled: true
  udp_port: ${turn_port}

keys:
  ${api_key}: ${api_secret}
EOF
}

main "$@"
