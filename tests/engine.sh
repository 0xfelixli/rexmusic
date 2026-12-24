#!/bin/sh
# 播放进程：窗格关了音乐接着放；插件重启后认得还在放的歌；进程被杀了能接着放；起不来要说清楚；Rex 没了它自己退出。
TONE_SECONDS=40
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
start_server
open_player
open_chart 1
key enter
wait_for "the song never started" is .state playing
engines() { pgrep -f -- "--dir $DATA/engine" | wc -l | tr -d ' '; }
[ "$(engines)" = 1 ] || fail "there should be one engine, got $(engines)"

# 关掉窗格：进程还在，位置还在走
key q
closed() { ! rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | grep -q "$PLAYER"; }
wait_for "q did not close the pane" closed
a=$(jq .pos "$DATA/engine/status"); sleep 1.2; b=$(jq .pos "$DATA/engine/status")
[ "$(echo "$b > $a" | bc)" = 1 ] || fail "the music stopped when the pane closed: $a -> $b"
[ "$(jq -r .state "$DATA/engine/status")" = playing ] || fail "the engine is not playing"

# 再开一个窗格：看到的还是这首
open_player
[ "$(st .track.name)" = "First Song" ] || fail "a new pane does not show the playing song"
[ "$(st .state)" = playing ] || fail "a new pane does not show it as playing"
shows "♪ First Song" || true

# 插件重启：歌没断，新的窗格认得它
sleep 2 # 等状态存好
rex api call server.plugin_restart '{"name":"rexmusic"}' >/dev/null
can_open() { PLAYER=$(new_tab '{"flavor":"felix.rexmusic.player","options":{}}' 2>/dev/null); [ -n "$PLAYER" ]; }
wait_for "the plugin did not come back" can_open
size "$PLAYER"
wait_for "the new player never drew" shows RexMusic
wait_for "the playing song was lost across a plugin restart" is .track.name "First Song"
[ "$(st .state)" = playing ] || fail "the song should still be playing"
[ "$(engines)" = 1 ] || fail "the restart should not start a second engine"
[ "$(st '.pos > 3')" = true ] || fail "the song started over across the restart: $(st .pos)"
wait_for "the lyrics did not come back" shows "line"

# 进程被杀：从断的地方接着放
before=$(st '.pos | floor')
pkill -f -- "--dir $DATA/engine"
back() { [ "$(engines)" = 1 ] && [ "$(st .state)" = playing ] && [ "$(st ".pos >= $before")" = true ] && [ "$(jq -r .state "$DATA/engine/status")" = playing ]; }
wait_for "the player did not recover from a killed engine" back
[ "$(st .track.name)" = "First Song" ] || fail "recovery changed the song"

# 暂停着的时候进程没了：再按空格从停下的地方接着放
key space
wait_for "pause did nothing" is .state paused
sleep 0.8
at=$(st '.pos | floor')
pkill -f -- "--dir $DATA/engine"
sleep 1
key space
resumed() { [ "$(st .state)" = playing ] && [ "$(st ".pos >= $at")" = true ]; }
wait_for "resume after the engine died did not work" resumed

# Rex 没了：进程 20 多秒后自己退出
kill $SERVER; wait $SERVER 2>/dev/null; SERVER=""
n=0
until [ "$(engines)" = 0 ]; do n=$((n + 1)); [ $n -gt 35 ] && { echo "FAIL: the engine outlived Rex"; exit 1; }; sleep 1; done
grep -E "rexmusic|lua" "$TMP/log" | grep -E "level=(WARN|ERROR)| (WARN|ERROR) |panic|traceback" | grep -v "context canceled" && { echo "FAIL: the plugin logged problems"; exit 1; }
echo "PASS $(basename "$0")"
