#!/bin/sh
# 「正在播放」那一页：封面画成色块（方向和颜色都对）、歌名歌手专辑、接下来放什么、歌词；各种大小都能画。
TONE_SECONDS=30
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
start_server
open_player 100 30
open_chart 1

# 没有歌的时候也能开
key n
wait_for "n did not open the now playing page" viewing .kind now
shows "Nothing is playing" || fail "an empty now playing page should say so"
key n
wait_for "n again should go back" viewing .kind tracks

key enter
wait_for "the song never started" is .state playing
wait_for "the cover was not fetched" is .cover true
key n
wait_for "n did not open the now playing page" viewing .kind now
shows "RexMusic › Charts › Test Chart › Now playing" || fail "the path line is wrong"
shows "1 / 7" || fail "the position in the queue is missing"
shows "First Song" || fail "the song name is missing"
shows "Test Album" || fail "the album is missing"
shows "Next: Second Song - Beta" || fail "the next song is missing"
wait_for "no lyrics on the page" shows "line"
shows "▀" || fail "no cover was drawn"
# 封面上半是红的、下半是蓝的：最上面一行的字上下都是红，最下面一行上下都是蓝，中间没有上蓝下红
vt() { rex capture -s "$SID" -b "$PLAYER" --format=vt; }
vt | grep -q "38;2;255;0;0.*48;2;255;0;0" || fail "the top of the cover should be red"
vt | grep -q "38;2;0;0;255.*48;2;0;0;255" || fail "the bottom of the cover should be blue"
vt | grep -q "38;2;0;0;255.*48;2;255;0;0" && fail "the cover is upside down"

# 翻译单独一行放在那句下面
call seek '{"to":1.2}' >/dev/null
wait_for "the translation is missing" shows "translated one"

# 正在唱的那句：唱过的字是封面里挑出来的颜色（测试封面最鲜艳的是红，调亮后是 235,0,0）
vt | grep -q "38;2;235;0;0" || fail "the line being sung should use the colour picked from the cover"
shows "Drawing failed" && fail "the page failed to draw"

# 换歌：页面跟着换
key "]"
wait_for "the page did not follow the next song" shows "2 / 7"
wait_for "a song without lyrics should say so" shows "No lyrics for this song"
wait_for "the cover of the next song was not fetched" is .cover true

# 各种大小
for dims in "24 4" "30 8" "40 12" "50 20" "60 40" "80 15" "120 20" "200 50" "100 30"; do
  set -- $dims
  size "$PLAYER" "$1" "$2"
  sleep 0.3
  screen >/dev/null || fail "could not read the screen at $dims"
done
shows "Second Song" || fail "the page is broken after resizing"

# 列表页够高时，下面那块也有小封面
key esc
wait_for "esc did not go back to the list" viewing .kind tracks
shows "▀" || fail "the list page should show a small cover when it is tall enough"
size "$PLAYER" 100 20
gone() { ! shows "▀"; }
wait_for "a short pane should not show the small cover" gone
call stop >/dev/null
pass
