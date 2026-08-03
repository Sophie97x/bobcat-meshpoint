#!/usr/bin/env bash
# =============================================================================
#  find-bobcat.sh
#
#  RUNS ON YOUR MAC. Finds the Bobcat on your LAN, then optionally copies
#  meshpoint-uk-setup.sh across and runs it.
#
#  This only finds a Bobcat that is ALREADY RUNNING ARMBIAN. A stock
#  Helium-firmware Bobcat is a different system and cannot be converted
#  over the network — it needs the SD-card flash first (see flash-sd.sh).
#
#  Usage:
#    ./find-bobcat.sh                       # scan and report
#    ./find-bobcat.sh --setup --api-key KEY --lat 51.5074 --lon -0.1278
#    ./find-bobcat.sh --host 192.168.1.42 --setup --api-key KEY --lat .. --lon ..
#
#  Options:
#    --host IP        skip discovery, use this address
#    --user NAME      SSH user (default: root)
#    --setup          after finding it, push and run the setup script
#    --dry-run        pass --dry-run through to the setup script
#    everything else  forwarded verbatim to meshpoint-uk-setup.sh
# =============================================================================

set -euo pipefail

SSH_USER="root"
HOST=""
DO_SETUP="false"
PASSTHRU=()
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$HERE/meshpoint-uk-setup.sh"

if [ -t 1 ]; then G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; BLD=$'\e[1m'; N=$'\e[0m'
else G=""; Y=""; B=""; BLD=""; N=""; fi
info() { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$G" "$N" "$*"; }
warn() { printf '%s  !!%s %s\n' "$Y" "$N" "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --host)    HOST="${2:-}"; shift 2 ;;
    --user)    SSH_USER="${2:-}"; shift 2 ;;
    --setup)   DO_SETUP="true"; shift ;;
    -h|--help) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         PASSTHRU+=("$1"); shift ;;
  esac
done

# ---------------------------------------------------------------------------
#  Discovery
# ---------------------------------------------------------------------------
probe() {
  # Is there an SSH daemon here, and does it look like Rockchip Armbian?
  local ip="$1"
  nc -z -G 1 "$ip" 22 2>/dev/null || return 1
  local out
  out="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
             -o ConnectTimeout=4 "$SSH_USER@$ip" \
             'cat /proc/device-tree/model 2>/dev/null | tr -d "\0"; \
              grep -E "^BOARD=" /etc/armbian-release 2>/dev/null' 2>/dev/null || true)"
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

discover() {
  info "Looking for the Bobcat..."

  # 1. mDNS names Armbian commonly answers to.
  for name in bobcat.local armbian.local meshpoint.local bobcat300.local; do
    if ping -c1 -W1 "$name" >/dev/null 2>&1; then
      local ip
      ip="$(ping -c1 -W1 "$name" 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1)"
      [ -n "$ip" ] && { ok "mDNS hit: $name -> $ip"; echo "$ip"; return 0; }
    fi
  done

  # 2. ARP table — cheap, catches anything already talked to.
  info "scanning ARP table..."
  local candidates
  candidates="$(arp -a 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | sort -u)"

  # 3. Subnet sweep as a fallback.
  if [ -z "$candidates" ]; then
    local subnet
    subnet="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
    [ -n "$subnet" ] || die "could not determine your subnet; use --host"
    subnet="${subnet%.*}"
    info "sweeping ${subnet}.0/24 (this takes ~20s)..."
    for i in $(seq 1 254); do ping -c1 -W1 "${subnet}.$i" >/dev/null 2>&1 & done
    wait
    candidates="$(arp -a 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | sort -u)"
  fi

  local n=0
  for ip in $candidates; do
    n=$((n+1))
    local model
    if model="$(probe "$ip")"; then
      if echo "$model" | grep -qi 'rockchip\|rk3566\|bobcat'; then
        ok "found Rockchip host at $ip"
        printf '     %s\n' "$model" | sed 's/^/     /'
        echo "$ip"; return 0
      fi
    fi
  done
  warn "checked $n addresses, no Rockchip/Armbian host answered on SSH."
  return 1
}

# ---------------------------------------------------------------------------
if [ -z "$HOST" ]; then
  if ! HOST="$(discover | tail -1)"; then
    cat <<'EOS'

Nothing found. The usual reasons, in order of likelihood:

  1. The Bobcat is still on stock Helium firmware. It must be flashed with
     Armbian first — that is a physical SD-card job, see flash-sd.sh.
     There is no network path from stock firmware to Meshpoint.

  2. It is on Wi-Fi and you are on a different subnet, or it is on Ethernet
     and not yet up. Plug it into the router with a cable for the build.

  3. SSH key auth is not set up, so the probe could not read the model.
     Try: ssh root@<ip>    (default password after flashing: 1234)
     Then re-run with --host <ip>.

EOS
    exit 1
  fi
fi

ok "using host: $HOST"

if [ "$DO_SETUP" != "true" ]; then
  info "Re-run with --setup (plus --api-key / --lat / --lon) to install."
  exit 0
fi

[ -f "$SETUP_SCRIPT" ] || die "cannot find $SETUP_SCRIPT next to this script"

info "copying setup script to $HOST..."
scp -o StrictHostKeyChecking=accept-new "$SETUP_SCRIPT" "$SSH_USER@$HOST:/tmp/meshpoint-uk-setup.sh" \
  || die "scp failed"
ok "copied"

info "running setup on $HOST (it will reboot; that is expected)"
printf '\n%s---- remote output ----%s\n' "$BLD" "$N"
ssh -t -o StrictHostKeyChecking=accept-new "$SSH_USER@$HOST" \
    "chmod +x /tmp/meshpoint-uk-setup.sh && sudo /tmp/meshpoint-uk-setup.sh ${PASSTHRU[*]}" || true
printf '%s---- end remote output ----%s\n\n' "$BLD" "$N"

cat <<EOS
The device reboots partway through and resumes on its own.

  Progress:  ssh $SSH_USER@$HOST 'sudo tail -f /var/log/meshpoint-uk-setup.log'
  Stage:     ssh $SSH_USER@$HOST 'sudo /tmp/meshpoint-uk-setup.sh --status'
  Dashboard: http://$HOST:8080
EOS
