# Teclast T50HD (T50 Plus) — Bootloader Unlock & Android Upgrade Guide

A practical record of how to back up, unlock, and (attempt to) install a modern
Android GSI on the **Teclast T50HD / "T50 Plus"** tablet, plus the recovery
lessons learned along the way.

> **Scope & risk warning.** These instructions were worked out for one specific
> model/SoC (Teclast T50HD, Unisoc T620 / `ums9230`, UFS storage). The unlock
> uses the CVE-2022-38694 BootROM exploit, which permanently modifies boot
> state and wipes the device. Using the wrong FDL, storage variant (UFS vs
> eMMC), or partition image can hard-brick the tablet. Everything below is at
> your own risk; **always take and verify a full backup first.**

## Device facts

| | |
|---|---|
| Model | Teclast T50HD_EEA (retail "T50 Plus") |
| SoC | Unisoc T620 (ums9230 platform), reported as `T7280` |
| Storage | UFS, `super` ≈ 5.87 GB, dynamic partitions, virtual A/B |
| Shipped OS | Android 14 (SDK 34), security patch 2024-09-05 |
| Fingerprint | `Teclast/T50HD_EEA/T50HD:14/UP1A.231005.007/41107:user/release-keys` |
| Vendor / VNDK | Android 13 (SDK 33), `ro.vndk.version=33`, VINTF level 7 |
| Kernel | `5.15.123-android13-8` (`common-android13-5.15-2023-10`), 4 KiB pages |
| FDL load addresses | FDL1 `0x65000800`, FDL2 `0x9EFFFE00` (from `ums9230_6h10.xml`) |

The vendor build is Android 13 while stock system is Android 14 — an existing
one-version gap.

## Tools needed

- [`spd_dump`](https://github.com/TomKing062/spreadtrum_flash) — Unisoc
  download-mode / BootROM client (commit `d24c21a0c93a545c0130668caa1826d59ceebe48`
  used here).
- [`CVE-2022-38694_unlock_bootloader`](https://github.com/TomKing062/CVE-2022-38694_unlock_bootloader)
  release `1.72`, package `ums9230_universal_unlock_UFS.dangerous.zip`
  (sha256 `ba0bfcd9fa7d193b94afdc2b29beb2425dbe261d5378aafce52f05f86c95aff7`).
  **UFS variant** — confirmed by `ro.boot.boot_devices` (`.ufs` node),
  `persist.storage.type=2`, and spd_dump's own `Storage is ufs` report. Using
  the eMMC variant is bricking-capable.
- Teclast official firmware (EEA PAC) — for the **signed FDL loaders**
  (`fdl1-sign.bin`, `lk-fdl2-sign.bin`) used for safe backup/restore and for
  stock partition images like the `userdata.img` stub.
- `adb` / `fastboot`, `avbtool`, `lpmake`/`lpunpack`, `dump.erofs`.
- Linux host with root (USB device nodes are root-only).

## Reaching BootROM / download mode

BootROM mode is entered **physically**: power the tablet off, then hold
**Volume Down while plugging in USB-C** (~7–10 s). It cannot be triggered from
`adb`/`fastboot` — `adb reboot autoloader` lands in a later, signature-checked
stage, not raw BootROM. The BootROM window is short, so have `spd_dump`
already waiting before doing the physical step.

Note: plugging USB-C into an off device also briefly shows the Spreadtrum
download-mode USB window as normal charge-detect behaviour; the reliable clean
boot test is a power-button-only press with USB disconnected.

---

## Step 1 — Full partition backup (do this first)

Back up every partition except `userdata` and `cache` (~68 files, ~6.3 GB) via
Unisoc download mode using **Teclast's own official signed FDL loaders** (no
exploit required, no signature bypass). This is the ground-truth restore path.

Procedure (abstract; adapt paths):

```bash
# 1. Put the device into download mode (see above).
# 2. Load the official signed FDL1/FDL2, then read partitions:
spd_dump --wait 280 --verbose 1 \
  fdl fdl1-sign.bin 0x65000800 \
  fdl lk-fdl2-sign.bin 0x9efffe00 \
  exec \
  r <partition1> r <partition2> ... \
  reset
```

`r <part>` writes `<part>.bin` into the current directory. The full partition
list is in `device-record/by-name.txt` / `partition-table.xml` in this repo's
appendix data; skip `userdata` and `cache` (huge, and userdata is recreated on
first boot).

Then verify and checksum the whole set before ever writing anything:

```bash
sha256sum *.bin > partitions.sha256
sha256sum -c partitions.sha256
```

## Step 2 — Bootloader unlock

### What does NOT work on this device

1. `fastboot flashing unlock` → bootloader returns `unknown cmd.` (not
   implemented).
2. Signed identifier-token unlock (`fastboot oem get_identifier_token` + RSA
   response): the token is the device serial (ASCII hex, split over two INFO
   lines), padded to 64 bytes, SHA-256+PKCS1v15 signed with Unisoc's bootloader
   key. Two publicly leaked Unisoc test keys were tried and both rejected
   (`Unlock bootloader fail.`). Teclast's own key has not leaked — dead end.
   (Helper `scripts/sign_identifier_token.py` fixes a multi-chunk concatenation
   bug in the upstream tool; kept for reference.)

### What works: CVE-2022-38694 BootROM exploit

Background: [NCC Group write-up](https://research.nccgroup.com/2022/09/02/theres-another-hole-in-your-soc-unisoc-rom-vulnerabilities/).

All commands assume the device is in raw BootROM mode and `spd_dump` is using
the exploit FDLs from the release package (`fdl1-dl.bin`, `fdl2-dl.bin`,
`fdl2-cboot.bin`), with `exec_addr 0x65015f08`.

**Step 0 — compatibility read-only test.** Load unsigned community FDLs via
the BootROM signature bypass and read `splloader`/`uboot`. Compare against the
Step 1 backup — must be byte-identical.

```bash
spd_dump --wait 280 --verbose 1 \
  exec_addr 0x65015f08 \
  fdl fdl1-dl.bin 0x65000800 fdl fdl2-dl.bin 0x9efffe00 exec \
  r splloader r uboot reset
```

**Step 1 — erase `splloader` (point of no return).** From here only the
BootROM exploit can reach the device until step 5 restores the bootloader.

```bash
spd_dump --wait 280 --verbose 1 \
  exec_addr 0x65015f08 \
  fdl fdl1-dl.bin 0x65000800 fdl fdl2-dl.bin 0x9efffe00 exec \
  e splloader e splloader_bak reset
```

`*_bak` is intentionally left erased — matches the upstream batch script;
`splloader_bak` is a redundancy slot, not needed for normal boot.

**Step 2 — write temporary flashing-capable uboot** (needed so the patched
splloader in step 3 chain-loads into a flashable state instead of booting
Android):

```bash
spd_dump --wait 280 --verbose 1 \
  exec_addr 0x65015f08 \
  fdl fdl1-dl.bin 0x65000800 fdl fdl2-dl.bin 0x9efffe00 exec \
  w uboot fdl2-cboot.bin reset
```

**Step 3 — build patched splloader and trigger unlock.** Locally, using the
real `splloader.bin`/`uboot.bin` from step 0:

```bash
gcc -O2 -o gen_spl-unlock gen_spl-unlock.c
gcc -O2 -o chsize chsize.c
./gen_spl-unlock splloader.bin   # trims in place + makes patched spl-unlock.bin
mv splloader.bin u-boot-spl-16k-sign.bin
./chsize uboot.bin
mv uboot.bin uboot_bak.bin
```

Then wait ~10 s, re-enter BootROM physically, and load the patched image:

```bash
spd_dump --wait 280 --verbose 1 exec_addr 0x65015f08 fdl spl-unlock.bin 0x65000800
```

No `exec`, no `reset`: BootROM auto-executes a written payload (that's the
CVE). `spl-unlock.bin` runs as the genuine splloader with the lock-check
branches (20 ARM64 instructions) NOPed, and writes the persistent unlock flag.
The device drops off USB and re-presents in download mode on its own shortly
after.

**Step 4 — verify the unlock flag.** Read 64 bytes of `miscdata`:

```bash
spd_dump --wait 30 --verbose 2 \
  exec_addr 0x65015f08 \
  fdl fdl1-dl.bin 0x65000800 fdl fdl2-dl.bin 0x9efffe00 exec \
  read_part miscdata 8192 64 m.bin reset
```

All-zero means still locked (retry step 3). Unlocked pattern: 32 bytes of
binary data followed by two identical 16-byte hashes (bytes 32–47 == 48–63).

**Step 5 — restore real bootloader and trigger factory wipe.**

```bash
spd_dump --wait 30 --verbose 1 \
  exec_addr 0x65015f08 \
  fdl fdl1-dl.bin 0x65000800 fdl fdl2-dl.bin 0x9efffe00 exec \
  r boot w splloader u-boot-spl-16k-sign.bin \
  w uboot uboot_bak.bin w misc misc-wipe.bin reset
```

`splloader`/`uboot` are now stock and behave as unlocked because the
persistent flag is what gets checked. `misc-wipe.bin` is a standard
`bootloader_message` (`command="boot-recovery"`,
`recovery="recovery\n--wipe_data\n"`), which starts the factory-reset flow.

**Step 6 — verify over adb:**

```bash
adb shell getprop ro.boot.flash.locked        # 0
adb shell getprop ro.boot.verifiedbootstate   # orange
adb shell getprop ro.boot.vbmeta.device_state # unlocked
```

`fastboot getvar unlocked` returns empty on this bootloader (not implemented) —
use the `ro.boot.*` properties. USB debugging must be re-enabled in Developer
Options after the wipe.

---

## Recovery notes & pitfalls

### Never use `spd_dump e userdata`

`spd_dump` deliberately does **not** erase `userdata` for that partition name.
`e userdata` writes a factory-reset BCB to `misc`, erases `persist`, and leaves
`userdata` untouched (see `erase_partition` in
`spreadtrum_flash`'s `common.c`). The leftover BCB then causes a boot loop.

To reset `/data` safely, write the official factory stub from Teclast's PAC:

```bash
spd_dump ... exec w userdata userdata.img reset
```

(4096-byte all-zero `userdata.img` — what the vendor flashing tool writes to
signal "format fresh on first boot".) Use `w <partition> <file>` for anything
you need blanked.

### `misc` BCB — "won't stay powered off / reboots instead"

A live boot control block at `misc` offset `0x0000` (`bootonce-bootloader`,
19 non-zero bytes) makes the bootloader skip normal boot. To clear, zero only
the 32-byte command field, keeping the BCB struct at `0x0800`:

```bash
python3 -c "d=bytearray(open('misc.bin','rb').read()); d[0:32]=b'\0'*32; open('misc_fixed.bin','wb').write(d)"
spd_dump ... exec w misc misc_fixed.bin r misc reset
```

Do not restore `misc` from backup — the backup can itself contain this stale
command. Hold power ~15–20 s (past the logo) or power+Vol-Up to fully power off.
A scripted version is in `scripts/fix_misc_and_boot.sh`.

### `metadata` / `userdata` encryption pair — "logo, then black screen"

If the device shows the Teclast logo then a black screen (or recovery's "Can't
load Android system"), the likely cause is a stale `userdata`/`metadata`
pair: `metadata` holds the fscrypt key directory
(`/metadata/vold/metadata_encryption`) for a `userdata` that was wiped. The
fix is a **Factory data reset** in recovery, which lets Android reformat both
fresh. **Never restore `metadata` from a pre-unlock backup** — the PAC omits
`metadata.img` for exactly this reason.

### AVB consistency

If you disable verification with `avbctl`/fastboot flags, note that the top
level `vbmeta_a` (`flags=3`: `HASHTREE_DISABLED | VERIFICATION_DISABLED`)
while chained `vbmeta_system_a`/`vbmeta_vendor_a` remain at stock `Flags: 0`
with stock hashtree descriptors is an *inconsistent* half-disabled state.
Restore `vbmeta_a` from the verified backup

---

## GSI upgrade — WORKING procedure (verified 2026-12-31)

**Result:** Teclast T50HD boots **LineageOS 22.2 (Android 15 QPR2) GApps GSI**
(`LineageOS-22.2_treble_arm64_bgN.img`, arm64-ab), unlocked, slot `a`, with
Play Store and GMS. Cold boot ~55 s.

**Why the earlier attempts failed:** they flashed `vbmeta_a` with
`--disable-verity --disable-verification` (`flags=3`). Unisoc's bootloader
rejects a signature-invalid vbmeta in the chain *regardless of unlock state*
(documented for the same UMS9230 platform on the JamboPhone JP1:
<https://gist.github.com/foxy1402/831dd73bb1d2514f952126b5fb5d7da5>).
With all **stock signed vbmetas untouched**, the GSI boots fine — the AVB
hashtree mismatch on an unlocked device just yields orange state, no dm-verity.
**Never flash any vbmeta partition on this device.**

**Procedure** (from fastbootd; use platform-tools **34**, not 37 — v37's
`getvar`/fetch path is broken against this fastbootd):

```
adb reboot fastboot                     # boots userspace fastbootd
fastboot delete-logical-partition product_a   # only needed for the GApps image
fastboot resize-logical-partition system_a 3277869056   # = GApps image size
fastboot flash system LineageOS-22.2_treble_arm64_bgN.img
fastboot erase metadata
fastboot -w                             # wipes userdata (cache error is harmless)
fastboot reboot
```

Notes:
- `system_a` can only grow to ~2.77 GiB while `product_a` exists; the GApps
  image (3.13 GiB) needs `product_a` removed. That's safe: under a GSI,
  `/product` comes from the GSI rootfs and stock `product_a` is never mounted.
  The vanilla image (2.45 GiB) fits with `product_a` kept.
- Resize must be explicit: `fastboot flash system`'s auto-resize tries to
  `fetch super`, which fastbootd refuses on user builds ("Fetch is not allowed
  on user build"). Pre-resizing avoids that path.
- If fastboot `getvar` replies look shifted/garbled after a killed fastboot
  process, reset the USB link on the host:
  `echo 0 > /sys/bus/usb/devices/5-1/authorized; sleep 2; echo 1 > .../authorized`.
- Bootloader logs are available from BootROM via `spd_dump`: read `uboot_log`
  (LK ring buffer) and `sysdumpdb` (panic/reset reason).

Full recipe and recovery details: [`../gsi-attempt/WORKING-PROCEDURE.md`](../gsi-attempt/WORKING-PROCEDURE.md).

### Latest Android version that can run: Android 17 (2026-12-31)

**Verified running: Android 17 / LineageOS 24.0 with GApps** — `eyzner/LineageOS-GSI`
release `lineage-24.0-20261104`, asset `LINEAGEOS24-GAPPS-EROFS.img.xz`
(EROFS, 2171.4 MiB raw, arm64 A/B system-as-root). Play Store + GMS are baked
in and reboots are clean (~55 s).

```
fastboot resize-logical-partition system_a 2300000000
fastboot flash system LINEAGEOS24-GAPPS-EROFS.img
fastboot erase metadata && fastboot -w && fastboot reboot
```

**Avoid the newer 2026-12-10 "universal" build on this device:** it boots once
but every reboot fails with `init_user0_failed` ("need to wipe userdata") —
its `00-fix-metadata.sh` tmpfs-overlays `/metadata` (hiding the real metadata
partition, so `/data`'s metadata-encryption key is lost on reboot) — and it
contains no GApps payload (`/product/etc/gsi_payloads` has only microg + ims).
Google's own Android 17 GSI (build `CP2A.260605.012`) also exists but is
developer-oriented and GMS-only. Caveat: unofficial GSIs are not CTS-approved
(Play Store may show the device uncertified); vendor is Android 13
(4-version gap), VoLTE untested.

**Post-flash setup used here:** disabled the LineageOS apps
(`pm disable-user --user 0 org.lineageos.{recorder,jelly,twelve,aperture,etar,glimpse,audiofx,camelot,backgrounds,profiles,canvas,mediatek.incallservice}`,
`me.phh.treble.app`, Seedvault, Calyx contacts backup); installed Google apps
from Play Store (Chrome, Maps, YouTube, Photos, Drive, Gmail, Contacts,
Messages, Phone, Files, Gboard, Clock, Calculator, Keep, YouTube Music —
Google Calendar failed in Play Store and was sideloaded from APKPure); disabled
the AOSP duplicates (`com.android.{contacts,messaging,dialer,deskclock,calculator2,gallery3d}`);
set Gboard as IME. Pixel Launcher 17 installs but crashes as a user app
(hidden/privileged framework APIs, `NoSuchFieldError: EGL_CONTEXT_PRIORITY_HIGH_IMG`)
— it needs a system/priv-app install (Magisk module or rebuilt image).
Lawnchair 16 beta (`app.lawnchair`, GitHub) was used as the rootless Pixel-style
home instead.

## GSI upgrade attempt — findings (historical, 2026-09)

> Kept for the record. Resolved by the working procedure above: the failure was
> the modified `vbmeta_a` (`flags=3`), not VINTF, `product_a`, or version gap.
> The "remaining unknowns" below are therefore answered; boot logs are also
> readable via `uboot_log`/`sysdumpdb` from BootROM.

Goal: install a maintained Android GSI with Google apps newer than stock
Android 14. Teclast has no newer firmware for this model, so a GSI is the only
path. Two attempts were flashed and **both failed to boot** (logo then black,
no boot animation):

1. **LineageOS 23.2 (Android 16 QPR2) GApps EROFS GSI** — flashed to
   `system_a` after resizing it to 3 GiB, deleting `product_a`, and flashing
   `vbmeta` with verity/verification disabled.
2. **LineageOS 22.2 (Android 15 QPR2) GApps EROFS GSI** — rebuilt the whole
   `super.img` with `lpmake`, keeping `system_ext_a`, `vendor_a`, `odm_a`,
   `vendor_dlkm_a`, `system_dlkm_a` byte-identical to stock and dropping
   `product_a`. Same failure symptom.

### What was checked and is NOT the blocker

The failure is **not** a VINTF / compatibility-matrix rejection. All static
gates pass against the live device:

- **Page size:** kernel is 4 KiB (`file vmlinux`), not 64 KiB.
- **EROFS features:** GSI vs stock only adds the compatible `xattr_filter`
  flag; `CONFIG_EROFS_FS_XATTR=y` is set.
- **FCM:** vendor targets level 7; GSI ships matrices 5–8 + 202404 including
  `matrix.7`.
- **Vendor HALs:** GSI `matrix.7` accepts every standard HAL in the vendor
  manifest; vendor-namespaced `vendor.sprd.*` HALs are ignored.
- **Kernel config:** requirements are scoped to exact versions
  `5.10.107`/`5.15.41`; the device runs `5.15.123`, so no config block applies.
  A naive diff flags ~14 "missing" configs — a false positive; don't patch the
  kernel based on it.
- **`product_a`:** present in both the backup and the stock PAC `super.img`.
  (Deleting it changes group geometry but is not believed to be the original
  cause.)
- **AVB:** restored `vbmeta_a` is byte-identical to stock `vbmeta-sign.img`,
  `Flags: 0`, chain descriptors match.

### Remaining unknowns / before trying a third time

No boot log could be captured: `pstore` empty, no `/proc/last_kmsg`, stock
`dmesg` restricted. Remaining candidates:

1. Vendor `*.ko` modules in `vendor_dlkm` built for `android13-8` KMI vs what a
   newer GSI's `init`/`vold` exercises.
2. `first_stage_mount` failure outside VINTF (dm-verity state, GSI AVB keys,
   `super` layout/group geometry after the `lpmake` rebuild).
3. A missing runtime requirement enforced by `init` (e.g. `product` or
   `system_dlkm` binding) in the rebuilt `super`.

Get a diagnosable signal before flashing again: UART/serial console if
available, a `userdebug` GSI with a serial cmdline, byte-faithful `super`
layout matching stock (`lpdump`), or a kernel-module `vermagic`/KMI diff.
Both attempts failing identically across a 3-version gap (Android 16) and a
2-version gap (Android 15) argues against a pure version-distance (Treble)
cause; research other Unisoc T620/T7280 GSI reports first.

**Current state after recovery:** stock Android 14 boots
(`sys.boot_completed=1`, `ro.boot.verifiedbootstate=orange`,
`ro.boot.flash.locked=0`). Unlock remains intact. All 68 backup partitions
verify OK.

---

## Repository contents

- `device-record/` — reference snapshot (getprop, lpdump, partition table,
  fstab, package list, fastboot vars) with the device serial redacted.
- `scripts/` — helper scripts referenced above: `fix_misc_and_boot.sh`,
  `restore_stock_boot.sh`, `sign_identifier_token.py`, and the two exploit
  helper sources `gen_spl-unlock.c` / `chsize.c`.
- `partitions.sha256` — checksum manifest for the private full backup set
  (images not published here).

## References

- [TomKing062/CVE-2022-38694_unlock_bootloader](https://github.com/TomKing062/CVE-2022-38694_unlock_bootloader)
- [TomKing062/spreadtrum_flash](https://github.com/TomKing062/spreadtrum_flash)
- [NCC Group: Unisoc ROM vulnerabilities](https://research.nccgroup.com/2022/09/02/theres-another-hole-in-your-soc-unisoc-rom-vulnerabilities/)
- [patrislav1/unisoc-unlock](https://github.com/patrislav1/unisoc-unlock) (identifier-token attempt, leaked key rejected)
- [CodeKing547/unisoc-unlock-remake](https://github.com/CodeKing547/unisoc-unlock-remake) (second leaked key, rejected)
