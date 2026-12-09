#!/bin/sh
# Extrai os parte*.zip e organiza /server/cstrike e /server/valve
set -e
mkdir -p /server/extracted /server/valve/dlls /server/cstrike/dlls /server/cstrike/maps

for f in /server/parte*.zip; do
  [ -f "$f" ] || continue
  echo "Extraindo $f"
  unzip -oq "$f" -d /server/extracted
  rm -f "$f"
done

CSTRIKE_DIR=$(find /server/extracted -maxdepth 4 -type d -iname "cstrike" | head -n 1)
VALVE_DIR=$(find /server/extracted -maxdepth 4 -type d -iname "valve" | head -n 1)

if [ -n "$CSTRIKE_DIR" ]; then
  cp -rn "$CSTRIKE_DIR"/. /server/cstrike/
else
  for d in maps models sprites sound overviews gfx media resource dlls; do
    FOUND_DIR=$(find /server/extracted -maxdepth 3 -type d -iname "$d" | head -n 1)
    if [ -n "$FOUND_DIR" ]; then
      mkdir -p "/server/cstrike/$d"
      cp -rn "$FOUND_DIR"/. "/server/cstrike/$d/"
    fi
  done
fi

if [ -n "$VALVE_DIR" ]; then
  cp -rn "$VALVE_DIR"/. /server/valve/
fi

find /server/extracted -iname "*.bsp" -exec cp -n {} /server/cstrike/maps/ \;
find /server/extracted -iname "*.wad" -exec cp -n {} /server/cstrike/ \;
rm -rf /server/extracted

echo "Mapas encontrados:"; ls /server/cstrike/maps | head -n 20
