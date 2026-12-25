#!/bin/sh
# 菜单：上下移动、进去、退回、长歌单（要补取后面的歌）、搜索和切换搜索的种类、按链接开歌单、帮助、各种窗格大小。
. "$(dirname "$0")/lib.sh"
start_server
open_player

[ "$(view '.items | length')" = 10 ] || fail "the home menu should have 10 items"
[ "$(view '.items[9].label')" = "Sign in" ] || fail "the last item should be Sign in"
key j
wait_for "j did not move down" viewing .selected 2
key k
wait_for "k did not move up" viewing .selected 1
key esc
[ "$(view '.path | length')" = 1 ] || fail "esc at the home menu should stay there"

# 60 首的歌单：服务一次只给 50 首的完整信息，剩下 10 首要补取
open_chart 2
[ "$(view '.items | length')" = 60 ] || fail "the long list should have 60 songs, got $(view '.items | length')"
[ "$(requests /api/v3/song/detail)" = 1 ] || fail "the missing songs were not fetched in one request"
key shift+g
wait_for "G did not go to the last song" viewing .selected 60
shows "Number 60" || fail "the list did not scroll to the last song"
key g
wait_for "g did not go to the first song" viewing .selected 1
shows "Number 1 " || fail "the list did not scroll back"

key esc
wait_for "esc did not go back" viewing '.path | length' 2
key backspace
wait_for "backspace did not go back" viewing '.path | length' 1

# 很大的 id 不能变成科学计数法；歌名里的控制字符不能到屏幕上
open_chart 1
[ "$(view '.items[5].id')" = 2163210456789 ] || fail "a big id was mangled: $(view '.items[5].id')"
screen | grep -q "$(printf '\033')" && fail "a control character from a song name reached the screen"
shows "晴天" || fail "a name with wide characters is missing"

# 空歌单
key esc
call select '{"index":3}' >/dev/null
key enter
wait_for "an empty list should say so" shows "Nothing here."
key esc esc

# 搜索
call search '{"text":"song"}' >/dev/null
wait_for "the search never answered" viewing '.items | length' 5
shows "Search “song” · songs" || fail "the path does not show the search"
key tab
wait_for "tab did not switch to playlists" viewing '.items[0].label' "Test Chart"
[ "$(view '.path | length')" = 2 ] || fail "switching the kind of search should not stack menus"
key enter
wait_for "a found playlist did not open" viewing '.items | length' 7
key esc
call search '{"text":"first"}' >/dev/null
wait_for "the second search never answered" viewing '.items | length' 1
[ "$(view '.path | length')" = 2 ] || fail "a new search should replace the old one"
call search '{"text":"zzz-nothing"}' >/dev/null
wait_for "a search without results should say so" shows "Nothing here."
key esc

# 按链接开歌单
[ "$(call playlist '{"link":"https://music.163.com/#/playlist?id=2"}' | jq -r .id)" = 2 ] || fail "the playlist link was not understood"
wait_for "the linked playlist never loaded" viewing '.items | length' 60
[ "$(call playlist '{"link":"no numbers here"}' | jq -r .ok)" = false ] || fail "a bad link should be refused"
[ "$(call select '{"index":999}' | jq -r .ok)" = false ] || fail "selecting a missing item should be refused"

# 帮助：任何键关掉它，而且那个键不再起别的作用
key "shift+/"
wait_for "? did not show the keys" shows "RexMusic keys"
key q
gone() { ! shows "RexMusic keys"; }
wait_for "a key did not close the help" gone
shows "Long List" || fail "the key that closed the help also closed the pane"

# 各种大小都能画，不出错
for dims in "1 1" "3 1" "10 2" "24 4" "30 8" "40 11" "60 12" "80 15" "99 22" "200 50" "100 30"; do
  set -- $dims
  size "$PLAYER" "$1" "$2"
  sleep 0.2
  screen >/dev/null || fail "could not read the screen at $dims"
done
size "$PLAYER" 200 50
two() { screen | grep -q "1\. Number 1 .* 2\. Number 2 "; }
wait_for "a wide pane should use two columns" two
key l
wait_for "l did not move right" viewing .selected 2
key j
wait_for "j in two columns should move one row" viewing .selected 4
key h
wait_for "h did not move left" viewing .selected 3
size "$PLAYER" 30 8
wait_for "a small pane should still show the list" shows "Number"
pass
