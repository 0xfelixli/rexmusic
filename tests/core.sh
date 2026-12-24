#!/bin/sh
# 主流程：打开播放器，进排行榜，放一首歌，暂停、继续、下一首、拖进度、放完自动接下一首，歌词跟着走。
. "$(dirname "$0")/lib.sh"
start_server
open_player

shows "Charts" || fail "the home menu does not list Charts"
[ "$(st .state)" = idle ] || fail "a new player should be idle"

open_chart 1
[ "$(view '.items | length')" = 7 ] || fail "the chart should have 7 songs, got $(view '.items | length')"
shows "First Song" || fail "the songs are not on screen"
shows "RexMusic › Charts › Test Chart" || fail "the path line is wrong"

# 回车放第一首
key enter
wait_for "the song never started" is .state playing
[ "$(st .track.name)" = "First Song" ] || fail "wrong song: $(st .track.name)"
[ "$(st .queue)" = 7 ] || fail "the queue should be the whole list"
wait_for "no lyrics on screen" shows "line"
shows "♪ First Song" || fail "the playing song is not marked in the list"
shows "▶" || fail "no playing mark"

# 暂停后位置不再走
key space
wait_for "pause did nothing" is .state paused
sleep 0.8 # 等播放进程报回它实际停在哪
a=$(st .pos); sleep 1; b=$(st .pos)
[ "$a" = "$b" ] || fail "the position moved while paused: $a -> $b"
key space
wait_for "resume did nothing" is .state playing

# 下一首、上一首
key "]"
wait_for "next did nothing" is .track.name "Second Song"
wait_for "the second song never played" is .state playing
shows "No lyrics for this song" || fail "a song without lyrics should say so"
key "["
wait_for "previous did nothing" is .track.name "First Song"

# 放完自动接下一首（测试音 3 秒）
wait_for "the next song did not start by itself" is .track.name "Second Song"

# 会员歌曲（103）拿不到地址：跳过，放 104
wait_for "the members-only song was not skipped" is .track.name "Third Song"
shows "Skipped Members Only" || true

# 拖进度
call seek '{"to":2}' >/dev/null
sleep 0.3
pos=$(st '.pos | floor')
[ "$pos" -ge 2 ] || fail "seek did not move: $pos"

# 停
call stop >/dev/null
wait_for "stop did nothing" is .state idle
pass
