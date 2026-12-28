#!/usr/bin/env bash
# Restore persist, metadata, and stock vbmeta_a on Teclast T50HD (Unisoc ums9230).
#
# Prerequisites:
#   - Run as root: sudo ./gsi-attempt/restore_stock_boot.sh
#   - Device in download mode BEFORE starting: power off → hold Vol-Down → plug USB
#   - Never use `e userdata` (writes misc BCB + erases persist by design)

set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run with sudo (USB device nodes are root-only on this host)." >&2
  exit 1
fi

pkill -9 spd_dump 2>/dev/null || true
sleep 1

KICK=""
if lsusb -d 1782:4d00 >/dev/null 2>&1; then
  : # already in BROM/download
elif lsusb -d 1782: >/dev/null 2>&1; then
  KICK="--kick"  # recovery/adb USB: route to download mode
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/t50_restore_$$"
BACKUP="$ROOT/backup/partitions"
PAC="$ROOT/re-shell/tmp/EEA_pac"
LOG="$ROOT/gsi-attempt/logs/restore_persist_metadata_vbmeta.txt"

mkdir -p "$WORK/fdl" "$ROOT/gsi-attempt/logs"
cp "$BACKUP/persist.bin" "$BACKUP/metadata.bin" "$BACKUP/vbmeta_a.bin" "$WORK/"
cp "$PAC/fdl1-sign.bin" "$PAC/lk-fdl2-sign.bin" "$WORK/fdl/"

SPD="${SPD_DUMP:-}"
if [[ -z "$SPD" ]]; then
  if command -v spd_dump >/dev/null 2>&1; then
    SPD="$(command -v spd_dump)"
  elif [[ -x /nix/store/j0fl40wcf7765awhxkbbibwvx7p9vhnd-re-tools/bin/spd_dump ]]; then
    SPD="/nix/store/j0fl40wcf7765awhxkbbibwvx7p9vhnd-re-tools/bin/spd_dump"
  else
    echo "spd_dump not found; set SPD_DUMP or enter re-shell nix develop" >&2
    exit 1
  fi
fi

echo "Using spd_dump: $SPD"
echo "Work dir: $WORK"
echo "Log: $LOG"
cd "$WORK"

exec > >(tee -a "$LOG") 2>&1

# `r <part>` always writes readback to <part>.bin in cwd (no custom path).
"$SPD" --wait 280 $KICK --verbose 1 \
  fdl fdl/fdl1-sign.bin 0x65000800 \
  fdl fdl/lk-fdl2-sign.bin 0x9efffe00 \
  exec \
  w persist persist.bin \
  r persist \
  w metadata metadata.bin \
  r metadata \
  w vbmeta_a vbmeta_a.bin \
  r vbmeta_a \
  reset

cmp -s persist.bin "$BACKUP/persist.bin"
cmp -s metadata.bin "$BACKUP/metadata.bin"
cmp -s vbmeta_a.bin "$BACKUP/vbmeta_a.bin"

echo "Restore complete and readback verified. Disconnect USB; boot with power button only."
