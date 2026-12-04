#!/usr/bin/env bash
# =============================================================================
#  meshpoint-uk-setup.sh
#
#  One-command Meshpoint setup for a Bobcat Miner 300 running Armbian,
#  configured for UK operation (EU868 / Ofcom IR 2030).
#
#  RUNS ON THE BOBCAT — not on your Mac.
#  It cannot flash Armbian for you; see flash-sd.sh for that part.
#
#  It automates Phases 2-7 of GUIDE.md:
#    2. Hold kernel/DTB/U-Boot packages (auto-detects real package names)
#    3. Enable the spi5-m1 overlay, verify the concentrator bus appears
#    4. Clone Meshpoint, neutralise apt-get upgrade, run install.sh
#    5. Write local.yaml (EU868, UK-legal TX power, SPI path, GPIO reset pin)
#    6. Install the systemd drop-in (SPI symlinks + GPIO reset sequence)
#    7. Verify the SX1302 answers with chip version 0x10
#
#  The run spans two reboots. By default it reinstalls itself as a systemd
#  oneshot so it resumes automatically; pass --no-auto to drive it by hand.
#
#  Usage:
#    sudo ./meshpoint-uk-setup.sh --api-key KEY --lat 51.5074 --lon -0.1278 \
#         [--name "My Meshpoint"] [--alt 25] [--antenna-dbi 3] \
#         [--cable-loss-db 0] [--enable-tx] [--offline] [--no-auto] \
#         [--reset-gpio N] [--pa-gpio N] [--spi-path PATH] [--dry-run]
#
#    sudo ./meshpoint-uk-setup.sh --status     # where am I in the run?
#    sudo ./meshpoint-uk-setup.sh --reset      # forget state, start over
#
#  Why --api-key is required even with --offline:
#    Meshpoint refuses to start without upstream.auth_token present, even
#    when upstream.enabled is false. Free key: https://meshradar.io
# =============================================================================

set -euo pipefail

VERSION="1.0"
STATE_DIR="/var/lib/meshpoint-uk-setup"
STATE_FILE="$STATE_DIR/stage"
ARGS_FILE="$STATE_DIR/args"
LOG="/var/log/meshpoint-uk-setup.log"
MESHPOINT_DIR="/opt/meshpoint"
LOCAL_YAML="$MESHPOINT_DIR/config/local.yaml"
RESUME_UNIT="/etc/systemd/system/meshpoint-uk-setup-resume.service"
SELF="$(readlink -f "$0")"
PERSISTENT_SELF="/usr/local/sbin/meshpoint-uk-setup"

# Ofcom IR 2030: 869.4-869.65 MHz sub-band ceiling, in dBm e.r.p.
ERP_LIMIT_DBM=27
# SX1302 hard ceiling
TX_MAX_DBM=27

# ---- defaults ---------------------------------------------------------------
API_KEY=""
DEV_NAME="Meshpoint"
LAT=""
LON=""
ALT="0"
ANTENNA_DBI="3"
CABLE_LOSS_DB="0"
ENABLE_TX="false"
OFFLINE="false"
AUTO_RESUME="true"
RESET_GPIO=""
PA_GPIO=""
SPI_PATH=""
DRY_RUN="false"

# ---- output -----------------------------------------------------------------
if [ -t 1 ]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; BLD=$'\e[1m'; N=$'\e[0m'
else
  R=""; G=""; Y=""; B=""; BLD=""; N=""
fi
log()  { printf '%s\n' "$*" | tee -a "$LOG" >&2; }
info() { log "${B}==>${N} $*"; }
ok()   { log "${G}  ok${N} $*"; }
warn() { log "${Y}  !!${N} $*"; }
step() { log ""; log "${BLD}--- $* ---${N}"; }

# On failure, say where we stopped, how to resume, and how to diagnose —
# rather than dumping the user at a bare prompt with a dead service.
die() {
  log "${R}  XX${N} $*"
  log ""
  log "${BLD}Stopped at stage: $(cat "$STATE_FILE" 2>/dev/null || echo init)${N}"
  log ""
  log "Nothing after this point ran. Your options:"
  log "  diagnose   sudo $(dirname "$SELF")/meshpoint-doctor.sh"
  log "  full log   less $LOG"
  log "  resume     sudo $SELF          (re-runs the failed stage only)"
  log "  start over sudo $SELF --reset"
  log ""
  log "Backups of every file touched are alongside the originals as *.bak.<timestamp>"
  exit 1
}

# Unexpected error (set -e trip) — distinguish from a deliberate die().
on_err() {
  local rc=$? ln=${1:-?}
  log ""
  log "${R}Unexpected failure${N} (exit $rc at line $ln)"
  log "This is a bug or an unhandled environment difference, not a normal failure path."
  log "Please include $LOG if you report it."
  log "Diagnose: sudo $(dirname "$SELF")/meshpoint-doctor.sh"
  exit "$rc"
}
trap 'on_err $LINENO' ERR

run() {
  if [ "$DRY_RUN" = "true" ]; then log "    [dry-run] $*"; return 0; fi
  "$@" >>"$LOG" 2>&1
}

usage() { sed -n '2,/^# ====/p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0; }

# ---- args -------------------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --api-key)       API_KEY="${2:-}"; shift 2 ;;
    --name)          DEV_NAME="${2:-}"; shift 2 ;;
    --lat)           LAT="${2:-}"; shift 2 ;;
    --lon)           LON="${2:-}"; shift 2 ;;
    --alt)           ALT="${2:-}"; shift 2 ;;
    --antenna-dbi)   ANTENNA_DBI="${2:-}"; shift 2 ;;
    --cable-loss-db) CABLE_LOSS_DB="${2:-}"; shift 2 ;;
    --reset-gpio)    RESET_GPIO="${2:-}"; shift 2 ;;
    --pa-gpio)       PA_GPIO="${2:-}"; shift 2 ;;
    --spi-path)      SPI_PATH="${2:-}"; shift 2 ;;
    --enable-tx)     ENABLE_TX="true"; shift ;;
    --offline)       OFFLINE="true"; shift ;;
    --no-auto)       AUTO_RESUME="false"; shift ;;
    --dry-run)       DRY_RUN="true"; shift ;;
    --status)        cat "$STATE_FILE" 2>/dev/null || echo "not started"; exit 0 ;;
    --reset)         rm -rf "$STATE_DIR"; rm -f "$RESUME_UNIT"; systemctl daemon-reload 2>/dev/null || true; echo "state cleared"; exit 0 ;;
    -h|--help)       usage ;;
    *) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "Run with sudo."

# The setup spans reboots, so never leave the resume unit pointing into /tmp.
# Copy the current script to persistent storage before any reboot is scheduled.
if [ "$DRY_RUN" != "true" ] && [ "$SELF" != "$PERSISTENT_SELF" ]; then
  install -m 0755 "$SELF" "$PERSISTENT_SELF"
  SELF="$PERSISTENT_SELF"
fi

mkdir -p "$STATE_DIR"; touch "$LOG"

# Persist args on first run so reboots resume with the same settings.
if [ -f "$ARGS_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ARGS_FILE"
else
  [ -n "$API_KEY" ] || die "--api-key is required (free key at https://meshradar.io).
     Meshpoint will not start without upstream.auth_token, even offline."
  [ -n "$LAT" ] && [ -n "$LON" ] || die "--lat and --lon are required (decimal degrees).
     Right-click a spot in Google Maps to copy them."
  cat >"$ARGS_FILE" <<EOF
API_KEY='$API_KEY'
DEV_NAME='$DEV_NAME'
LAT='$LAT'
LON='$LON'
ALT='$ALT'
ANTENNA_DBI='$ANTENNA_DBI'
CABLE_LOSS_DB='$CABLE_LOSS_DB'
ENABLE_TX='$ENABLE_TX'
OFFLINE='$OFFLINE'
RESET_GPIO='$RESET_GPIO'
PA_GPIO='$PA_GPIO'
SPI_PATH='$SPI_PATH'
EOF
  chmod 600 "$ARGS_FILE"
fi

stage()     { cat "$STATE_FILE" 2>/dev/null || echo "init"; }
set_stage() { echo "$1" >"$STATE_FILE"; }

# =============================================================================
#  Preflight — catch the cheap problems before doing anything irreversible
# =============================================================================
preflight() {
  step "Preflight checks"

  # Architecture. Meshpoint needs aarch64 userspace.
  local arch; arch="$(uname -m)"
  [ "$arch" = "aarch64" ] || die "Architecture is $arch, not aarch64.
     Meshpoint requires 64-bit userspace. You are on the wrong image."
  ok "aarch64"

  # Disk. The HAL build plus venv needs real headroom; running out mid-build
  # leaves a half-installed tree that is annoying to unpick.
  local free_mb; free_mb="$(df -Pm / | awk 'NR==2{print $4}')"
  if [ "${free_mb:-0}" -lt 500 ]; then
    die "Only ${free_mb} MB free on /. install.sh will fail partway.
     Free space first: sudo apt-get clean && sudo journalctl --vacuum-size=50M"
  elif [ "${free_mb:-0}" -lt 1500 ]; then
    warn "only ${free_mb} MB free on / — install.sh may be tight"
  else
    ok "${free_mb} MB free on /"
  fi

  # Clock. A wrong clock breaks TLS to github and meshradar in confusing ways.
  local yr; yr="$(date +%Y)"
  if [ "$yr" -lt 2024 ] || [ "$yr" -gt 2100 ]; then
    warn "system clock reads $(date -Is) — that looks wrong"
    warn "TLS to github/meshradar will fail. Fix: sudo timedatectl set-ntp true"
  else
    ok "clock sane ($(date -Is))"
  fi

  # Network. Everything downstream needs to reach github.
  if command -v getent >/dev/null 2>&1 && getent hosts github.com >/dev/null 2>&1; then
    ok "DNS resolves github.com"
  else
    warn "cannot resolve github.com — check networking before the install stage"
  fi

  # Root filesystem writable? A read-only rootfs after a bad shutdown is a
  # real failure mode on SD-booted boards.
  if touch /root/.mp-write-test 2>/dev/null; then
    rm -f /root/.mp-write-test; ok "root filesystem writable"
  else
    die "Root filesystem is not writable — likely remounted read-only after a
     bad shutdown or a failing SD card. Check: dmesg | grep -i 'read-only'"
  fi

  # Numeric args sanity — a typo here silently produces a wrong TX power.
  case "$ANTENNA_DBI" in
    ''|*[!0-9.]*) die "--antenna-dbi must be a number, got '$ANTENNA_DBI'" ;;
  esac
  case "$CABLE_LOSS_DB" in
    ''|*[!0-9.]*) die "--cable-loss-db must be a number, got '$CABLE_LOSS_DB'" ;;
  esac
  awk -v g="$ANTENNA_DBI" 'BEGIN{exit !(g>=0 && g<=30)}' \
    || die "--antenna-dbi $ANTENNA_DBI is out of range (0-30 dBi expected)"
  case "$LAT" in ''|*[!0-9.eE+-]*) die "--lat '$LAT' is not a decimal number" ;; esac
  case "$LON" in ''|*[!0-9.eE+-]*) die "--lon '$LON' is not a decimal number" ;; esac
  awk -v la="$LAT" 'BEGIN{exit !(la>=-90 && la<=90)}'   || die "--lat $LAT out of range (-90..90)"
  awk -v lo="$LON" 'BEGIN{exit !(lo>=-180 && lo<=180)}' || die "--lon $LON out of range (-180..180)"
  ok "arguments valid"
}

# =============================================================================
#  Hardware detection
# =============================================================================
detect_hardware() {
  step "Detecting hardware"

  local dt_model="" board="" ubpkg=""
  [ -r /proc/device-tree/model ] && dt_model="$(tr -d '\0' </proc/device-tree/model)"
  if [ -r /etc/armbian-release ]; then
    board="$(grep -E '^BOARD=' /etc/armbian-release | cut -d= -f2- | tr -d '"')"
  fi
  ubpkg="$(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -E '^linux-u-boot-.*-current$' | head -1 || true)"

  info "device-tree model : ${dt_model:-unknown}"
  info "armbian board     : ${board:-unknown}"
  info "u-boot package    : ${ubpkg:-none found}"

  # Must be a Rockchip RK3566 host.
  if ! grep -qi 'rk3566\|rockchip' /proc/device-tree/compatible 2>/dev/null \
     && ! echo "$dt_model$board" | grep -qi 'rk3566\|rockchip\|bobcat'; then
    warn "This does not look like Rockchip/RK3566 hardware."
    warn "Meshpoint's Bobcat path expects an RK3566 host. Continuing anyway,"
    warn "but if you are on a Raspberry Pi you want the standard install, not this."
  fi

  # Model family. G290 and G295 share one image and are indistinguishable
  # from software; both report as the 29x family, which is all we need.
  MODEL_FAMILY="unknown"
  if echo "$ubpkg$dt_model$board" | grep -qi '29x\|g290\|g295'; then
    MODEL_FAMILY="29x"
    ok "Model family: G290/G295 (29x) — documented, validated path"
  elif echo "$ubpkg$dt_model$board" | grep -qi '285\|g285'; then
    MODEL_FAMILY="285"
    warn "Model family: G285 — NOT validated with Meshpoint."
    warn "GPIO reset/PA pins below are G295 values and may be wrong for this board."
    warn "If verification fails at the end, see Appendix A of GUIDE.md."
  else
    warn "Could not determine model family from software."
    warn "Proceeding with G295 defaults. Override with --reset-gpio / --pa-gpio"
    warn "/ --spi-path if the concentrator does not come up."
  fi

  # GPIO defaults (G295-validated): 149 = concentrator reset, 147 = PA enable.
  [ -n "$RESET_GPIO" ] || RESET_GPIO=149
  [ -n "$PA_GPIO" ]    || PA_GPIO=147
  info "reset GPIO=$RESET_GPIO  PA GPIO=$PA_GPIO"
}

# =============================================================================
#  Stage: hold kernel packages
# =============================================================================
do_hold() {
  step "Holding kernel packages"
  # Auto-detect real names rather than assuming the 29x U-Boot package exists.
  # A hold on a non-existent package silently does nothing, which is exactly
  # the failure you do not want to find out about after an upgrade.
  local pkgs=()
  while IFS= read -r p; do [ -n "$p" ] && pkgs+=("$p"); done < <(
    dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -E \
      '^linux-image-current-rockchip64$|^linux-dtb-current-rockchip64$|^linux-u-boot-.*-current$' || true
  )

  if [ "${#pkgs[@]}" -eq 0 ]; then
    die "Found no kernel/DTB/U-Boot packages to hold. That is unexpected on
     Bobcat-Armbian — check 'dpkg -l | grep -E \"u-boot|linux-image|linux-dtb\"'
     and re-run with the correct system."
  fi

  info "holding: ${pkgs[*]}"
  run apt-mark hold "${pkgs[@]}"

  local held
  held="$(apt-mark showhold 2>/dev/null | tr '\n' ' ')"
  for p in "${pkgs[@]}"; do
    case " $held " in *" $p "*) ok "held: $p" ;; *) die "hold failed for $p" ;; esac
  done
}

# =============================================================================
#  Stage: SPI overlay
# =============================================================================
do_spi_overlay() {
  step "Enabling SPI overlay (spi5-m1)"
  local env_file=/boot/armbianEnv.txt
  [ -f "$env_file" ] || die "$env_file not found — is this Armbian?"

  run cp -a "$env_file" "$env_file.bak.$(date +%s)"

  if grep -qE '^overlays=' "$env_file"; then
    if grep -qE '^overlays=.*\bspi5-m1\b' "$env_file"; then
      ok "spi5-m1 already present in overlays="
    else
      # Append to the existing list rather than clobbering other overlays.
      if [ "$DRY_RUN" = "true" ]; then
        log "    [dry-run] append spi5-m1 to existing overlays= line"
      else
        sed -i 's/^overlays=\(.*\)$/overlays=\1 spi5-m1/' "$env_file"
      fi
      ok "appended spi5-m1 to existing overlays="
    fi
  else
    if [ "$DRY_RUN" = "true" ]; then
      log "    [dry-run] add 'overlays=spi5-m1'"
    else
      echo 'overlays=spi5-m1' >>"$env_file"
    fi
    ok "added overlays=spi5-m1"
  fi
}

resolve_spi_path() {
  # Prefer the documented bus; fall back to scanning if it is absent.
  if [ -n "$SPI_PATH" ]; then
    [ -e "$SPI_PATH" ] || die "--spi-path $SPI_PATH does not exist"
    ok "using SPI path from --spi-path: $SPI_PATH"; return
  fi
  if [ -e /dev/spidev5.0 ]; then
    SPI_PATH=/dev/spidev5.0; ok "concentrator bus: $SPI_PATH"; return
  fi
  warn "/dev/spidev5.0 not present. Scanning for other SPI buses..."
  local found
  found="$(ls /dev/spidev* 2>/dev/null | head -1 || true)"
  if [ -n "$found" ]; then
    SPI_PATH="$found"
    warn "Falling back to $SPI_PATH — this is a guess."
    warn "Available: $(ls /dev/spidev* 2>/dev/null | tr '\n' ' ')"
    warn "If the concentrator does not answer, re-run with the correct --spi-path."
  else
    die "No /dev/spidev* devices at all. The overlay did not load.
     Check: cat /boot/armbianEnv.txt
            ls /boot/dtb/rockchip/overlay/ | grep spi
            dmesg | grep -i spi
     and confirm the kernel packages are still held (apt-mark showhold)."
  fi
}

# =============================================================================
#  Stage: install Meshpoint
# =============================================================================
do_install() {
  step "Installing Meshpoint"
  run apt-get update
  run apt-get install -y git sudo

  info "installing the pinned Meshpoint source"
  if [ "$DRY_RUN" = "true" ]; then
    log "    [dry-run] would verify and install Meshpoint 4e78804db9fd"
    return
  fi

  bash -euo pipefail <<'INSTALL_MESHPOINT'
# Fetch the reviewed revisions. Do not run a checkout's existing installer.
src=/opt/meshpoint
upstream=https://github.com/KMX415/meshpoint.git
revision=4e78804db9fddc94dde1be3d79bd6585ac6cd5d7
if systemctl cat meshpoint >/dev/null 2>&1; then
  systemctl stop meshpoint
fi
root_controlled_directory() {
  local mode
  [ -d "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %u "$1")" = 0 ] || return 1
  mode=$(stat -c %a "$1")
  (( (8#$mode & 8#022) == 0 ))
}
if [ -e "$src" ] || [ -L "$src" ]; then
  root_controlled_directory "$src" \
    || { echo 'Expected a root-controlled Meshpoint installation directory.' >&2; exit 1; }
fi
if [ ! -d "$src/.git" ]; then
  [ ! -e "$src" ] || [ -z "$(ls -A "$src")" ] \
    || { echo 'Move the non-Git Meshpoint directory aside before reinstalling.' >&2; exit 1; }
  git init "$src"
  git -C "$src" remote add origin "$upstream"
else
  root_controlled_directory "$src/.git" \
    || { echo 'Expected root-controlled Meshpoint Git metadata.' >&2; exit 1; }
  git -C "$src" diff --quiet HEAD -- . ':(exclude)scripts/install.sh' \
    || { echo 'Back up and resolve local changes before updating Meshpoint.' >&2; exit 1; }
  # Earlier Bobcat installers changed this one apt command in place.
  if ! git -C "$src" diff --quiet HEAD -- scripts/install.sh; then
    cmp -s "$src/scripts/install.sh" <(
      git -C "$src" show HEAD:scripts/install.sh |
        sed 's/^\([[:space:]]*\)\(apt-get upgrade.*\)$/\1# \2  # disabled: Bobcat kernel pin/'
    ) || { echo 'Back up your local installer changes before updating.' >&2; exit 1; }
    git -C "$src" restore --source=HEAD --staged --worktree -- scripts/install.sh
  fi
fi
git -C "$src" fetch --depth=1 "$upstream" "$revision"
git -C "$src" -c core.hooksPath=/dev/null checkout --detach "$revision"
[ "$(git -C "$src" rev-parse HEAD)" = "$revision" ]

cfg="$src/config"
[ -d "$cfg" ] && [ ! -L "$cfg" ] || { echo 'Unsafe config directory.' >&2; exit 1; }
chown -hR root:root "$cfg"
find "$cfg" -type d -exec chmod go-w {} +
find "$cfg" -type f -exec chmod go-w {} +
if [ -e "$cfg/local.yaml" ] || [ -L "$cfg/local.yaml" ]; then
  [ -f "$cfg/local.yaml" ] && [ ! -L "$cfg/local.yaml" ] \
    && [ "$(stat -c %h "$cfg/local.yaml")" = 1 ] \
    || { echo 'Expected a regular, unlinked local.yaml.' >&2; exit 1; }
  chmod 0600 "$cfg/local.yaml"
fi

# Limit dashboard privileges to its own service. Keep updates operator-run.
policy=$(mktemp /etc/sudoers.d/.meshpoint.XXXXXX)
install_script=
trap 'rm -f -- "$policy" ${install_script:+"$install_script"}' EXIT
printf '%s\n' \
  'meshpoint ALL=(root) NOPASSWD: /usr/bin/systemctl restart meshpoint, /usr/bin/systemctl stop meshpoint' \
  >"$policy"
chmod 0440 "$policy"
visudo -cf "$policy"
mv -fT -- "$policy" /etc/sudoers.d/meshpoint

# The pinned upstream installer assumes it controls config and sudoers.
# Keep Bobcat's policy and kernel in place and pin its HAL checkout as well.
install_script=$(mktemp "$src/scripts/.install-bobcat.XXXXXX")
git -C "$src" show "$revision:scripts/install.sh" | sed \
  -e '/^[[:space:]]*apt-get upgrade[[:space:]]/d' \
  -e '/^chown -R meshpoint:meshpoint .*\/config"/d' \
  -e '/^chown -R meshpoint:meshpoint .*\/config".*\/data"/d' \
  -e '/^cp .*sudoers-meshpoint.*sudoers.d\/meshpoint$/d' \
  -e '/^chmod 440 \/etc\/sudoers.d\/meshpoint$/d' \
  -e 's|^cp "${MESHPOINT_DIR}/${SERVICE_FILE}" /etc/systemd/system/meshpoint.service$|sed -e "/sudoers-meshpoint/d" -e "/chown -R meshpoint:meshpoint .*config/d" "${MESHPOINT_DIR}/${SERVICE_FILE}" > /etc/systemd/system/meshpoint.service|' \
  -e 's|git clone --depth 1 https://github.com/Lora-net/sx1302_hal.git "\$HAL_BUILD_DIR"|git init "$HAL_BUILD_DIR" \&\& git -C "$HAL_BUILD_DIR" fetch --depth=1 https://github.com/Lora-net/sx1302_hal.git 4b42025d1751e04632c0b04160e0d29dbbb222a5 \&\& git -C "$HAL_BUILD_DIR" checkout --detach FETCH_HEAD|' \
  >"$install_script"
bash "$install_script" --platform gateway
chgrp meshpoint "$cfg"
chmod 0750 "$cfg"
if [ -f "$cfg/local.yaml" ]; then
  chown meshpoint:meshpoint "$cfg/local.yaml"
  chmod 0600 "$cfg/local.yaml"
fi
INSTALL_MESHPOINT
  ok "Meshpoint installed"
}

# =============================================================================
#  Stage: configure for the UK
# =============================================================================
compute_tx_power() {
  # e.r.p. = conducted + (antenna dBi - 2.15) - cable loss
  # so     conducted_max = ERP_LIMIT - antenna dBd + cable loss
  TX_DBM="$(awk -v lim="$ERP_LIMIT_DBM" -v g="$ANTENNA_DBI" -v c="$CABLE_LOSS_DB" -v mx="$TX_MAX_DBM" '
    BEGIN {
      dbd = g - 2.15;
      v = lim - dbd + c;
      v = int(v);           # round down: the safe direction
      if (v > mx) v = mx;
      if (v < 0)  v = 0;
      print v;
    }')"
  info "antenna ${ANTENNA_DBI} dBi, cable loss ${CABLE_LOSS_DB} dB"
  info "max conducted TX to stay within ${ERP_LIMIT_DBM} dBm e.r.p. = ${TX_DBM} dBm"
}

do_configure() {
  step "Writing UK / EU868 configuration"
  compute_tx_power
  resolve_spi_path

  local py="$MESHPOINT_DIR/venv/bin/python"
  [ -x "$py" ] || py="$(command -v python3)"
  [ -x "$py" ] || die "no python3 available to write YAML"

  [ -f "$LOCAL_YAML" ] && run cp -a "$LOCAL_YAML" "$LOCAL_YAML.bak.$(date +%s)"

  if [ "$DRY_RUN" = "true" ]; then
    log "    [dry-run] would merge config into $LOCAL_YAML"
    return
  fi

  if [ ! -e "$LOCAL_YAML" ]; then
    install -m 0600 -o meshpoint -g meshpoint /dev/null "$LOCAL_YAML"
  fi

  MP_YAML="$LOCAL_YAML" MP_NAME="$DEV_NAME" MP_LAT="$LAT" MP_LON="$LON" MP_ALT="$ALT" \
  MP_SPI="$SPI_PATH" MP_RESET="$RESET_GPIO" MP_TX="$TX_DBM" MP_TXEN="$ENABLE_TX" \
  MP_KEY="$API_KEY" MP_OFFLINE="$OFFLINE" \
  "$py" - <<'PYEOF'
import os, sys
try:
    import yaml
except ImportError:
    sys.exit("PyYAML not available; cannot write local.yaml safely")

path = os.environ["MP_YAML"]
cfg = {}
if os.path.exists(path):
    with open(path) as f:
        cfg = yaml.safe_load(f) or {}

def deep(d, *keys):
    for k in keys:
        d = d.setdefault(k, {})
    return d

# --- identity -------------------------------------------------------------
dev = deep(cfg, "device")
dev["device_name"] = os.environ["MP_NAME"]
dev["latitude"]    = float(os.environ["MP_LAT"])
dev["longitude"]   = float(os.environ["MP_LON"])
dev["altitude"]    = float(os.environ["MP_ALT"])

# --- radio: UK / EU868 ----------------------------------------------------
# region EU_868 tunes to 869.525 MHz by default, inside the 869.4-869.65
# sub-band. frequency_mhz is deliberately NOT set: staying on the region
# default is what keeps the 10% duty cycle below lawful under IR 2030.
radio = deep(cfg, "radio")
radio["region"] = "EU_868"
radio["tx_power_dbm"] = int(os.environ["MP_TX"])

# --- capture: Bobcat SPI bus ---------------------------------------------
cap = deep(cfg, "capture")
cap["sources"] = ["concentrator"]
conc = deep(cfg, "capture", "concentrator")
conc["board"]     = "sx1302"
conc["spi_path"]  = os.environ["MP_SPI"]
conc["reset_pin"] = int(os.environ["MP_RESET"])

# --- transmit -------------------------------------------------------------
tx = deep(cfg, "transmit")
tx["enabled"] = os.environ["MP_TXEN"] == "true"
tx["tx_power_dbm"] = int(os.environ["MP_TX"])
# Meshpoint auto-derives 1% for EU_868, which is the conservative figure for
# the 868.0-868.6 sub-band. At the EU_868 default of 869.525 MHz, Ofcom
# IR 2030 permits 10%. Set it explicitly. If you ever pin radio.frequency_mhz
# outside 869.4-869.65, remove this line.
tx["max_duty_cycle_percent"] = 10.0

# --- upstream -------------------------------------------------------------
up = deep(cfg, "upstream")
up["auth_token"] = os.environ["MP_KEY"]
up["enabled"] = os.environ["MP_OFFLINE"] != "true"

with open(path, "w") as f:
    yaml.safe_dump(cfg, f, sort_keys=False, default_flow_style=False)
print("wrote", path)
PYEOF

  ok "local.yaml written (region EU_868, TX ${TX_DBM} dBm, duty cycle 10%)"
  [ "$ENABLE_TX" = "true" ] && warn "TX is ENABLED — confirm the antenna is attached." \
                            || info "TX left disabled (default). Enable on the Radio tab or re-run with --enable-tx."

  # Service user needs access to the SPI device.
  run usermod -aG dialout meshpoint || warn "could not add meshpoint to dialout (user may not exist yet)"
}

# =============================================================================
#  Stage: systemd drop-in
# =============================================================================
do_dropin() {
  step "Installing systemd drop-in"
  local d=/etc/systemd/system/meshpoint.service.d
  mkdir -p "$d"
  local f="$d/override.conf"
  [ -f "$f" ] && run cp -a "$f" "$f.bak.$(date +%s)"

  # Byte-for-byte the block from docs/BOBCAT-300.md, with the GPIO numbers
  # and SPI path substituted. Writing override.conf directly is the
  # non-interactive equivalent of `systemctl edit meshpoint`.
  local spi_base="${SPI_PATH%.*}"   # /dev/spidev5.0 -> /dev/spidev5

  if [ "$DRY_RUN" = "true" ]; then
    log "    [dry-run] would write $f"
    return
  fi

  cat >"$f" <<EOF
[Service]
ExecStartPre=

ExecStartPre=+/bin/sh -c '[ ! -e /dev/spidev0.0 ] && ln -sf ${spi_base}.0 /dev/spidev0.0 || true'
ExecStartPre=+/bin/sh -c '[ ! -e /dev/spidev0.1 ] && ln -sf ${spi_base}.1 /dev/spidev0.1 || true'

ExecStartPre=+/bin/sh -c 'chown root:dialout ${spi_base}.* && chmod 660 ${spi_base}.* || true'

ExecStartPre=+/bin/sh -c '[ ! -d /sys/class/gpio/gpio${RESET_GPIO} ] && echo ${RESET_GPIO} > /sys/class/gpio/export || true'
ExecStartPre=+/bin/sh -c '[ ! -d /sys/class/gpio/gpio${PA_GPIO} ] && echo ${PA_GPIO} > /sys/class/gpio/export || true'
ExecStartPre=+/bin/sleep 0.2

ExecStartPre=+/bin/sh -c 'echo out > /sys/class/gpio/gpio${RESET_GPIO}/direction'
ExecStartPre=+/bin/sh -c 'echo out > /sys/class/gpio/gpio${PA_GPIO}/direction'

ExecStartPre=+/bin/sh -c 'echo 1 > /sys/class/gpio/gpio${PA_GPIO}/value'
ExecStartPre=+/bin/sh -c 'echo 0 > /sys/class/gpio/gpio${RESET_GPIO}/value'
ExecStartPre=+/bin/sleep 0.3
ExecStartPre=+/bin/sh -c 'echo 1 > /sys/class/gpio/gpio${RESET_GPIO}/value'
ExecStartPre=+/bin/sleep 0.3
ExecStartPre=+/bin/sh -c 'echo 0 > /sys/class/gpio/gpio${RESET_GPIO}/value'

ExecStartPre=+/bin/sleep 1.5
EOF
  ok "wrote $f"
  run systemctl daemon-reload
}

# =============================================================================
#  Stage: verify
# =============================================================================
do_verify() {
  step "Verifying"
  run systemctl restart meshpoint || warn "meshpoint restart returned non-zero"
  info "waiting 25s for the concentrator to come up..."
  sleep 25

  local j; j="$(journalctl -u meshpoint -n 400 --no-pager 2>/dev/null || true)"

  if echo "$j" | grep -qi 'chip version.*0x10\|0x10'; then
    ok "SX1302 answered — chip version 0x10"
  elif echo "$j" | grep -qi '0x00'; then
    warn "chip version 0x00 — the concentrator is not responding."
    warn "Most likely: wrong GPIO reset pin, wrong SPI bus, or kernel drift."
    warn "Try: sudo $SELF --reset, then re-run with --reset-gpio / --spi-path."
    warn "Power-cycle fully (10s off) WITH the antenna connected before retrying."
  else
    warn "no chip version line seen yet — check: journalctl -u meshpoint -f"
  fi

  echo "$j" | grep -qi 'lgw_start' && ok "lgw_start() referenced in logs" || true
  if systemctl is-active --quiet meshpoint; then
    ok "meshpoint service is active"
  else
    warn "meshpoint service is NOT active"
    log "Recent meshpoint log:"
    printf '%s\n' "$j" | tail -n 40 | tee -a "$LOG" >&2
    die "Meshpoint failed to stay active. Fix the service error above, then run:
     sudo $SELF"
  fi

  local ip; ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  log ""
  log "${BLD}Dashboard:${N} http://${ip:-<device-ip>}:8080"
  log "Set an admin password at /setup on first visit (8 chars minimum)."
  log ""
  log "${BLD}UK settings applied${N}"
  log "  region              EU_868 (869.525 MHz, inside 869.4-869.65)"
  log "  TX power            ${TX_DBM:-?} dBm conducted  ->  <= ${ERP_LIMIT_DBM} dBm e.r.p."
  log "                      with a ${ANTENNA_DBI} dBi antenna and ${CABLE_LOSS_DB} dB cable loss"
  log "  duty cycle          10% (Ofcom IR 2030 for this sub-band)"
  log "  transmit.enabled    ${ENABLE_TX}"
  log ""
  log "If you change the antenna, re-run with the new --antenna-dbi."
}

# =============================================================================
#  Auto-resume across reboots
# =============================================================================
install_resume_unit() {
  [ "$AUTO_RESUME" = "true" ] || return 0
  [ "$DRY_RUN" = "true" ] && return 0
  cat >"$RESUME_UNIT" <<EOF
[Unit]
Description=Resume meshpoint-uk-setup after reboot
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$SELF
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable meshpoint-uk-setup-resume.service >/dev/null 2>&1 || true
}

remove_resume_unit() {
  [ -f "$RESUME_UNIT" ] || return 0
  systemctl disable meshpoint-uk-setup-resume.service >/dev/null 2>&1 || true
  rm -f "$RESUME_UNIT"
  systemctl daemon-reload
}

reboot_now() {
  local next="$1"
  set_stage "$next"
  install_resume_unit
  log ""
  if [ "$AUTO_RESUME" = "true" ]; then
    log "${BLD}Rebooting.${N} Setup resumes automatically at next boot."
    log "Watch with: sudo tail -f $LOG"
  else
    log "${BLD}Reboot now, then run this same command again:${N}"
    log "  sudo $SELF"
  fi
  log ""
  if [ "$DRY_RUN" = "true" ]; then log "[dry-run] would reboot"; exit 0; fi
  [ "$AUTO_RESUME" = "true" ] && { sleep 3; systemctl reboot; }
  exit 0
}

# =============================================================================
#  Main
# =============================================================================
log ""
log "${BLD}meshpoint-uk-setup v$VERSION${N}  —  $(date -Is)"
log "stage: $(stage)   dry-run: $DRY_RUN"
[ "$DRY_RUN" = "true" ] && warn "DRY RUN — nothing will be changed."

preflight
detect_hardware

case "$(stage)" in
  init)
    do_hold
    do_spi_overlay
    reboot_now "post_spi"
    ;;
  post_spi)
    resolve_spi_path
    do_install
    do_configure
    do_dropin
    reboot_now "verify"
    ;;
  verify)
    resolve_spi_path
    compute_tx_power
    do_verify
    set_stage "done"
    remove_resume_unit
    log ""
    log "${G}${BLD}Setup complete.${N}"
    log ""
    log "Full health check any time:"
    log "  sudo $(dirname "$SELF")/meshpoint-doctor.sh"
    log "Guided diagnosis (paste the JSON into the wizard Diagnose section):"
    log "  sudo $(dirname "$SELF")/meshpoint-doctor.sh --json"
    ;;
  done)
    ok "Already complete. Re-run with --reset to start over."
    remove_resume_unit
    ;;
  *)
    die "unknown stage '$(stage)' — run with --reset"
    ;;
esac
