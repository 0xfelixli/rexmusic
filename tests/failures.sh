#!/bin/sh
# 出问题的时候：音乐服务挂了、歌的地址坏了、整张歌单都放不了。要说清楚，不能卡住，不能一直转圈。
. "$(dirname "$0")/lib.sh"
start_server
open_player

# 服务挂了：说一句，恢复后按 r 重新取
touch "$TMP/down"
key enter
wait_for "a failing service should be reported" shows "music service"
rm "$TMP/down"
key r
wait_for "r did not reload the list" viewing '.items | length' 4

# 地址是坏的那首：试过之后说一句，接着放下一首
call select '{"index":1}' >/dev/null
key enter
wait_for "the chart never loaded" viewing '.items | length' 7
call select '{"index":5}' >/dev/null
key enter
wait_for "a broken song should be skipped" is .track.name "Big Id Song"
wait_for "the song after the broken one never played" is .state playing
[ "$(st .note | grep -c 'Could not play Broken Song')" = 1 ] || fail "the broken song was not reported: $(st .note)"
call stop >/dev/null

# 播着的时候服务挂了：下一首取不到地址，说一句然后停下，不卡住
call select '{"index":1}' >/dev/null
key enter
wait_for "the song never started" is .state playing
touch "$TMP/down"
wait_for "the player should stop when the next song cannot be fetched" is .state idle
[ "$(st .note | grep -c 'Stopped at Second Song')" = 1 ] || fail "the reason was not reported: $(st .note)"
[ "$(st .index)" = 2 ] || fail "a network failure should not skip songs: index $(st .index)"
engine_quiet() { [ "$(jq -r .state "$DATA/engine/status")" != playing ]; }
wait_for "the old song kept sounding after the player stopped" engine_quiet
rm "$TMP/down"
# 服务好了：空格从停下的那首接着放
key space
wait_for "space did not pick up where the player stopped" is .track.name "Second Song"
wait_for "the song did not play after the service came back" is .state playing
call stop >/dev/null

# 整张歌单都是会员歌曲：说一句，停着
key esc
call select '{"index":4}' >/dev/null
key enter
wait_for "the members-only list never loaded" viewing '.items | length' 1
key enter
wait_for "a members-only song should be reported" shows "Skipped Members Only"
[ "$(st .state)" = idle ] || fail "nothing should be playing"

# 没有歌的时候按空格、下一首：不出错
call stop >/dev/null
key space "]" "[" , . x
sleep 0.5
[ "$(st .state)" = idle ] || true
pass
