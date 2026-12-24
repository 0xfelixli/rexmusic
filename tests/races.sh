#!/bin/sh
# 审查时找到的几个毛病，每个留一个检查：连着按键命令不能丢；删掉正在放的歌要接着放下一首；
# 放不了的时候上一首的声音要停；重连过一次之后还能再重连；删光之后空格还能用。
TONE_SECONDS=40
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
start_server
open_player
open_chart 1
engine_state() { jq -r "$1" "$DATA/engine/status"; }
engine_is() { [ "$(engine_state "$1")" = "$2" ]; }

key enter
wait_for "the song never started" is .state playing

# 取地址慢的时候连着按：下一首、音量、暂停、继续。最后放着的必须是第二首，而且播放进程也这么认为
touch "$TMP/slow"
key "]" = - space space
rm "$TMP/slow"
wait_for "the next song was lost among the other keys" is .track.name "Second Song"
wait_for "the engine is not on the song the player shows" engine_is .id 102
wait_for "the player and the engine disagree" engine_is .state playing
[ "$(st .state)" = playing ] || fail "the player should show it playing"
key "]" space
wait_for "next then pause should leave the new song paused" engine_is .state paused
[ "$(engine_state .id)" = 104 ] || fail "the engine paused the wrong song: $(engine_state .id)"
[ "$(st .state)" = paused ] || fail "the player should show it paused"
key space
wait_for "resume did nothing" engine_is .state playing

# 删掉正在放的那首：接着放原来排在它后面的，不跳过
key g enter
wait_for "the first song never started" engine_is .id 101
key t
wait_for "the queue did not show" viewing '.path[1]' Queue
key d
wait_for "removing the playing song should play the one after it" is .track.name "Second Song"
[ "$(st .queue)" = 6 ] || fail "the queue should have 6 songs"
[ "$(st .index)" = 1 ] || fail "the index should stay at 1, got $(st .index)"
wait_for "the engine did not follow" engine_is .id 102
key esc

# 换到一张放不了的歌单：上一首的声音要停（这时在首页）
open_chart 4
[ "$(view '.items | length')" = 1 ] || fail "the members-only list should have one song"
key enter
wait_for "nothing should be playing" is .state idle
quiet() { [ "$(engine_state .state)" != playing ]; }
wait_for "the old song kept sounding" quiet

# 停着的时候把最后一首（也是当前这首）删掉，再放别的：空格还能用
key esc
call select '{"index":1}' >/dev/null
key enter
wait_for "the chart never loaded" viewing '.items | length' 7
call select '{"index":7}' >/dev/null
key enter
wait_for "the last song never started" is .index 7
key x t
wait_for "the queue did not show" viewing '.path[1]' Queue
call select '{"index":7}' >/dev/null
key d
wait_for "the song was not removed" is .queue 6
[ "$(st .index)" = 6 ] || fail "the index should move back into the queue, got $(st .index)"
key space
wait_for "space did nothing after the removal" is .state playing

# 播放进程被杀两次（隔十几秒）：两次都接着放这首
name=$(st .track.name)
engines() { pgrep -f -- "--dir $DATA/engine" | wc -l | tr -d ' '; }
recovered() { [ "$(engines)" = 1 ] && [ "$(st .state)" = playing ] && [ "$(engine_state .state)" = playing ]; }
pkill -f -- "--dir $DATA/engine"
wait_for "the player did not recover the first time" recovered
sleep 11
pkill -f -- "--dir $DATA/engine"
wait_for "the player did not recover the second time" recovered
[ "$(st .track.name)" = "$name" ] || fail "the second recovery changed the song to $(st .track.name)"

# 搜索的种类写错了：当作搜歌
call search '{"text":"song","kind":"bogus"}' >/dev/null
wait_for "a search with an unknown kind should list songs" viewing .kind tracks
call stop >/dev/null
pass
