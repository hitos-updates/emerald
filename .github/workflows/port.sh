#!/usr/bin/env bash
# Порт HyperOS (K60 Ultra) -> emerald. Шаги по "Easy Porting Guide".
# Запуск: sudo -E bash port.sh base.zip port.zip
set -euo pipefail

BASE_ZIP=$(realpath "$1"); PORT_ZIP=$(realpath "$2")
CODENAME=${CODENAME:-emerald}
W=${WORKDIR:-/mnt/work}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$W"/{base,port,out}; cd "$W"

dump()   { mkdir -p "$2"; unzip -o -q "$1" payload.bin -d "$2"
           payload-dumper-go -p "$3" -o "$2/img" "$2/payload.bin"; rm -f "$2/payload.bin" "$1"; }
unpack() { mkdir -p "$2"; fsck.erofs --extract="$2" --preserve "$1" >/dev/null; rm -f "$1"; }
getprop(){ local k=$1; shift; grep -hs "^$k=" "$@" | head -1 | cut -d= -f2- || true; }
setprop(){ if grep -q "^$2=" "$1"; then sed -i "s|^$2=.*|$2=$3|" "$1"; else echo "$2=$3" >> "$1"; fi; }

# --- распаковка ---
dump "$BASE_ZIP" base "product,system_ext,mi_ext,vbmeta,vbmeta_system"
dump "$PORT_ZIP" port "system,system_ext,product,mi_ext"
for p in product system_ext mi_ext; do unpack base/img/$p.img base/fs/$p; done
for p in system system_ext product mi_ext; do unpack port/img/$p.img port/fs/$p; done
cp base/img/vbmeta.img base/img/vbmeta_system.img out/
df -h "$W"

BP=base/fs/product; PP=port/fs/product
PB=$PP/etc/build.prop; MB=port/fs/mi_ext/etc/build.prop

# --- 1. дебloат ---
while IFS= read -r a; do
  [[ -z "$a" || "$a" == \#* ]] && continue
  for d in app priv-app data-app; do rm -rf "$PP/$d/$a"; done
done < "$HERE/debloat.txt"

# --- 3. кодовое имя ---
OLD=$(getprop ro.product.product.device "$PB")
if [ -n "$OLD" ]; then
  grep -rlI --include=build.prop "$OLD" port/fs | xargs -r sed -i "s/$OLD/$CODENAME/g"
fi
for k in ro.product.product.device ro.product.product.name ro.product.product.model \
         ro.product.product.marketname ro.product.mod_device ro.product.product.brand; do
  v=$(getprop "$k" "$BP/etc/build.prop" base/fs/mi_ext/etc/build.prop)
  if [ -n "$v" ]; then
    for f in "$PB" "$MB"; do [ -f "$f" ] && setprop "$f" "$k" "$v"; done
  fi
done

# --- 4. оверлеи из стока ---
mkdir -p "$PP/overlay"
for o in AospFrameworkResOverlay DevicesOverlay DevicesAndroidOverlay; do
  src=$(find "$BP/overlay" -maxdepth 2 -name "$o.apk" | head -1)
  if [ -n "$src" ]; then
    find "$PP/overlay" -name "$o.apk" -delete
    cp -a "$src" "$PP/overlay/"
  else echo "WARN: $o.apk не найден в стоке"; fi
done

# --- 5. displayconfig и device_features ---
rm -rf "$PP/etc/displayconfig"; cp -a "$BP/etc/displayconfig" "$PP/etc/"
mkdir -p "$PP/etc/device_features"; rm -f "$PP/etc/device_features/"*.xml
cp -a "$BP/etc/device_features/." "$PP/etc/device_features/"

# --- 6. апексы из стока ---
cp -a base/fs/system_ext/apex/. port/fs/system_ext/apex/

# --- DPI из стока ---
DPI=$(getprop persist.miui.density_v2 "$BP/etc/build.prop")
[ -z "$DPI" ] && DPI=$(getprop ro.sf.lcd_density "$BP/etc/build.prop")
[ -z "$DPI" ] && { echo "WARN: DPI не найден, ставлю 440"; DPI=440; }
setprop "$PB" persist.miui.density_v2 "$DPI"
setprop "$PB" ro.sf.lcd_density "$DPI"

# --- фиксы загрузки (безвредны на 2.x, нужны на 3.x) ---
sed -i '/enhance_vkpipelinecache/d;/persist.sys.computility/d;/power.cpuinfostorage/d;/power_soc_computing_optimization/d' "$PB"

# --- Google-приложения, если положили в gapps/ ---
if [ -d "$HERE/gapps" ]; then cp -a "$HERE/gapps/." "$PP/app/"; fi

# --- 7. сборка образов ---
for p in system system_ext product mi_ext; do
  mkfs.erofs -zlz4hc,9 -T1230768000 "out/$p.img" "port/fs/$p"
  rm -rf "port/fs/$p"
done

cat > out/flash.sh <<'F'
#!/bin/sh
# Нужен разблокированный загрузчик. ВНИМАНИЕ: fastboot -w стирает данные.
fastboot reboot fastboot
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
fastboot --disable-verity --disable-verification flash vbmeta_system vbmeta_system.img
fastboot flash system_ext system_ext.img
fastboot flash system system.img
fastboot flash product product.img
fastboot flash mi_ext mi_ext.img
fastboot -w
fastboot reboot
F
ls -lh out
