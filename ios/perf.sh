#!/bin/bash
# Smoothness: the built-in 22 s ride in a Release build, with a normal and a heavy calendar.
# Also photographs the Mac desktop with the simulator on it. Usage: perf.sh SIMULATOR_UDID APP OUT_DIR
set -u
U=$1; APP=$2; O=$3; mkdir -p "$O"
B=com.circularcalendar.app
open -a Simulator --args -CurrentDeviceUDID "$U"
xcrun simctl install "$U" "$APP"
sysctl -n machdep.cpu.brand_string hw.ncpu hw.memsize; sw_vers -productVersion
fail=0
ride() { # name args...
  local n=$1; shift
  local f; f="$(xcrun simctl get_app_container "$U" $B data)/Documents/bench.txt"
  rm -f "$f"
  xcrun simctl launch --terminate-running-process "$U" $B -dbgBench YES "$@" >/dev/null
  sleep 6; screencapture -x "$O/mac_$n.png" || true
  for _ in $(seq 60); do [ -s "$f" ] && break; sleep 1; done
  [ -s "$f" ] || { echo "$n: no result"; fail=1; return; }
  cp "$f" "$O/$n.txt"; sed "s/^/PERF $n /" "$f"
  xcrun simctl io "$U" screenshot "$O/result_$n.png" >/dev/null 2>&1
  if grep -qvE "holes=0 " "$f"; then echo "$n: holes on screen"; fail=1; fi
}
ride warmup -dbgDemo YES
ride normal -dbgDemo YES
ride heavy  -dbgStress YES
exit $fail
