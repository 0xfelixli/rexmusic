#!/bin/sh
# 扫码登录：画出二维码，跟着手机上的动作走，登录后多出自己的歌单和每日推荐、会员歌曲能放；
# 登录存得住（插件重启还在）、能退出、服务说失效了就回到没登录。假服务用几个文件假装手机上的动作。
. "$(dirname "$0")/lib.sh"
start_server
open_player 100 34
JAR="$DATA/cookies.txt"
signed() { [ "$(st '.user // "nobody"')" = "$1" ]; }
home_items() { [ "$(view '.path | length')" = 1 ] && [ "$(view '.items | length')" = "$1" ]; }

signed nobody || fail "a new player should not be signed in"
call select '{"index":10}' >/dev/null
key enter
wait_for "the sign-in screen did not open" viewing .kind login
wait_for "no sign-in code was drawn" viewing .sign_in waiting
shows "Scan this code" || fail "the instructions are missing"
screen | grep -q "█▀▀▀▀▀█" || fail "the code on screen does not look like a QR code"
[ "$(requests qrcode/unikey)" = 1 ] || fail "one code should have been asked for"
[ "$(stat -f %Lp "$JAR")" = 600 ] || fail "the cookie file should be readable only by its owner, got $(stat -f %Lp "$JAR")"
grep -q "sDeviceId" "$JAR" || fail "the device id cookie is missing"

# 窗格太小：说要多大，不画一个扫不了的码
size "$PLAYER" 60 14
wait_for "a small pane should say the code does not fit" shows "too small to show the sign-in code"
size "$PLAYER" 60 36
wait_for "a narrow, tall pane should show the code with the text below" shows "Scan with the NetEase Cloud Music app"
size "$PLAYER" 100 34
wait_for "the code did not come back" shows "Scan this code"

# 手机扫了
touch "$TMP/qr_scanned"
wait_for "a scan was not shown" shows "confirm on your phone"
# 码过期：自动换一个新的
touch "$TMP/qr_expired"
two_codes() { [ "$(requests qrcode/unikey)" = 2 ]; }
wait_for "an expired code was not replaced" two_codes
# r 也换一个新的
key r
three_codes() { [ "$(requests qrcode/unikey)" = 3 ]; }
wait_for "r did not ask for a new code" three_codes
# 退出这一层就不再问了
key esc
wait_for "esc did not leave the sign-in screen" home_items 10
sleep 2.5; a=$(requests qrcode/client/login); sleep 2.5; b=$(requests qrcode/client/login)
[ "$a" = "$b" ] || fail "the player kept asking after the sign-in screen was closed"

# 再进去，手机上确认了：登录成功
call select '{"index":10}' >/dev/null
key enter
wait_for "the sign-in screen did not open again" viewing .kind login
touch "$TMP/qr_confirmed"
wait_for "the sign-in did not finish" signed Tester
shows "Signed in as Tester" || fail "the sign-in was not announced"
wait_for "the home menu should have the two personal items and Sign out" home_items 12
[ "$(view '.items[0].label')" = "Daily recommendations" ] || fail "the first item should be the daily songs"
[ "$(view '.items[11].label')" = "Sign out" ] || fail "the last item should be Sign out"
grep -q MUSIC_U "$JAR" || fail "the session was not saved"
[ "$(stat -f %Lp "$JAR")" = 600 ] || fail "the cookie file lost its permissions"
user_saved() { [ "$(saved '.user.name')" = Tester ]; }
wait_for "who is signed in was not saved" user_saved

# 自己的歌单、每日推荐
call select '{"index":2}' >/dev/null
key enter
wait_for "my playlists did not load" viewing '.items[0].label' "My Favourites"
key esc
call select '{"index":1}' >/dev/null
key enter
wait_for "the daily songs did not load" viewing '.items | length' 2
key esc

# 会员歌曲现在能放
call select '{"index":3}' >/dev/null
key enter
wait_for "the charts never loaded" viewing '.items | length' 4
call select '{"index":1}' >/dev/null
key enter
wait_for "the chart never loaded" viewing '.items | length' 7
call select '{"index":3}' >/dev/null
key enter
wait_for "a members-only song should play when signed in" is .track.name "Members Only"
wait_for "the members-only song never played" is .state playing
call stop >/dev/null

# 插件重启后还是登录着的
sleep 1
rex api call server.plugin_restart '{"name":"rexmusic"}' >/dev/null
can_open() { PLAYER=$(new_tab '{"flavor":"felix.rexmusic.player","options":{}}' 2>/dev/null); [ -n "$PLAYER" ]; }
wait_for "the plugin did not come back" can_open
size "$PLAYER"
wait_for "the new player never drew" shows RexMusic
signed Tester || fail "the sign-in was lost across a plugin restart"
wait_for "the home menu lost the personal items" home_items 12

# 退出：凭据删掉，首页回到 Sign in
call select '{"index":12}' >/dev/null
key enter
wait_for "sign out did nothing" signed nobody
[ ! -e "$JAR" ] || ! grep -q MUSIC_U "$JAR" || fail "the session was not removed"
wait_for "the home menu should be back to 10 items" home_items 10
[ "$(view '.items[9].label')" = "Sign in" ] || fail "the last item should be Sign in again"

# 再登录一次，然后服务说登录失效了：说清楚，回到没登录
call select '{"index":10}' >/dev/null
key enter
wait_for "the second sign-in did not finish" signed Tester
touch "$TMP/session_expired"
call select '{"index":2}' >/dev/null
key enter
wait_for "an expired sign-in should be reported" shows "sign in"
key esc
wait_for "an expired sign-in should bring Sign in back" home_items 10
signed nobody || fail "the player still thinks it is signed in"
ALLOW="context canceled"
pass
