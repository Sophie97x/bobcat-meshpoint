#!/usr/bin/env bash
# =============================================================================
#  meshpoint-doctor.sh
#
#  Checks every known failure mode of a Bobcat-hosted Meshpoint and prints a
#  specific remedy for each problem found. Safe to run at any time — it only
#  reads, it never changes anything.
#
#  RUNS ON THE BOBCAT.
#
#  Usage:
#    sudo ./meshpoint-doctor.sh              # human-readable report
#    sudo ./meshpoint-doctor.sh --json       # machine-readable
#    sudo ./meshpoint-doctor.sh --json | pbcopy   # paste into the web wizard
#
#  Exit code = number of FAIL checks (0 = all good).
# =============================================================================

set -uo pipefail   # deliberately NOT -e: a failing check must not abort the run

JSON="false"
case "${1:-}" in
  --json)    JSON="true" ;;
  -h|--help) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "")        ;;
  *)         echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
esac

MESHPOINT_DIR="/opt/meshpoint"
LOCAL_YAML="$MESHPOINT_DIR/config/local.yaml"
DROPIN="/etc/systemd/system/meshpoint.service.d/override.conf"

if [ -t 1 ] && [ "$JSON" = "false" ]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; D=$'\e[2m'; BLD=$'\e[1m'; N=$'\e[0m'
else R=""; G=""; Y=""; B=""; D=""; BLD=""; N=""; fi

PASS=0; WARN=0; FAIL=0
JSON_ITEMS=()

esc() { printf '%s' "${1//\"/\\\"}" | tr -d '\000-\037'; }

# report ID STATUS "label" "detail" "fix"
report() {
  local id="$1" st="$2" label="$3" detail="${4:-}" fix="${5:-}"
  case "$st" in
    pass) PASS=$((PASS+1)) ;;
    warn) WARN=$((WARN+1)) ;;
    fail) FAIL=$((FAIL+1)) ;;
  esac
  if [ "$JSON" = "true" ]; then
    JSON_ITEMS+=("{\"id\":\"$(esc "$id")\",\"status\":\"$st\",\"label\":\"$(esc "$label")\",\"detail\":\"$(esc "$detail")\",\"fix\":\"$(esc "$fix")\"}")
  else
    local tag
    case "$st" in
      pass) tag="${G}  PASS${N}" ;;
      warn) tag="${Y}  WARN${N}" ;;
      fail) tag="${R}  FAIL${N}" ;;
    esac
    printf '%s  %s\n' "$tag" "$label"
    [ -n "$detail" ] && printf '        %s%s%s\n' "$D" "$detail" "$N"
    [ -n "$fix" ] && [ "$st" != "pass" ] && printf '        %s-> %s%s\n' "$B" "$fix" "$N"
  fi
}

section() { [ "$JSON" = "false" ] && printf '\n%s%s%s\n' "$BLD" "$1" "$N"; return 0; }

[ "$JSON" = "false" ] && {
  printf '\n%s=========================================%s\n' "$BLD" "$N"
  printf '%s  Meshpoint doctor — Bobcat 300 / UK      %s\n' "$BLD" "$N"
  printf '%s=========================================%s\n' "$BLD" "$N"
  printf '%s%s%s\n' "$D" "$(date -Is)" "$N"
}

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo — several checks need root." >&2; exit 99; }

# =============================================================================
section "Host"
# =============================================================================
ARCH="$(uname -m)"
if [ "$ARCH" = "aarch64" ]; then
  report arch pass "Architecture is aarch64" "$ARCH"
else
  report arch fail "Architecture is not aarch64" "$ARCH" \
    "Meshpoint requires 64-bit userspace. Reflash with the correct Armbian image."
fi

DT=""; [ -r /proc/device-tree/model ] && DT="$(tr -d '\0' </proc/device-tree/model)"
if echo "$DT" | grep -qi 'rk3566\|rockchip\|bobcat'; then
  report host pass "Rockchip host detected" "$DT"
elif [ -n "$DT" ]; then
  report host warn "Host does not look like a Bobcat" "$DT" \
    "If this is a Raspberry Pi, use the standard Meshpoint install, not the Bobcat path."
else
  report host warn "Could not read /proc/device-tree/model" "" "Not fatal, but model detection is degraded."
fi

UB="$(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -E '^linux-u-boot-.*-current$' | head -1)"
if echo "$UB" | grep -q '29x'; then
  report model pass "Model family: G290/G295 (29x)" "$UB"
elif [ -n "$UB" ]; then
  report model warn "Model family is not the validated 29x series" "$UB" \
    "GPIO 149/147 and spi5-m1 are G295 values. If the concentrator fails, see Appendix A of GUIDE.md."
else
  report model warn "No U-Boot package found" "" "Model family could not be determined."
fi

FREE_MB="$(df -Pm / | awk 'NR==2{print $4}')"
if [ "${FREE_MB:-0}" -ge 2000 ]; then
  report disk pass "Disk space OK" "${FREE_MB} MB free on /"
elif [ "${FREE_MB:-0}" -ge 500 ]; then
  report disk warn "Disk space is low" "${FREE_MB} MB free on /" \
    "The HAL build and venv need room. Free space before re-running install.sh."
else
  report disk fail "Disk space critically low" "${FREE_MB} MB free on /" \
    "Free up space: sudo apt-get clean && sudo journalctl --vacuum-size=50M"
fi

# Clock skew breaks TLS to the upstream and git.
if command -v timedatectl >/dev/null 2>&1; then
  if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -q yes; then
    report clock pass "System clock is NTP-synchronised" "$(date -Is)"
  else
    report clock warn "Clock not confirmed synchronised" "$(date -Is)" \
      "A wrong clock causes TLS failures to meshradar.io and git. Fix: sudo timedatectl set-ntp true"
  fi
fi

# =============================================================================
section "Kernel pin (the thing most likely to break everything)"
# =============================================================================
HELD="$(apt-mark showhold 2>/dev/null)"
EXPECTED="$(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -E \
  '^linux-image-current-rockchip64$|^linux-dtb-current-rockchip64$|^linux-u-boot-.*-current$')"
MISSING=""
for p in $EXPECTED; do
  echo "$HELD" | grep -qx "$p" || MISSING="$MISSING $p"
done
if [ -z "$EXPECTED" ]; then
  report holds fail "No kernel/DTB/U-Boot packages installed?" "" \
    "Check: dpkg -l | grep -E 'u-boot|linux-image|linux-dtb'"
elif [ -z "$MISSING" ]; then
  report holds pass "All kernel packages held" "$(echo "$EXPECTED" | tr '\n' ' ')"
else
  report holds fail "Kernel packages NOT held:$MISSING" "held: $(echo "$HELD" | tr '\n' ' ')" \
    "Run: sudo apt-mark hold$MISSING   — without this an apt upgrade will break SPI."
fi

INST="$MESHPOINT_DIR/scripts/install.sh"
if [ -f "$INST" ]; then
  if grep -qE '^[[:space:]]*apt-get upgrade' "$INST"; then
    report installsh fail "apt-get upgrade is ACTIVE in install.sh" "$INST" \
      "Comment it out before re-running install.sh, or the pinned kernel gets replaced."
  else
    report installsh pass "apt-get upgrade is neutralised in install.sh"
  fi
fi

# =============================================================================
section "SPI / concentrator bus"
# =============================================================================
ENVF=/boot/armbianEnv.txt
if [ -f "$ENVF" ]; then
  if grep -qE '^overlays=.*spi5-m1' "$ENVF"; then
    report overlay pass "spi5-m1 overlay configured" "$(grep '^overlays=' "$ENVF")"
  else
    report overlay fail "spi5-m1 overlay missing from $ENVF" "$(grep '^overlays=' "$ENVF" 2>/dev/null || echo 'no overlays= line')" \
      "Add spi5-m1 to the overlays= line and reboot."
  fi
else
  report overlay fail "$ENVF not found" "" "Is this Armbian?"
fi

SPIDEVS="$(ls /dev/spidev* 2>/dev/null | tr '\n' ' ')"
if [ -e /dev/spidev5.0 ]; then
  report spidev pass "Concentrator bus present" "/dev/spidev5.0 (all: $SPIDEVS)"
elif [ -n "$SPIDEVS" ]; then
  report spidev warn "/dev/spidev5.0 absent, other buses present" "$SPIDEVS" \
    "Your board may use a different bus. Re-run setup with --spi-path <one of the above>."
else
  report spidev fail "No /dev/spidev* devices at all" "" \
    "The overlay did not load. Check: ls /boot/dtb/rockchip/overlay/ | grep spi ; dmesg | grep -i spi"
fi

if [ -e /dev/spidev5.0 ]; then
  PERMS="$(stat -c '%U:%G %a' /dev/spidev5.0 2>/dev/null)"
  if echo "$PERMS" | grep -q 'dialout 660'; then
    report spiperm pass "SPI device permissions correct" "$PERMS"
  else
    report spiperm warn "SPI permissions unexpected" "$PERMS" \
      "The drop-in sets root:dialout 660 at service start. Harmless if the service is stopped."
  fi
fi

# =============================================================================
section "GPIO"
# =============================================================================
for pin_desc in "149:concentrator reset" "147:TX amplifier rail"; do
  pin="${pin_desc%%:*}"; desc="${pin_desc#*:}"
  if [ -d "/sys/class/gpio/gpio$pin" ]; then
    dir="$(cat "/sys/class/gpio/gpio$pin/direction" 2>/dev/null)"
    report "gpio$pin" pass "GPIO $pin exported ($desc)" "direction=$dir"
  else
    report "gpio$pin" warn "GPIO $pin not exported ($desc)" "" \
      "Exported by the drop-in at service start. Only a problem if the service is running."
  fi
done

if [ ! -d /sys/class/gpio ]; then
  report gpiosys fail "/sys/class/gpio missing" "" \
    "The sysfs GPIO interface is unavailable; the drop-in reset sequence cannot work."
fi

# =============================================================================
section "Meshpoint install"
# =============================================================================
if [ -d "$MESHPOINT_DIR/.git" ]; then
  VER="$(git -C "$MESHPOINT_DIR" describe --tags 2>/dev/null || git -C "$MESHPOINT_DIR" rev-parse --short HEAD 2>/dev/null)"
  BR="$(git -C "$MESHPOINT_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null)"
  report installed pass "Meshpoint present" "branch=$BR rev=$VER"
  [ "$BR" = "main" ] || report branch warn "Not on branch main" "branch=$BR" \
    "Gateway installs should track main: sudo git -C $MESHPOINT_DIR checkout main"
else
  report installed fail "Meshpoint not installed at $MESHPOINT_DIR" "" \
    "Run the setup script, or: sudo git clone https://github.com/KMX415/meshpoint.git $MESHPOINT_DIR"
fi

if [ -x "$MESHPOINT_DIR/venv/bin/python" ]; then
  report venv pass "Python venv present"
else
  report venv warn "No venv at $MESHPOINT_DIR/venv" "" "install.sh may not have completed."
fi

if id meshpoint >/dev/null 2>&1; then
  if id -nG meshpoint | tr ' ' '\n' | grep -qx dialout; then
    report dialout pass "Service user is in dialout"
  else
    report dialout fail "meshpoint user NOT in dialout" "$(id -nG meshpoint)" \
      "Run: sudo usermod -aG dialout meshpoint && sudo systemctl restart meshpoint"
  fi
else
  report dialout warn "meshpoint user does not exist" "" "Created by install.sh."
fi

# =============================================================================
section "Configuration"
# =============================================================================
if [ -f "$LOCAL_YAML" ]; then
  report yaml pass "local.yaml present" "$LOCAL_YAML"

  PY="$MESHPOINT_DIR/venv/bin/python"; [ -x "$PY" ] || PY="$(command -v python3)"
  if [ -x "$PY" ]; then
    CFG="$("$PY" - "$LOCAL_YAML" <<'PYEOF' 2>/dev/null
import sys,yaml
try: c=yaml.safe_load(open(sys.argv[1])) or {}
except Exception as e: print("PARSE_ERROR",e); raise SystemExit
g=lambda *k: (lambda d: d)(c) and __import__("functools").reduce(lambda d,x: (d or {}).get(x) if isinstance(d,dict) else None,k,c)
print("region",   g("radio","region"))
print("freq",     g("radio","frequency_mhz"))
print("radiotx",  g("radio","tx_power_dbm"))
print("spi",      g("capture","concentrator","spi_path"))
print("reset",    g("capture","concentrator","reset_pin"))
print("board",    g("capture","concentrator","board"))
print("txen",     g("transmit","enabled"))
print("txdbm",    g("transmit","tx_power_dbm"))
print("duty",     g("transmit","max_duty_cycle_percent"))
print("token",    "SET" if g("upstream","auth_token") else "MISSING")
print("upen",     g("upstream","enabled"))
PYEOF
)"
    if echo "$CFG" | grep -q PARSE_ERROR; then
      report yamlparse fail "local.yaml does not parse as YAML" "" \
        "Restore a backup: ls $MESHPOINT_DIR/config/local.yaml.bak.*"
    else
      val() { echo "$CFG" | awk -v k="$1" '$1==k{$1="";sub(/^ /,"");print}'; }

      REGION="$(val region)"
      if [ "$REGION" = "EU_868" ]; then
        report region pass "Region is EU_868 (correct for the UK)"
      else
        report region fail "Region is '$REGION', not EU_868" "" \
          "UK operation requires EU_868. Set radio.region: \"EU_868\" in local.yaml and restart."
      fi

      FREQ="$(val freq)"
      DUTY="$(val duty)"
      if [ "$FREQ" = "None" ] || [ -z "$FREQ" ]; then
        report freq pass "No frequency pinned — uses EU_868 default 869.525 MHz" "inside the 869.4-869.65 sub-band"
        if [ "$DUTY" = "10.0" ] || [ "$DUTY" = "10" ]; then
          report duty pass "Duty cycle 10% — lawful at this frequency under IR 2030"
        elif [ "$DUTY" = "None" ] || [ -z "$DUTY" ]; then
          report duty warn "Duty cycle not set — Meshpoint will auto-derive 1% for EU_868" "" \
            "Ofcom permits 10% at 869.525 MHz. Set transmit.max_duty_cycle_percent: 10.0 to use your full lawful airtime."
        else
          report duty warn "Duty cycle set to ${DUTY}%" "" "10.0 is the lawful maximum here."
        fi
      else
        report freq warn "Frequency pinned to ${FREQ} MHz" "" \
          "If this is in 868.0-868.6, the lawful duty cycle is 1%, not 10%. Check transmit.max_duty_cycle_percent."
        if [ "$DUTY" = "10.0" ] || [ "$DUTY" = "10" ]; then
          report dutyrisk fail "10% duty cycle with a pinned frequency of ${FREQ} MHz" "" \
            "10% is only lawful in 869.4-869.65. Either unset radio.frequency_mhz or lower the duty cycle to 1.0."
        fi
      fi

      TXDBM="$(val txdbm)"
      if [ -n "$TXDBM" ] && [ "$TXDBM" != "None" ]; then
        if [ "$TXDBM" -le 27 ] 2>/dev/null; then
          report txpower pass "TX power ${TXDBM} dBm conducted" "e.r.p. depends on antenna gain — see the wizard calculator"
        else
          report txpower fail "TX power ${TXDBM} dBm exceeds the 27 dBm ceiling" "" \
            "Lower transmit.tx_power_dbm. 27 dBm e.r.p. is the IR 2030 limit for this sub-band."
        fi
      fi

      SPI="$(val spi)"
      if [ -n "$SPI" ] && [ "$SPI" != "None" ]; then
        if [ -e "$SPI" ]; then
          report cfgspi pass "Configured SPI path exists" "$SPI"
        else
          report cfgspi fail "Configured SPI path does not exist: $SPI" "present: $SPIDEVS" \
            "Fix capture.concentrator.spi_path in local.yaml to a real device."
        fi
      else
        report cfgspi fail "capture.concentrator.spi_path not set" "" \
          "Set it to /dev/spidev5.0 (Bobcat default)."
      fi

      RESET="$(val reset)"
      [ "$RESET" = "149" ] && report cfgreset pass "reset_pin 149 (G295 value)" \
        || report cfgreset warn "reset_pin is $RESET" "" "149 is the documented G295 value."

      [ "$(val board)" = "sx1302" ] && report cfgboard pass "board sx1302" \
        || report cfgboard warn "board is $(val board)" "" "Bobcat carries an SX1302."

      [ "$(val token)" = "SET" ] && report token pass "upstream.auth_token present" \
        || report token fail "upstream.auth_token missing" "" \
             "Meshpoint will not start without it, even offline. Free key: https://meshradar.io"

      TXEN="$(val txen)"
      if [ "$TXEN" = "True" ]; then
        report txen pass "Transmit enabled" "confirm the antenna is attached"
      else
        report txen warn "Transmit disabled" "" "RX only. Enable on the Radio tab, or re-run setup with --enable-tx."
      fi
    fi
  fi
else
  report yaml fail "local.yaml not found" "$LOCAL_YAML" "Run the setup script, or sudo meshpoint setup."
fi

# =============================================================================
section "systemd drop-in"
# =============================================================================
if [ -f "$DROPIN" ]; then
  report dropin pass "Drop-in present" "$DROPIN"
  for needle in "ln -sf" "gpio" "chmod 660"; do
    grep -q -- "$needle" "$DROPIN" || report dropinpart warn "Drop-in missing '$needle' lines" "" \
      "Compare against Phase 6 of GUIDE.md — an incomplete drop-in usually shows up as chip version 0x00."
  done
  if grep -Eq 'ExecStartPre=.*(sudoers|chown.*meshpoint.*config)' "$DROPIN"; then
    report dropinsecurity fail "Drop-in still uses the retired policy setup" "" \
    "Replace the drop-in using Phase 6 of the current GUIDE.md."
  fi
  grep -qE '^ExecStartPre=$' "$DROPIN" \
    && report dropinreset pass "Drop-in clears inherited ExecStartPre" \
    || report dropinreset warn "Drop-in does not clear inherited ExecStartPre" "" \
         "The bare 'ExecStartPre=' line is required, otherwise Pi-oriented commands still run."
else
  report dropin fail "No systemd drop-in at $DROPIN" "" \
    "Without it the service looks for /dev/spidev0.0 and Pi GPIO numbering. See Phase 6."
fi

# =============================================================================
section "Service and radio"
# =============================================================================
if systemctl list-unit-files 2>/dev/null | grep -q '^meshpoint.service'; then
  if systemctl is-active --quiet meshpoint; then
    UP="$(systemctl show -p ActiveEnterTimestamp --value meshpoint 2>/dev/null)"
    report service pass "meshpoint service active" "since $UP"
  else
    ST="$(systemctl is-failed meshpoint 2>/dev/null)"
    report service fail "meshpoint service not active ($ST)" \
      "$(journalctl -u meshpoint -n 3 --no-pager 2>/dev/null | tr '\n' ' ')" \
      "Look at: journalctl -u meshpoint -n 80 --no-pager"
  fi
else
  report service fail "meshpoint.service not installed" "" "install.sh installs the unit."
fi

J="$(journalctl -u meshpoint -n 600 --no-pager 2>/dev/null)"
if echo "$J" | grep -qi '0x10'; then
  report chip pass "SX1302 responding — chip version 0x10"
elif echo "$J" | grep -qi '0x12'; then
  report chip pass "SX1303 responding — chip version 0x12"
elif echo "$J" | grep -qi '0x00'; then
  report chip fail "Chip version 0x00 — concentrator not responding" \
    "$(echo "$J" | grep -i '0x00' | tail -1)" \
    "In order: (1) confirm kernel packages still held, (2) check the drop-in GPIO reset sequence, (3) full power-cycle 10s+ WITH the antenna attached, (4) if G285, the GPIO pins are likely wrong — see Appendix A."
else
  report chip warn "No chip version line in recent logs" "" "Restart and watch: journalctl -u meshpoint -f"
fi

if echo "$J" | grep -qi 'lgw_start'; then
  echo "$J" | grep -qi 'lgw_start.*fail\|failed to start' \
    && report lgw fail "lgw_start() failed" "$(echo "$J" | grep -i 'lgw_start' | tail -1)" \
         "Usually the reset sequence or SPI path. Power-cycle fully before retrying." \
    || report lgw pass "lgw_start() reached"
fi

if echo "$J" | grep -qi 'lgw_receive returned'; then
  LAST="$(echo "$J" | grep -i 'lgw_receive returned' | tail -1)"
  report rx pass "Receiving packets" "$LAST"
else
  report rx warn "No RX activity in recent logs" "" \
    "Normal on a quiet mesh. Confirm the antenna is connected and the region is EU_868."
fi

if echo "$J" | grep -qi 'permission denied'; then
  report perm fail "Permission errors in the journal" "$(echo "$J" | grep -i 'permission denied' | tail -1)" \
    "Check the meshpoint user is in dialout and the drop-in chmod lines run."
fi

if echo "$J" | grep -qiE 'null bytes|loose object is corrupt'; then
  report corrupt fail "Signs of storage corruption in logs" "" \
    "A bad write, usually from a power event or failing SD card. See TROUBLESHOOTING.md > recovering from a corrupted install."
fi

if echo "$J" | grep -qi '401\|403'; then
  report upstream warn "Upstream auth error (401/403) in logs" "" \
    "Bad or revoked Meshradar API key. Get a new one at meshradar.io and update upstream.auth_token."
fi

# Dashboard reachable?
if command -v ss >/dev/null 2>&1; then
  if ss -ltn 2>/dev/null | grep -q ':8080'; then
    IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    report dash pass "Dashboard listening on :8080" "http://${IP:-<ip>}:8080"
  else
    report dash warn "Nothing listening on :8080" "" "Expected once the service is healthy."
  fi
fi

# =============================================================================
#  Output
# =============================================================================
if [ "$JSON" = "true" ]; then
  printf '{"generated":"%s","summary":{"pass":%d,"warn":%d,"fail":%d},"checks":[' "$(date -Is)" "$PASS" "$WARN" "$FAIL"
  first=1
  for it in "${JSON_ITEMS[@]}"; do
    [ $first -eq 1 ] && first=0 || printf ','
    printf '%s' "$it"
  done
  printf ']}\n'
else
  printf '\n%s=========================================%s\n' "$BLD" "$N"
  printf '  %sPASS %d%s   %sWARN %d%s   %sFAIL %d%s\n' "$G" "$PASS" "$N" "$Y" "$WARN" "$N" "$R" "$FAIL" "$N"
  printf '%s=========================================%s\n' "$BLD" "$N"
  if [ "$FAIL" -eq 0 ] && [ "$WARN" -eq 0 ]; then
    printf '\n%sEverything checks out.%s\n\n' "$G" "$N"
  else
    printf '\nFix FAIL items first — WARNs are often expected depending on state.\n'
    printf 'For a guided view: %ssudo %s --json%s and paste into the wizard Diagnose section\n\n' "$B" "$0" "$N"
  fi
fi

exit "$FAIL"
