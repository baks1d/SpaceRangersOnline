#!/usr/bin/env bash
# Side runner for the macOS client (same queue protocol as online_side_runner.ps1).
# Usage: bash tools/online_side_runner.sh mac
set -u
SIDE="${1:-mac}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
COORD="$REPO/coordination/$SIDE"
CMDS="$COORD/commands"
RESULTS="$COORD/results"
PROFILES="$COORD/profiles"
mkdir -p "$CMDS" "$RESULTS" "$PROFILES"
STATE="$COORD/runner-state.json"

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

build_info() {
  local bin="$REPO/.local/macos-release/Space Rangers HD.app/Contents/MacOS/Rangers"
  if [ -f "$bin" ]; then
    printf '{"present":true,"size":%s,"built":"%s"}' "$(stat -f%z "$bin" 2>/dev/null || echo 0)" "$(date -r "$bin" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
  else
    printf '{"present":false}'
  fi
}

client_pid() {
  pgrep -f "Rangers.*--game-dir" 2>/dev/null | head -n 1
}

write_result() {
  local id="$1" payload="$2"
  printf '%s' "$payload" | sed "s/}}$/,\"id\":\"$id\",\"time\":\"$(date '+%Y-%m-%d %H:%M:%S')\"}}/" > "$RESULTS/$id.json"
}

wait_log() {
  local log="$1" needle="$2" timeout="$3" i=0
  while [ $i -lt "$timeout" ]; do
    if [ -f "$log" ] && grep -q "$needle" "$log" 2>/dev/null; then return 0; fi
    sleep 2; i=$((i+2))
  done
  return 1
}

start_client() {
  local id="$1" cmd="$2"
  local host port save profile log pid
  host=$(printf '%s' "$cmd" | sed -n 's/.*"host":"\([^"]*\)".*/\1/p'); [ -z "$host" ] && host=127.0.0.1
  port=$(printf '%s' "$cmd" | sed -n 's/.*"port":\([0-9]*\).*/\1/p'); [ -z "$port" ] && port=27861
  save=$(printf '%s' "$cmd" | sed -n 's/.*"save":"\([^"]*\)".*/\1/p')
  profile="$PROFILES/$id"; mkdir -p "$profile"
  [ -n "$save" ] && [ -f "$save" ] && cp "$save" "$profile/AutoSave.sav"
  export SR_USER_DIR="$profile"
  export RANGERS_ONLINE_ROLE=client RANGERS_ONLINE_HOST="$host" RANGERS_ONLINE_PORT="$port"
  export RANGERS_ONLINE_AUTOLOAD="${save:-$profile/AutoSave.sav}"
  export RANGERS_ONLINE_AUTOTAKE=1 RANGERS_ONLINE_TICKS=1 RANGERS_ONLINE_AUTOTURN=200 RANGERS_ONLINE_AUTOPLAY=1
  ( cd "$REPO" && nohup ./tools/run.py --target=macos --release --game-dir="$HOME/SpaceRangersHD_game_data" >"$profile/stdout.log" 2>&1 & echo $! >"$STATE" )
  sleep 2
  pid=$(cat "$STATE" 2>/dev/null || echo 0)
  log="$profile/rangers-fpc.log"
  if wait_log "$log" "Session start role=client" 180; then up=true; else up=false; fi
  tail_text=$(grep -a "online" "$log" 2>/dev/null | tail -n 5 | tr '\n' '|' | sed 's/"/\\"/g')
  write_result "$id" "{\"ok\":$up,\"role\":\"client\",\"session_up\":$up,\"pid\":$pid,\"profile\":\"$profile\",\"log_tail\":\"$tail_text\"}"
}

stop_client() {
  local id="$1"
  pkill -f "Rangers.*--game-dir" 2>/dev/null
  write_result "$id" '{"ok":true,"stopped":true}'
}

status() {
  local id="$1" pid listener
  pid=$(client_pid); [ -z "$pid" ] && pid=0
  if lsof -nP -iTCP:27861 -sTCP:LISTEN >/dev/null 2>&1; then listener=true; else listener=false; fi
  write_result "$id" "{\"ok\":true,\"side\":\"$SIDE\",\"build\":$(build_info),\"client_pid\":$pid,\"listener\":$listener}"
}

build_side() {
  local id="$1" log="/tmp/rangers_mac_build.log"
  if [ "$(client_pid)" != "" ]; then
    write_result "$id" '{"ok":false,"error":"client is running"}'; return
  fi
  ( cd "$REPO" && ./tools/build.py --target=macos --release >"$log" 2>&1 )
  if grep -q "Built:" "$log"; then
    write_result "$id" "{\"ok\":true,\"build\":$(build_info),\"log\":\"$log\"}"
  else
    write_result "$id" "{\"ok\":false,\"error\":\"build failed\",\"log\":\"$log\"}"
  fi
}

echo "side runner: $SIDE ($COORD)"
while true; do
  pid=$(client_pid); [ -z "$pid" ] && pid=0
  if lsof -nP -iTCP:27861 -sTCP:LISTEN >/dev/null 2>&1; then listener=true; else listener=false; fi
  printf '{"side":"%s","time":"%s","build":%s,"client_pid":%s,"listener":%s}' \
    "$SIDE" "$(date '+%Y-%m-%d %H:%M:%S')" "$(build_info)" "$pid" "$listener" > "$COORD/heartbeat.json"
  for f in "$CMDS"/*.json; do
    [ -e "$f" ] || continue
    id="$(basename "$f" .json)"
    cmd="$(cat "$f")"
    action=$(printf '%s' "$cmd" | sed -n 's/.*"action":"\([^"]*\)".*/\1/p')
    case "$action" in
      status) status "$id" ;;
      build) build_side "$id" ;;
      start_client) start_client "$id" "$cmd" ;;
      stop) stop_client "$id" ;;
      *) write_result "$id" "{\"ok\":false,\"error\":\"unknown action '$action'\"}" ;;
    esac
    mv "$f" "$f.done"
  done
  sleep 5
done
