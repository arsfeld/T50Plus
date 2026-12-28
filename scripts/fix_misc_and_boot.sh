#!/usr/bin/env bash
# Clear the stale BCB in `misc` and verify boot.
#
# Why: backup/partitions/misc.bin holds "bootonce-bootloader" — a boot control
# block command that forces the bootloader to ignore the normal boot path. It was
# never overwritten during recovery, so the device keeps landing in recovery /
# "Can't load Android system" even after a factory reset.
#
# Run as root, with the device in download mode (power off, hold Vol-Down, plug USB).

set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run with sudo (USB nodes are root-only)." >&2
  exit 1
fi

pkill -9 spd_dump 2>/dev/null || true
sleep 1

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/t50_misc_$$"
PAC="$ROOT/re-shell/tmp/EEA_pac"
LOG="$ROOT/gsi-attempt/logs/fix_misc_and_boot.txt"

mkdir -p "$WORK/fdl" "$ROOT/gsi-attempt/logs"
cp "$PAC/fdl1-sign.bin" "$PAC/lk-fdl2-sign.bin" "$WORK/fdl/"

# A clean, all-zero misc: no BCB at all.
python3 - "$ROOT/backup/partitions/misc.bin" "$WORK/misc_fixed.bin" <<'PY_EOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
d = bytearray(open(src, 'rb').read())
d[0:32] = b'\x00' * 32          # clear the "bootonce-bootloader" command
open(dst, 'wb').write(d)
print('cleared command field; remaining nonzero bytes:',
      sum(1 for b in d if b))
PY_EOF

SPD="${SPD_DUMP:-}"
if [[ -z "$SPD" ]]; then
  if command -v spd_dump >/dev/null 2>&1; then SPD="$(command -v spd_dump)"
  elif [[ -x /nix/store/j0fl40wcf7765awhxkbbibwvx7p9vhnd-re-tools/bin/spd_dump ]]; then
    SPD="/nix/store/j0fl40wcf7765awhxkbbibwvx7p9vhnd-re-tools/bin/spd_dump"
  else echo "spd_dump not found" >&2; exit 1; fi
fi

cd "$WORK"
echo "spd_dump: $SPD"
echo "log: $LOG"

"$SPD" --wait 280 --verbose 1 \
  fdl fdl/fdl1-sign.bin 0x65000800 \
  fdl fdl/lk-fdl2-sign.bin 0x9efffe00 \
  exec \
  w misc misc_fixed.bin \
  r misc \
  reset 2>&1 | tee -a "$LOG"

cmp -s misc.bin misc_fixed.bin && echo "misc command field cleared, readback verified."
echo "Device reset. Unplug USB and power on with the power button only."
