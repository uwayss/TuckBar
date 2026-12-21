#!/usr/bin/env bash
# End-to-end: run the real app against a virtual second display and assert what it does.
# Run in a disposable macOS GUI session. This resets TuckBar preferences.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LAB="$ROOT/Lab/.build/release/Lab"
APP="$ROOT/build/TuckBar.app/Contents/MacOS/TuckBar"
DOMAIN=com.lelanddutcher.TuckBar
OUT="$ROOT/e2e-out"; mkdir -p "$OUT"
FAIL=0

lab() { "$LAB" "$@" | grep '^LAB ' | tee -a "$OUT/e2e.log"; }
json() { sed 's/^LAB [a-z.]* //'; }
check() { # name, python expression over `d` (the inspect JSON)
  local name="$1" expr="$2" line="$3"
  if echo "$line" | json | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if ($expr) else 1)"; then
    echo "PASS $name" | tee -a "$OUT/e2e.log"
  else
    echo "FAIL $name" | tee -a "$OUT/e2e.log"; FAIL=1
  fi
}
cleanup() {
  [ -n "${APP_PID:-}" ] && kill "$APP_PID" 2>/dev/null
  [ -n "${VD_PID:-}" ] && kill "$VD_PID" 2>/dev/null
  defaults delete "$DOMAIN" >/dev/null 2>&1
}
trap cleanup EXIT

start_app() { # extra defaults are already written by the caller
  "$APP" > "$OUT/app-$1.log" 2>&1 &
  APP_PID=$!
  sleep 6
}
stop_app() { kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null; APP_PID=""; sleep 3; }

# A single tagged display must get a cover even with old native-mode preferences.
MAIN_UUID=$(lab screens | json | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["uuid"])')
[ -n "$MAIN_UUID" ] || exit 1
defaults delete "$DOMAIN" >/dev/null 2>&1
defaults write "$DOMAIN" autoProtectEnabled -bool true
defaults write "$DOMAIN" protectedDisplayIDs -array "$MAIN_UUID"
defaults write "$DOMAIN" coverUsesWallpaper -bool false
defaults write "$DOMAIN" useFullScreenWhenTucked -bool true
defaults write "$DOMAIN" protectDock -bool true
start_app single
L=$(lab inspect single)
check "single display has a full-width cover" \
  "len(d['screens'])==1 and any(w['onscreen'] and w['layer']>=25 and w['bounds']['h']<=60 and abs(w['bounds']['w']-d['screens'][0]['frame']['w'])<1 for w in d['tuckbar'])" "$L"
stop_app

# 1. A second display.
"$LAB" vhold 1440 900 > "$OUT/vd.log" 2>&1 &
VD_PID=$!
for _ in $(seq 1 40); do grep -q '^LAB vdisplay ' "$OUT/vd.log" && break; grep -q 'vdisplay.fail' "$OUT/vd.log" && break; sleep 0.5; done
cat "$OUT/vd.log"
VD_UUID=$(grep '^LAB vdisplay ' "$OUT/vd.log" | json | python3 -c 'import json,sys; print(json.load(sys.stdin)["uuid"])' 2>/dev/null)
if [ -z "$VD_UUID" ]; then echo "FAIL virtual display could not be created"; exit 1; fi
sleep 2

# Tag only the virtual display.
defaults write "$DOMAIN" protectedDisplayIDs -array "$VD_UUID"
start_app cover
L=$(lab inspect cover)
check "two displays present, one of them the tagged virtual display" \
  "len(d['screens'])==2 and any(s['uuid']=='$VD_UUID' for s in d['screens'])" "$L"
check "cover: a TuckBar window covers the tagged display's strip" \
  "any(w['onscreen'] and w['layer']>=25 and w['bounds']['h']<=60 and any(abs(w['bounds']['x']-s['frame']['x'])<1 and abs(w['bounds']['w']-s['frame']['w'])<1 for s in d['screens'] if s['uuid']=='$VD_UUID') for w in d['tuckbar'])" "$L"
check "cover: the untagged display has no cover" \
  "not any(w['onscreen'] and w['layer']>=25 and w['bounds']['h']<=60 and any(abs(w['bounds']['x']-s['frame']['x'])<1 for s in d['screens'] if s['uuid']!='$VD_UUID') for w in d['tuckbar'])" "$L"
check "cover: every display still reserves its bar" "all(s['topInset']>1 for s in d['screens'])" "$L"
stop_app

L=$(lab inspect after-quit)
check "quit removes covers" "not any(w['onscreen'] for w in d['tuckbar'])" "$L"
exit $FAIL
