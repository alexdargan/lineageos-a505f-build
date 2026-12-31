#!/usr/bin/env bash
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$HOME/los24-a505f}"
REL="https://github.com/alexdargan/SOVR-Kernel-A50/releases/download/a50-los24-sovr-v6"
echo "[1/6] Pre-flight: RAM, disk, network"
read -r _ MEM_KB _ < /proc/meminfo; MEM_GB=$((MEM_KB/1048576))
DISK_GB=$(df -BG --output=avail "$HOME" | tail -n1 | tr -dc 0-9)
echo "RAM=${MEM_GB}G FREE_DISK=${DISK_GB}G JOBS=$(nproc)"
(( MEM_GB >= 56 )) || { echo "FAIL: need >=56G RAM"; exit 1; }
REQ_DISK="${MIN_DISK_GB:-$([ -d "$WORK/out" ] && echo 180 || echo 380)}"
(( DISK_GB >= REQ_DISK )) || { echo "FAIL: need >=${REQ_DISK}G free disk"; exit 1; }
git ls-remote https://android.googlesource.com/platform/manifest HEAD >/dev/null || { echo "FAIL: googlesource unreachable"; exit 1; }
git ls-remote https://github.com/LineageOS/android.git refs/heads/lineage-24.0 >/dev/null || { echo "FAIL: LineageOS unreachable"; exit 1; }
git ls-remote https://github.com/alexdargan/android_device_samsung_a505f.git refs/heads/lineage-24 >/dev/null || { echo "FAIL: device fork unreachable"; exit 1; }
git ls-remote https://github.com/osberget/vendor_a505f.git refs/heads/lineage-24 >/dev/null || { echo "FAIL: vendor_a505f unreachable"; exit 1; }
for f in Image dtb.img dtbo.img; do curl -fsIL "$REL/$f" >/dev/null || { echo "FAIL: release asset $f unreachable"; exit 1; }; done
echo "[2/6] Host packages & repo tool"
sudo apt-get update && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y bc bison build-essential ccache curl flex g++-multilib gcc-multilib git git-lfs gnupg gperf imagemagick jq lib32readline-dev lib32z1-dev libelf-dev libncurses6 libncurses-dev libsdl1.2-dev libssl-dev libxml2 libxml2-utils lz4 lzop pngcrush python-is-python3 python3 python3-pip rsync schedtool squashfs-tools tmux unzip xsltproc zip zlib1g-dev
mkdir -p "$HOME/bin" && curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo" && chmod +x "$HOME/bin/repo"
export PATH="$HOME/bin:$PATH"
git lfs install
(git config --global user.name >/dev/null || git config --global user.name "alexdargan") && (git config --global user.email >/dev/null || git config --global user.email "248876576+alexdargan@users.noreply.github.com") && git config --global color.ui false
echo "[3/6] Sync LineageOS 24.0 + local manifest"
mkdir -p "$WORK/.repo/local_manifests" && cp -f "$REPO_DIR/manifests/a505f.xml" "$WORK/.repo/local_manifests/a505f.xml" && cd "$WORK"
[ -d .repo/manifests ] || repo init -u https://github.com/LineageOS/android.git -b lineage-24.0 --git-lfs --depth=1 --no-clone-bundle
repo sync -c -j"${SYNC_J:-2}" --force-sync --no-clone-bundle --no-tags --optimized-fetch
echo "[4/6] Download prebuilt MintBeta-4 kernel + dtb + dtbo"
DT="$WORK/device/samsung/a505f"
PRE="$DT/prebuilt"
mkdir -p "$PRE"
for f in Image dtb.img dtbo.img; do curl -fsSL "$REL/$f" -o "$PRE/$f"; done
ls -lh "$PRE"
echo "[5/6] Hard pre-build gates"
for f in Image dtb.img dtbo.img; do [ -s "$PRE/$f" ] || { echo "FAIL: missing $PRE/$f"; exit 1; }; done
(( $(stat -c%s "$PRE/dtb.img") <= 8388608 )) || { echo "FAIL: dtb.img > 8MiB"; exit 1; }
(( $(stat -c%s "$PRE/dtbo.img") <= 8388608 )) || { echo "FAIL: dtbo.img > 8MiB"; exit 1; }
[ -f "$DT/sepolicy/vendor/hal_fingerprint_default.te" ] || { echo "FAIL: hal_fingerprint_default.te missing"; exit 1; }
grep -qF "TARGET_PREBUILT_KERNEL" "$DT/BoardConfig.mk" && grep -qF "BOARD_PREBUILT_DTBOIMAGE" "$DT/BoardConfig.mk" && grep -qi "erofs" "$DT/BoardConfig.mk" || { echo "FAIL: BoardConfig.mk missing prebuilt/erofs"; exit 1; }
! grep -qE "androidboot\.selinux=permissive|loglevel=8" "$DT/BoardConfig.mk" || { echo "FAIL: permissive/loglevel=8 still in BoardConfig.mk"; exit 1; }
grep -qF "erofs" "$DT/configs/init/fstab.exynos9610" && grep -qF "zram_backingdev_size=512M" "$DT/configs/init/fstab.exynos9610" || { echo "FAIL: fstab missing erofs/zram wb"; exit 1; }
python3 -c "import json; d=json.load(open('$DT/configs/power/powerhint.json')); ps=[n.get('Path') for n in d['Nodes']]; assert len(ps)==len(set(ps)) and '/sys/class/sec/tsp/cmd' in ps and not any(x in ps for x in ('/sys/class/sec/tsp/cmd1','/sys/class/sec/tsp/cmd2'))" || { echo "FAIL: powerhint.json check"; exit 1; }
python3 -c 'k=open("'$PRE'/Image","rb").read(); assert k.count(b"\x00mask_layer\x00")>=1 and b"SAR_RD: Successfully loaded ramdisk" in k and b"Mint Beta 7" in k, "bad Image"' || { echo "FAIL: Image gate"; exit 1; }
for pr in debug.stagefright.c2inputsurface=-1 ro.vendor.ddk.set.afbc=1 ro.surface_flinger.enable_frame_rate_override=false ro.incremental.enable=true; do grep -qF "$pr" "$DT/vendor.prop" || { echo "FAIL: vendor.prop missing $pr"; exit 1; }; done
grep -q "libepicoperator" "$DT/device.mk" && grep -q "PRODUCT_DEXPREOPT_SPEED_APPS" "$DT/device.mk" || { echo "FAIL: device.mk missing epicoperator/dexpreopt"; exit 1; }
! grep -q "vendor.powerhal.rendering" "$DT/configs/power/powerhint.json" || { echo "FAIL: powerhint still has vendor.powerhal.rendering"; exit 1; }
grep -q "sec_touchpad" "$DT/configs/excluded-input-devices.xml" && grep -q "excluded-input-devices.xml" "$DT/device.mk" || { echo "FAIL: excluded-input-devices missing"; exit 1; }
grep -qF "ro.zram.mark_idle_delay_mins=60" "$DT/vendor.prop" || { echo "FAIL: vendor.prop zram"; exit 1; }
apply_patch() {
  local dir="$WORK/$1" pf="$REPO_DIR/$2"
  [ -f "$pf" ] || { echo "FAIL: missing $pf"; exit 1; }
  if git -C "$dir" apply --reverse --check "$pf" >/dev/null 2>&1; then
    echo "SKIP (already applied): $2"
  else
    git -C "$dir" apply --check "$pf" || { echo "FAIL: cannot apply $2 in $1"; exit 1; }
    git -C "$dir" apply "$pf"
    echo "APPLIED: $2"
  fi
}
apply_patch_opt() {
  local dir="$WORK/$1" pf="$REPO_DIR/$2"
  if [ ! -d "$dir" ] || [ ! -f "$pf" ]; then echo "SKIP (missing): $2"; return 0; fi
  if git -C "$dir" apply --reverse --check "$pf" >/dev/null 2>&1; then
    echo "SKIP (already applied): $2"
  elif git -C "$dir" apply --check "$pf" >/dev/null 2>&1; then
    git -C "$dir" apply "$pf"
    echo "APPLIED: $2"
  else
    echo "SKIP (context mismatch): $2"
  fi
}
apply_patch packages/modules/Connectivity patches/packages/modules/Connectivity.patch
apply_patch hardware/interfaces patches/hardware/interfaces.patch
apply_patch system/zygote patches/system/zygote.patch
apply_patch packages/modules/Connectivity patches/packages/modules/Connectivity_v3.patch
apply_patch packages/modules/Connectivity patches/packages/modules/Connectivity_v4.patch
apply_patch packages/modules/Connectivity patches/packages/modules/Connectivity_v5.patch
apply_patch system/netd patches/system/netd.patch
apply_patch_opt packages/modules/DnsResolver patches/packages/modules/DnsResolver.patch
echo "[6/6] Build LOS 24.0 Vanilla user release-keys"
if [ ! -f vendor/lineage-priv/keys/releasekey.pk8 ] || [ ! -f vendor/lineage-priv/keys/keys.mk ]; then
  if [ "${GENERATE_KEYS:-0}" = "1" ] && [ ! -d vendor/lineage-priv/keys ]; then
    mkdir -p vendor/lineage-priv && cp -r lineage/scripts/lineage-priv-template vendor/lineage-priv/keys && (cd vendor/lineage-priv/keys && ./keys.sh)
  else
    echo "FAIL: vendor/lineage-priv/keys missing (pass GENERATE_KEYS=1 on clean tree)"; exit 1
  fi
fi
set +u; source build/envsetup.sh; breakfast a505f user; set -u
rm -f out/target/product/a505f/lineage-24.0-*.zip
export USE_CCACHE="${USE_CCACHE:-0}"
grep -rnE "ubsan_standalone|clang_rt" system/linkerconfig/ 2>/dev/null | head -n 20 || true
set +u; mka bacon 2>&1 | tee "$WORK/build.log"; RC=${PIPESTATUS[0]}; set -u
[ "$RC" -eq 0 ] || { echo "FAIL: mka bacon rc=$RC"; exit 1; }
OUT="out/target/product/a505f"
ls -lh "$OUT/vendor/lib64/libion.so" "$OUT/vendor/lib/libion.so" "$OUT/vendor/lib64/libepicoperator.so" "$OUT/vendor/lib/libepicoperator.so" || { echo "FAIL: vendor libion/libepicoperator missing"; exit 1; }
grep -E "build\.(type|tags)=|ro\.debuggable=" "$OUT/system/build.prop" 2>/dev/null || true
grep -E "erofs|zram_backingdev" "$OUT/vendor/etc/fstab.exynos9610" 2>/dev/null || true
ART="$HOME/artifacts_a505f_user"
mkdir -p "$ART"
cp -f "$OUT"/lineage-24.0-*.zip "$OUT"/{boot,dtb,dtbo,recovery}.img "$ART/"
(cd "$ART" && sha256sum * > SHA256SUMS.txt && ls -lh)
echo "DONE! Save vendor/lineage-priv/keys privately, download $ART, check SHA256SUMS.txt, then DELETE VM and DISK!"
