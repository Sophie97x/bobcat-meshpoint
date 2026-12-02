#!/usr/bin/env bash
# =============================================================================
#  flash-sd.sh
#
#  RUNS ON YOUR MAC. Downloads the right Bobcat-Armbian image for your model
#  and writes it to an SD card, with guardrails so you cannot casually
#  overwrite your own disk.
#
#  This is the one part that cannot be automated away: after writing the card
#  you have to physically insert it and power-cycle the Bobcat.
#
#  Usage:
#    ./flash-sd.sh --model G295          # or G290 / G285
#    ./flash-sd.sh --model G295 --disk /dev/disk4
#    ./flash-sd.sh --list                # show removable disks and exit
#
#  Models:
#    G295 / G290  eMMC flasher image. Boots from SD, writes Armbian to
#                 internal eMMC, overwrites stock firmware permanently.
#    G285         SD-boot image. Runs from the card forever; nothing is
#                 written to eMMC. Reversible — pull the card to go back.
#    G280         No image released. This script will refuse.
# =============================================================================

set -euo pipefail

BASE="https://github.com/sicXnull/Bobcat-Armbian/releases/download/1.0"
IMG_29X="Bobcat29X_EMMC_Flasher.img.xz"
SHA_29X="f797aaff9406e8db66a5c49075ac569e070a2ddc25b84de38b6995d621b56889"
IMG_285="BobcatArmbian285.img.xz"
SHA_285="a75f1ca460f982ad435aa7fd8d94cb24192a64bdf855fc5610a0eb9f82195270"

MODEL=""
DISK=""

if [ -t 1 ]; then R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; BLD=$'\e[1m'; N=$'\e[0m'
else R=""; G=""; Y=""; B=""; BLD=""; N=""; fi
info() { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$G" "$N" "$*"; }
warn() { printf '%s  !!%s %s\n' "$Y" "$N" "$*"; }
die()  { printf '%sERROR:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

list_disks() {
  info "Removable / external disks:"
  diskutil list external physical 2>/dev/null || diskutil list
}

while [ $# -gt 0 ]; do
  case "$1" in
    --model) MODEL="$(echo "${2:-}" | tr '[:lower:]' '[:upper:]')"; shift 2 ;;
    --disk)  DISK="${2:-}"; shift 2 ;;
    --list)  list_disks; exit 0 ;;
    -h|--help) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[ "$(uname -s)" = "Darwin" ] || die "This helper is macOS-only (uses diskutil).
     On Linux use dd directly — see Phase 1 of GUIDE.md."

case "$MODEL" in
  G295|G290) IMG="$IMG_29X"; SHA256="$SHA_29X"; MODE="emmc" ;;
  G285)      IMG="$IMG_285"; SHA256="$SHA_285"; MODE="sd" ;;
  G280)      die "No Armbian image has been released for the G280 yet.
     Watch https://github.com/sicXnull/Bobcat-Armbian/releases" ;;
  "")        die "--model is required (G295, G290, or G285). --list shows your disks." ;;
  *)         die "unknown model '$MODEL' — expected G295, G290, G285" ;;
esac

info "model $MODEL  ->  $IMG"
[ "$MODE" = "emmc" ] \
  && warn "This image OVERWRITES the Bobcat's internal storage permanently." \
  || info "This image runs from the SD card; internal eMMC is left untouched."

# ---------------------------------------------------------------------------
#  Download
# ---------------------------------------------------------------------------
# A private directory ensures a stale or replaced decompressed image is never reused.
WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/bobcat-armbian.XXXXXX")"
XZ="$WORKDIR/$IMG"
RAW="${XZ%.xz}"
trap 'rm -f -- "$XZ" "$RAW"; rmdir -- "$WORKDIR"' EXIT

info "downloading (this is a few hundred MB)..."
curl --proto '=https' --proto-redir '=https' -fL --progress-bar -o "$XZ" "$BASE/$IMG" \
  || die "download failed"
(
  cd "$WORKDIR"
  printf '%s  %s\n' "$SHA256" "$IMG" | shasum -a 256 -c -
) || die "release image checksum mismatch"
ok "verified download"

info "decompressing..."
xz -d -k "$XZ" || die "xz failed"
ok "decompressed to $RAW"

# ---------------------------------------------------------------------------
#  Pick the target disk
# ---------------------------------------------------------------------------
if [ -z "$DISK" ]; then
  echo
  list_disks
  echo
  read -r -p "Target disk identifier (e.g. disk4, or full /dev/disk4): " DISK
fi
DISK="${DISK#/dev/}"
DISK="${DISK#r}"
[ -n "$DISK" ] || die "no disk given"

DEV="/dev/$DISK"
RDEV="/dev/r$DISK"
[ -e "$DEV" ] || die "$DEV does not exist"

# Guardrails: refuse internal disks outright.
INFO="$(diskutil info "$DEV" 2>/dev/null || true)"
[ -n "$INFO" ] || die "diskutil could not read $DEV"

IS_INTERNAL="$(echo "$INFO" | awk -F: '/Device Location/ {gsub(/ /,"",$2); print $2}')"
IS_REMOVABLE="$(echo "$INFO" | awk -F: '/Removable Media/ {gsub(/ /,"",$2); print $2}')"
DISK_SIZE="$(echo "$INFO" | awk -F: '/Disk Size/ {print $2}' | sed 's/^ *//')"
DISK_NAME="$(echo "$INFO" | awk -F: '/Device \/ Media Name/ {print $2}' | sed 's/^ *//')"

echo
info "target: $DEV"
info "  name:      ${DISK_NAME:-unknown}"
info "  size:      ${DISK_SIZE:-unknown}"
info "  location:  ${IS_INTERNAL:-unknown}"
info "  removable: ${IS_REMOVABLE:-unknown}"

if [ "$IS_INTERNAL" = "Internal" ]; then
  die "$DEV is an INTERNAL disk. Refusing. That is your Mac's own storage."
fi

echo
warn "Everything on $DEV will be destroyed."
read -r -p "Type ERASE to continue: " CONFIRM
[ "$CONFIRM" = "ERASE" ] || die "aborted"

# ---------------------------------------------------------------------------
#  Write
# ---------------------------------------------------------------------------
info "unmounting $DEV..."
diskutil unmountDisk "$DEV" || die "could not unmount $DEV"

info "writing (several minutes; sudo will prompt)..."
# rdisk is the raw device — dramatically faster than the buffered one.
sudo dd if="$RAW" of="$RDEV" bs=4m status=progress || die "dd failed"
sync
ok "written"

info "ejecting..."
diskutil eject "$DEV" || warn "eject failed — do it from Finder"

# ---------------------------------------------------------------------------
cat <<EOS

${BLD}Card is ready. Now the physical part:${N}

EOS

if [ "$MODE" = "emmc" ]; then
cat <<EOS
  1. Power off the Bobcat
  2. Insert the SD card
  3. Power on — flashing starts automatically
  4. ${BLD}Wait up to 10 minutes. Do not cut power.${N}
  5. The LED starts flashing when it finishes
  6. Power off, REMOVE the card, power on again

  It now boots from internal eMMC. First boot takes a few minutes.
EOS
else
cat <<EOS
  1. Power off the Bobcat
  2. Insert the SD card — ${BLD}it stays in permanently${N}
  3. Power on — it boots straight from the card

  Nothing is written to eMMC. Pull the card to return to stock.
EOS
fi

cat <<EOS

  Then log in (user root, password 1234), set a new password, and run:

      ./find-bobcat.sh --setup --api-key YOUR_KEY --lat 51.5074 --lon -0.1278

  ${BLD}Attach the 868 MHz antenna before powering on.${N}

EOS
