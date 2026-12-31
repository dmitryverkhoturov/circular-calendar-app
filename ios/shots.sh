#!/bin/bash
# Screenshots of every theme from the same viewpoints as tools/shots.sh. Usage: shots.sh SIMULATOR_UDID OUT_DIR
set -u
U=$1; O=$2; mkdir -p "$O"
B=com.circularcalendar.app
xcrun simctl status_bar "$U" override --time 12:00 --batteryState charged --batteryLevel 100 --wifiBars 3 || true
PRESETS="${PRESETS:-0:dusk 1:cartoon 2:paper 3:plum 4:ink 5:chalk 6:classic}"
shot() { # name args...
  local n=$1; shift
  xcrun simctl launch --terminate-running-process "$U" $B -dbgDemo YES "$@" >/dev/null && sleep "${WAIT:-5}"
  xcrun simctl io "$U" screenshot "$O/$n.png" >/dev/null 2>&1 && echo "$n"
}
for p in $PRESETS; do
  i=${p%%:*}; n=${p#*:}
  shot "${n}_full"  -dbgPreset $i
  shot "${n}_rise"  -dbgPreset $i -dbgZoom 2.6 -dbgRf 0 -dbgCx 0.5 -dbgCy 0.85
  shot "${n}_month" -dbgPreset $i -dbgZoom 7 -dbgRf 0.8
  shot "${n}_side"  -dbgPreset $i -dbgZoom 2.4 -dbgTh -1.5708 -dbgRf 0 -dbgCx 1.25 -dbgCy 0.5
  shot "${n}_days"  -dbgPreset $i -dbgZoom 22 -dbgTh 1.476 -dbgRf 0.95 -dbgSecs 475200
  shot "${n}_near"  -dbgPreset $i -dbgZoom 52 -dbgTh 1.5626 -dbgRf 0.96 -dbgNoon 1
done
[ "${DEEP:-1}" = 1 ] || exit 0
shot hours   -dbgZoom 400 -dbgRow 2
shot minutes -dbgZoom 12000 -dbgRow 3
shot seconds -dbgZoom 400000 -dbgRow 4
shot earth   -dbgZoom 12000 -dbgRf 1.0423
shot moon    -dbgZoom 150 -dbgRf 1.0423 -dbgOrbits YES
shot solar   -dbgZoom 0.1 -dbgRf 0 -dbgOrbits YES
