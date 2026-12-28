# SPDX-License-Identifier: MIT
# Host: Debian/Ubuntu ARM64 or x86-64 with at least 40 GiB free, case-sensitive FS.
# Usage: bash build-fxm6000.sh /path/to/fxm6000-build
set -eu
[ "$#" -eq 1 ] || { echo "Usage: $0 <empty build directory>" >&2; exit 2; }
[ "$(id -u)" -ne 0 ] || { echo "Build as a non-root user." >&2; exit 1; }
HERE="$(cd -- "$(dirname -- "$0")" && pwd)"
OUT="$(realpath -m -- "$1")"
case "$(stat -f -c %T -- "$OUT")" in ntfs*|vfat*|exfat*) echo "Use a case-sensitive Linux filesystem." >&2; exit 1;; esac
REPO="${ZWRT_REPO:-https://github.com/fxfall/ZWRT.git}"
# ZWRT next as of 2026-12-28 (has SPI controller + companion/FTTR/zmesh).
PATCH_SHA="${ZWRT_SHA:-770b9f0ccf82e83901a3110f8c9611e4d631b44c}"
if [ -d "$OUT" ] && [ -n "$(find "$OUT" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
  echo "Refusing to reuse non-empty directory: $OUT" >&2; exit 1
fi
mkdir -p -- "$OUT"
SRC="$OUT/ZWRT"
mkdir -p -- "$SRC"
git -C "$SRC" init -q
git -C "$SRC" remote add origin "$REPO"
git -C "$SRC" fetch -q --depth 1 origin "$PATCH_SHA"
git -C "$SRC" checkout -q --detach --force FETCH_HEAD
[ "$(git -C "$SRC" rev-parse HEAD)" = "$PATCH_SHA" ] || { echo "Pinned ZWRT revision checkout failed." >&2; exit 1; }
cd -- "$SRC"

# --- Optional external cache -------------------------------------------------
if [ -n "${FXM_CACHE_DIR:-}" ] && [ -d "$FXM_CACHE_DIR" ]; then
  mkdir -p -- "$FXM_CACHE_DIR/dl" "$FXM_CACHE_DIR/ccache"
  [ -e "$SRC/dl" ] || ln -s -- "$FXM_CACHE_DIR/dl" "$SRC/dl"
  [ -e "$SRC/.ccache" ] || ln -s -- "$FXM_CACHE_DIR/ccache" "$SRC/.ccache"
fi

# --- Add the FXM6000 SPI-NAND board (DTS + device profile) ------------------
DTS=target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-cmcc-fxm6000-spinand.dts
[ -f "target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-xgpon-onu.dtsi" ] || { echo "ZWRT zx279133 tree missing; refusing to build." >&2; exit 1; }
cp -- "$HERE/fxm6000/files/dts/zx279133-cmcc-fxm6000-spinand.dts" "$DTS"
grep -q 'compatible = "cmcc,fxm6000-spinand", "zte,zx279133";' "$DTS" || { echo "FXM6000 SPI DTS compatible missing." >&2; exit 1; }
grep -q 'label = "kernel2";' "$DTS" || { echo "FXM6000 SPI DTS kernel2 UBI partition missing." >&2; exit 1; }
grep -q 'label = "bootweb";' "$DTS" || { echo "FXM6000 SPI DTS bootweb partition missing." >&2; exit 1; }
grep -q 'compatible = "zte,zx279201";' "$DTS" || { echo "FXM6000 SPI DTS companion node missing." >&2; exit 1; }

BOARDMK=target/linux/zte/image/boards/community/cmcc_fxm6000_spinand.mk
cp -- "$HERE/fxm6000/files/cmcc_fxm6000_spinand.mk" "$BOARDMK"
grep -q 'Device/cmcc_fxm6000_spinand' "$BOARDMK" || { echo "FXM6000 SPI device profile missing." >&2; exit 1; }

# --- platform.sh: FXM6000 SPI-NAND unified-UBI upgrade branch ----------------
# kernel2 is the writable UBI (ubi0:kernel/rootfs/rootfs_data); BootWeb in the
# separate "bootweb" MTD is preserved (never rewritten on sysupgrade).
PLATFORM=target/linux/zte/base-files/lib/upgrade/platform.sh
[ -f "$PLATFORM" ] || { echo "platform.sh missing." >&2; exit 1; }
python3 - "$PLATFORM" <<'PY' || { echo "platform.sh FXM6000 SPI patch failed." >&2; exit 1; }
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()

# --- Shared helpers ---------------------------------------------------------
helpers = '''
# FXM6000 SPI-NAND (cmcc,fxm6000-spinand): the imagebuilder emits the tar
# directory from DEVICE_ID (cmcc_fxm6000_spinand), which differs from the
# board_name even after the stock nand.sh ,->_ / _->, substitutions
# (hyphen stays a hyphen).  Resolve the real directory once, verify it is the
# expected one, then reuse it for both the CONTROL check and the write path.
ZTE_FXM6000_BOARD_DIR="sysupgrade-cmcc_fxm6000_spinand"

zte_fxm6000_check_layout() {
	local idx ofs size
	idx="$(find_mtd_index kernel2)"
	case "$idx" in ""|*[!0-9]*)
		v "FXM6000 SPI: kernel2 UBI MTD partition not found; refusing"
		return 1 ;;
	esac
	ofs="$(cat "/sys/class/mtd/mtd${idx}/offset" 2>/dev/null)"
	size="$(cat "/sys/class/mtd/mtd${idx}/size" 2>/dev/null)"
	[ "$ofs" = "92274688" ] && [ "$size" = "160825344" ] || {
		v "FXM6000 SPI: kernel2 offset/size mismatch (got ${ofs:-?}/${size:-?}, want 92274688/160825344); refusing"
		return 1
	}
	if ! zte_mtd_is_writeable "$idx"; then
		v "FXM6000 SPI: kernel2 (mtd${idx}) is read-only; refusing"
		return 1
	fi
	return 0
}

zte_fxm6000_check_board_dir() {
	local img="$1" cmd dir
	cmd="$(identify_if_gzip "$img")cat"
	dir="$($cmd < "$img" | tar tf - 2>/dev/null | grep -m 1 '^sysupgrade-.*/$')"
	[ "$dir" = "$ZTE_FXM6000_BOARD_DIR/" ] || {
		v "FXM6000 SPI: sysupgrade tar directory is ${dir:-none}, expected $ZTE_FXM6000_BOARD_DIR/; refusing foreign image"
		return 1
	}
	return 0
}
'''
if 'ZTE_FXM6000_BOARD_DIR' not in s:
    anchor = 'zte_board_name() {'
    if anchor not in s:
        sys.exit('zte_board_name anchor not found')
    s = s.replace(anchor, helpers.strip('\n') + '\n\n' + anchor, 1)

# --- check branch -----------------------------------------------------------
check_branch = '''		cmcc,fxm6000-spinand)
			zte_fxm6000_check_layout || return 1
			zte_fxm6000_check_board_dir "$1" || return 1
			# Preserve CI_KERNPART="kernel" so nand.sh writes the kernel
			# into the "kernel" UBI volume instead of a raw kernel MTD.
			CI_KERNPART="kernel"
			CI_UBIPART="kernel2"
			CI_ROOTPART="rootfs"
			CI_SKIP_KERNEL_MTD=1
			nand_do_platform_check "$ZTE_FXM6000_BOARD_DIR" "$1" || return 1
			return 0
			;;
		zte,zx279133-sr1010)'''
anchor = '\tcase "$(zte_board_name)" in\n\t\tzte,zx279133-sr1010)'
if anchor not in s:
    sys.exit('platform_check_image case anchor not found')
s = s.replace(anchor, '\tcase "$(zte_board_name)" in\n' + check_branch, 1)

# --- upgrade branch ---------------------------------------------------------
upgrade_branch = '''		cmcc,fxm6000-spinand)
			zte_fxm6000_check_layout || return 1
			zte_fxm6000_check_board_dir "$1" || return 1
			CI_KERNPART="kernel"
			CI_UBIPART="kernel2"
			CI_ROOTPART="rootfs"
			CI_SKIP_KERNEL_MTD=1
			nand_do_upgrade "$1"
			;;
		zte,zx279133-sr1010)'''
head, tail = s.split('platform_do_upgrade() {', 1)
anchor2 = '\tcase "$(zte_board_name)" in\n\t\tzte,zx279133-sr1010)'
if anchor2 not in tail:
    sys.exit('platform_do_upgrade case anchor not found')
tail = tail.replace(anchor2, '\tcase "$(zte_board_name)" in\n' + upgrade_branch, 1)
s = head + 'platform_do_upgrade() {' + tail
open(p, "w", encoding="utf-8", newline="\n").write(s)
print('platform.sh patched: fxm6000 spinand branches + helpers')
PY

# --- ZMesh: 802.11k/v fix + cold-boot L2 readiness --------------------------
SYNC_UC=package/fxfall/zmesh/zmesh/files/sync-local-wifi.uc
ZINIT=package/fxfall/zmesh/zmesh/files/zmeshd.init
if [ -f "$SYNC_UC" ] && [ -f "$ZINIT" ]; then
python3 - "$SYNC_UC" "$ZINIT" <<'PY' || { echo "ZMesh patch failed." >&2; exit 1; }
import re, sys
p, z = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
old = ("\t\tset_if_diff(psec, 'ieee80211k', r11k);\n"
       "\t\tset_if_diff(psec, 'bss_transition', r11v);\n"
       "\t\tset_if_diff(psec, 'wnm_sleep_mode', r11v);")
new = ("\t\tif (r11k == '1') set_if_diff(psec, 'ieee80211k', '1'); else del_if_set(psec, 'ieee80211k');\n"
       "\t\tif (r11v == '1') set_if_diff(psec, 'bss_transition', '1'); else del_if_set(psec, 'bss_transition');\n"
       "\t\tif (r11v == '1') set_if_diff(psec, 'wnm_sleep_mode', '1'); else del_if_set(psec, 'wnm_sleep_mode');")
if old in s:
    s = s.replace(old, new, 1)
elif "del_if_set(psec, 'bss_transition')" not in s:
    pat = re.compile(r"([ \t]*)set_if_diff\(psec, 'ieee80211k', r11k\);\s*\n"
                     r"[ \t]*set_if_diff\(psec, 'bss_transition', r11v\);\s*\n"
                     r"[ \t]*set_if_diff\(psec, 'wnm_sleep_mode', r11v\);")
    m = pat.search(s)
    if not m:
        sys.exit("sync-local-wifi 802.11k/v anchor not found")
    ind = m.group(1)
    repl = (f"{ind}if (r11k == '1') set_if_diff(psec, 'ieee80211k', '1'); else del_if_set(psec, 'ieee80211k');\n"
            f"{ind}if (r11v == '1') set_if_diff(psec, 'bss_transition', '1'); else del_if_set(psec, 'bss_transition');\n"
            f"{ind}if (r11v == '1') set_if_diff(psec, 'wnm_sleep_mode', '1'); else del_if_set(psec, 'wnm_sleep_mode');")
    s = s[:m.start()] + repl + s[m.end():]
open(p, "w", encoding="utf-8", newline="\n").write(s)
if "del_if_set(psec, 'bss_transition')" not in s:
    sys.exit("802.11k/v patch did not land")

zsrc = open(z, encoding="utf-8").read()
if "_zmesh_wait_i" not in zsrc:
    anchor = '\techo full > "$MODE_FILE"\n\tprocd_open_instance zmeshd\n'
    if anchor not in zsrc:
        sys.exit("zmeshd.init start_service anchor not found")
    wait = ('\techo full > "$MODE_FILE"\n'
            '\n\tfor _zmesh_wait_i in $(seq 1 25); do\n'
            '\t\tip -o link show dev "$bridge" up >/dev/null 2>&1 && break\n'
            '\t\tsleep 1\n'
            '\tdone\n'
            '\n\tprocd_open_instance zmeshd\n')
    zsrc = zsrc.replace(anchor, wait, 1)
if "procd_add_interface_trigger" not in zsrc:
    anchor = 'procd_add_reload_trigger "zmesh" "zte_fttr"'
    if anchor not in zsrc:
        sys.exit("zmeshd.init service_triggers anchor not found")
    zsrc = zsrc.replace(anchor, anchor + '\n\tprocd_add_interface_trigger "interface.*" lan /etc/init.d/zmeshd restart', 1)
open(z, "w", encoding="utf-8", newline="\n").write(zsrc)
if "_zmesh_wait_i" not in zsrc or "procd_add_interface_trigger" not in zsrc:
    sys.exit("zmeshd.init L2 patch did not land")
PY
fi

# --- Extra feeds (MaoFan) ----------------------------------------------------
if [ ! -f feeds.conf ]; then cp feeds.conf.default feeds.conf; fi
MAOFAN_SHA=b462e42bf99ee4f79a8592eab0c0f06af734decb
if ! grep -q '^src-git maofan ' feeds.conf; then
  printf '%s\n' "src-git maofan https://github.com/huladabang/luci-theme-maofan.git^$MAOFAN_SHA" >> feeds.conf
fi
./scripts/feeds update -a
./scripts/feeds install -a

# --- Samba 4.22.7 cmocka uintptr_t fix (skip if feed already ships it) -------
SMBMK=feeds/packages/net/samba4/Makefile
if [ -f "$SMBMK" ] && grep -q '^PKG_VERSION:=4.22.7$' "$SMBMK"; then
  SMBPATCHDIR=feeds/packages/net/samba4/patches
  if [ -f "$SMBPATCHDIR/005-musl_uintptr.patch" ] && grep -q '__DEFINED_uintptr_t' "$SMBPATCHDIR/005-musl_uintptr.patch"; then
    echo "samba4 cmocka fix already provided by feed."
  else
    cp -- "$HERE/fxm6000/patches/0200-samba4-cmocka-uintptr.patch" "$SMBPATCHDIR/999-cmocka-uintptr_t.patch"
  fi
fi

# --- Extra packages shipped from this repo (PonWrt hardware status page) ----
for pkg in "$HERE/fxm6000/files/packages/"*; do
  [ -d "$pkg" ] || continue
  name="${pkg##*/}"
  mkdir -p "package/hyfy/$name"
  cp -a "$pkg/." "package/hyfy/$name/"
done

# --- Configure ---------------------------------------------------------------
cat > .config <<'EOF'
CONFIG_TARGET_zte=y
CONFIG_TARGET_zte_zx279133=y
CONFIG_TARGET_zte_zx279133_DEVICE_cmcc_fxm6000_spinand=y
CONFIG_LUCI_LANG_zh_Hans=y
CONFIG_DEVEL=y
CONFIG_CCACHE=y
EOF
make defconfig
cat .config "$HERE/fxm6000/custom.fragment" > .config.next
mv .config.next .config
make defconfig

for sym in \
  CONFIG_TARGET_zte_zx279133_DEVICE_cmcc_fxm6000_spinand=y \
  CONFIG_VERSION_DIST='"immortalwrt-Hyfy"' \
  CONFIG_PACKAGE_luci-app-passwall=y \
  CONFIG_PACKAGE_luci-theme-maofan=y \
  CONFIG_PACKAGE_luci-app-maofan=y \
  CONFIG_PACKAGE_zmeshd=y \
  CONFIG_PACKAGE_luci-app-zmesh=y \
  CONFIG_PACKAGE_zmesh-agent=y \
  CONFIG_PACKAGE_zmesh-backhaul=y \
  CONFIG_PACKAGE_zte-fttrd=y \
  CONFIG_PACKAGE_luci-app-zte-fttr=y \
  CONFIG_PACKAGE_kmod-zte-zx279201=y \
  CONFIG_PACKAGE_kmod-mt7915e=y \
  CONFIG_PACKAGE_kmod-mt7916-firmware=y \
  CONFIG_PACKAGE_zte-wlan-caldata=y \
  CONFIG_PACKAGE_luci-app-zte-iptv=y \
  CONFIG_PACKAGE_zte-iptv-msd=y \
  CONFIG_PACKAGE_zte-iptv-omcproxy=y \
  CONFIG_PACKAGE_luci-app-zx279133-hw=y; do
  grep -q "^${sym}$" .config || { echo "Required config missing: ${sym}" >&2; exit 1; }
done
grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y$' .config || { echo "RAM-test image must be enabled." >&2; exit 1; }

# --- Rootfs overlay ----------------------------------------------------------
mkdir -p -- files
cp -a -- "$HERE/fxm6000/files/rootfs/." files/
for s in \
  files/etc/uci-defaults/99-fxm6000-hyfy-defaults \
  files/sbin/hyfy-wifi-defaults \
  files/etc/hotplug.d/ieee80211/20-hyfy-wifi \
  files/etc/hotplug.d/iface/95-zmesh-l2-recover \
  files/etc/hotplug.d/firmware/11-mt7916-caldata; do
  [ -f "$s" ] || { echo "Overlay script missing: $s" >&2; exit 1; }
  chmod 0755 "$s"
done

if ! make download -j"$(nproc)" V=s </dev/null; then
  echo "Parallel download failed; retrying single-threaded..." >&2
  make download -j1 V=s </dev/null
fi
if ! make -j"$(nproc)" V=s; then
  echo "Parallel build failed; retrying single-threaded..." >&2
  make -j1 V=s
fi

ART="$SRC/bin/targets/zte/zx279133"
if [ -d "$ART" ]; then
  for f in "$ART"/immortalwrt-hyfy-*; do
    [ -e "$f" ] || continue
    mv -- "$f" "$ART/immortalwrt-Hyfy-${f##*/immortalwrt-hyfy-}"
  done
  if [ -f "$ART/profiles.json" ]; then
    sed -i 's/immortalwrt-hyfy-/immortalwrt-Hyfy-/g' "$ART/profiles.json"
  fi
  rm -f "$ART/sha256sums"
  (cd "$ART" && find . -maxdepth 1 -type f ! -name sha256sums -printf '%P\0' | LC_ALL=C sort -z | xargs -0 sha256sum > sha256sums)
fi
ls "$ART"/immortalwrt-Hyfy-*cmcc_fxm6000_spinand*squashfs-sysupgrade.bin >/dev/null 2>&1 || { echo "No FXM6000 SPI sysupgrade image produced." >&2; exit 1; }
find "$ART" -maxdepth 1 -type f \( -name 'immortalwrt-Hyfy-*' -o -name 'sha256sums' \) -print
