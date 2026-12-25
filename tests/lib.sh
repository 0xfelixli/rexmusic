# 测试共用：起一个隔离的 Rex server（自己的 socket、配置、状态目录）、一个只在本机的假音乐服务、一个静音的播放进程。
# 不连正在用的 Rex，不连真的音乐服务，不出声（音量存成 0，放的是一段几乎听不见的测试音）。需要 jq、python3、swiftc。
# 用法：在 tests/xxx.sh 开头 `. "$(dirname "$0")/lib.sh"`，然后 start_server、open_player……最后 `pass`。
# 要给插件加设置，在 start_server 之前设 SETTINGS；要换测试音的长度，设 TONE_SECONDS。
set -u
ROOT=${ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
TMP=$(mktemp -d /tmp/rexmusic.XXXXXX)
SOCK="unix://$TMP/s.sock"
REX=$(command -v rex) || { echo "rex not found"; exit 1; }
SID="" PLAYER="" SERVER="" API=""
SETTINGS=${SETTINGS:-}
DATA="$TMP/data"
SILENT='{"volume":0}'
# 加密请求用的密钥固定下来，假的音乐服务才解得开（真的服务用的是每次随机的）
KEY=k3Yf0rT3st1ng0nL

rex() { env -i HOME="$HOME" PATH="/usr/bin:/bin" "$REX" -S "$SOCK" "$@"; }
# 假装已经登录（在 start_server 之前调）：存好的 cookie 和状态文件里记的人
seed_session() {
  mkdir -p "$DATA"
  printf '# Netscape HTTP Cookie File\n127.0.0.1\tFALSE\t/\tFALSE\t0\tMUSIC_U\tfake-session\n127.0.0.1\tFALSE\t/\tFALSE\t0\t__csrf\tfake-csrf\n' >"$DATA/cookies.txt"
  SEED=${SEED:-'{"volume":0,"user":{"id":"42","name":"Tester"}}'}
}
cleanup() {
  {
    [ -n "$SERVER" ] && kill $SERVER
    [ -n "$API" ] && kill $API
    pkill -f -- "--dir $DATA/engine"
    wait
    rm -rf "$TMP"
  } 2>/dev/null
}
trap cleanup EXIT

screen() { rex capture -s "$SID" -b "${1:-$PLAYER}" --trim; }
fail() {
  echo "FAIL: $1"
  [ -n "$PLAYER" ] && { echo "--- player"; screen 2>&1; echo "--- status"; call status 2>&1; }
  echo "--- plugin log"; grep -v -E "INFO +(control|request)" "$TMP/log" | tail -15
  exit 1
}
pass() {
  # 只认日志级别。故意弄坏东西的检查用 ALLOW（一个 grep -E 的式子）放过它预期会有的那几句警告
  grep -E "rexmusic|lua" "$TMP/log" | grep -E "level=(WARN|ERROR)| (WARN|ERROR) |panic|traceback" |
    grep -v -E "${ALLOW:-^\$never\$}" && fail "the plugin logged problems"
  echo "PASS $(basename "$0")"
}
# wait_for 说明 命令...：10 秒内命令成功就继续。条件要写成函数：参数只展开一次，写 [ "$(...)" = x ] 不会重新算
wait_for() {
  what=$1; shift
  n=0
  until "$@" >/dev/null 2>&1; do
    n=$((n + 1)); [ $n -gt 100 ] && fail "$what"
    sleep 0.1
  done
}
shows() { screen | grep -q -F -- "$1"; }

# 播放进程只编一次，源码没变就接着用
engine() {
  out="${TMPDIR:-/tmp}/rexmusic-test-engine"
  if [ ! -x "$out" ] || [ "$ROOT/engine/engine.swift" -nt "$out" ]; then
    /usr/bin/swiftc -O -swift-version 5 -o "$out" "$ROOT/engine/engine.swift" -Xlinker -sectcreate -Xlinker __TEXT \
      -Xlinker __info_plist -Xlinker "$ROOT/engine/Info.plist" >"$TMP/build.log" 2>&1 || { cat "$TMP/build.log"; exit 1; }
  fi
  echo "$out"
}

start_api() {
  REXMUSIC_TEST_KEY=$KEY python3 "$ROOT/tests/fake_api.py" "$TMP" &
  API=$!
  wait_for "the fake music service never started" test -s "$TMP/port"
  PORT=$(cat "$TMP/port")
}

# seed：开始前放进状态文件的内容（JSON），默认只有音量 0
start_server() {
  mkdir -p "$TMP/config" "$DATA"
  [ -f "$DATA/state.json" ] || echo "${SEED:-$SILENT}" >"$DATA/state.json"
  ln -s "$ROOT" "$TMP/config/rexmusic"
  if [ -n "${LIVE:-}" ]; then
    base="" # 真的音乐服务，播放进程也由插件自己编
    KEY=""
  else
    [ -n "$API" ] || start_api
    ENGINE=${ENGINE:-$(engine)}
    base="api = \"http://127.0.0.1:$PORT\", engine = { \"$ENGINE\" },"
  fi
  # media_keys = false：测试里的播放进程不向系统登记「正在播放」，不抢正在用的那台机器的媒体键
  echo "rex.plugin{ name = \"rexmusic\", module = \"rexmusic\", settings = { state = \"$DATA\", media_keys = false, $base $SETTINGS } }
require(\"rexmusic.config\") {}" >"$TMP/config/init.lua"
  run_server
  SID=$(rex new work --json | jq -r .session_id)
}
# 起 Rex server（配置已经写好）。测试里把它杀掉再起一次，就是「Rex 重启了」
run_server() {
  env -i HOME="$HOME" PATH="/usr/bin:/bin" REXMUSIC_TEST_KEY="$KEY" "$REX" server run --listen "$SOCK" --state-dir "$TMP/state" \
    --config "$TMP/config/init.lua" >>"$TMP/log" 2>&1 &
  SERVER=$!
  wait_for "the plugin never registered its block type" registered
}
registered() { rex block types | grep -q felix.rexmusic.player; }

block_of() { jq -r '.. | strings | select(startswith("block:"))' | head -1; }
new_tab() { rex api call -s "$SID" session.new_window "{\"focus\":false,\"layout\":{\"block\":$1}}" | block_of; }
# 没有 app 连着时窗格没有尺寸，给了尺寸才开始画
size() { rex block call -s "$SID" -b "$1" resize "{\"columns\":${2:-100},\"rows\":${3:-30}}" >/dev/null || fail "could not size $1"; }
open_player() {
  PLAYER=$(new_tab '{"flavor":"felix.rexmusic.player","options":{}}')
  [ -n "$PLAYER" ] || fail "could not open the player"
  size "$PLAYER" "${1:-100}" "${2:-30}"
  wait_for "the player never drew" shows "RexMusic"
}
call() { rex block call -s "$SID" -b "$PLAYER" "$@"; }
key() { rex send-key -s "$SID" -b "$PLAYER" "$@"; }
st() { call status | jq -r "$1"; }                 # 用 jq 取播放状态
view() { call view | jq -r "$1"; }                 # 用 jq 取现在这层菜单
is() { [ "$(st "$1")" = "$2" ]; }                  # 给 wait_for 用：is .state playing
viewing() { [ "$(view "$1")" = "$2" ]; }
requests() { grep -c -- "$1" "$TMP/requests.log" 2>/dev/null || true; }
saved() { jq -r "$1" "$DATA/state.json"; }
# 打开第 n 个歌单（从首页进 Charts）
open_chart() {
  key g enter
  wait_for "the charts never loaded" viewing '.items | length' 4
  call select "{\"index\":${1:-1}}" >/dev/null
  key enter
  wait_for "the playlist never loaded" viewing .kind tracks
  wait_for "the playlist never finished loading" viewing .loading false
}
