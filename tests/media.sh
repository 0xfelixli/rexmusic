#!/bin/sh
# 媒体键（系统发给播放进程的命令）：暂停、继续、拖进度播放进程自己办，换歌和收藏交给插件。
# 这里不碰系统：播放进程带着 --no-media，命令是往它的队列里放一条 remote 假装的。
# 还有：插件更新后，还在跑的旧播放进程在放下一首时换成新的。
TONE_SECONDS=30
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
ENGINE=$(engine)
start_server
open_player 100 30
open_chart 1
engines() { pgrep -f -- "--dir $DATA/engine" | wc -l | tr -d ' '; }

# 一个「旧版本」的播放进程（同一个程序换了个路径）先占着
cp "$ENGINE" "$TMP/old-engine"
mkdir -p "$DATA/engine/q"
"$TMP/old-engine" --dir "$DATA/engine" --no-media
old_up() { [ "$(jq -r .bin "$DATA/engine/status" 2>/dev/null)" = "$TMP/old-engine" ]; }
wait_for "the old engine never started" old_up
key enter
wait_for "the song never started" is .state playing
[ "$(jq -r .bin "$DATA/engine/status")" = "$ENGINE" ] || fail "the old engine was not replaced: $(jq -r .bin "$DATA/engine/status")"
[ "$(engines)" = 1 ] || fail "there should be one engine, got $(engines)"
ps -o args= -p "$(jq -r .pid "$DATA/engine/status")" | grep -q -- "--no-media" || fail "media_keys = false did not reach the engine"

remote() {
  n=$(python3 -c 'import time; print(int(time.time() * 1000))')
  printf '{"seq":%s,"ts":%s,"op":"remote","command":"%s","pos":%s}' "$n" "$((n / 1000))" "$1" "${2:-0}" >"$DATA/engine/$n.tmp"
  mv "$DATA/engine/$n.tmp" "$DATA/engine/q/$n.json"
}
remote pause
wait_for "a pause from the media keys was not followed" is .state paused
shows "‖" || fail "the pane does not show the pause"
remote play
wait_for "a play from the media keys was not followed" is .state playing
remote toggle
wait_for "play/pause did not pause" is .state paused
remote toggle
wait_for "play/pause did not resume" is .state playing
remote seek 20
moved() { [ "$(st '.pos >= 19')" = true ]; }
wait_for "dragging the position in the system controls did nothing" moved
remote next
wait_for "next from the media keys did nothing" is .track.name "Second Song"
wait_for "the next song is not playing" is .state playing
remote previous
wait_for "previous from the media keys did nothing" is .track.name "First Song"
wait_for "the previous song is not playing" is .state playing
remote like
wait_for "like from the media keys did nothing" is .track.liked true
wait_for "the like was not announced" shows "Liked: First Song"

# 插件重启后，之前的媒体键不再算一遍
sleep 1
rex api call server.plugin_restart '{"name":"rexmusic"}' >/dev/null
can_open() { PLAYER=$(new_tab '{"flavor":"felix.rexmusic.player","options":{}}' 2>/dev/null); [ -n "$PLAYER" ]; }
wait_for "the plugin did not come back" can_open
size "$PLAYER"
wait_for "the new player never drew" shows RexMusic
wait_for "the music should still be playing" is .state playing
sleep 2
[ "$(st '"\(.track.name) \(.state) \(.track.liked)"')" = "First Song playing true" ] ||
  fail "old media key presses were replayed: $(st '"\(.track.name) \(.state) \(.track.liked)"')"
[ "$(engines)" = 1 ] || fail "there should still be one engine, got $(engines)"
call stop >/dev/null
ALLOW="context canceled"
pass
