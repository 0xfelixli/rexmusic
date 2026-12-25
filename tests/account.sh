#!/bin/sh
# 登录后账号里的东西：收藏改的是账号、私人 FM、心动模式、云盘、听歌上报。
TONE_SECONDS=30
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
seed_session
start_server
open_player 100 30
wait_for "the home menu should have the account items" viewing '.items | length' 14
[ "$(view '[.items[0,1,2,3].label] | join(",")')" = "Daily recommendations,Private FM,My playlists,Cloud disk" ] ||
  fail "the account items are missing or out of order"
liked_in_account() { jq -e "index($1) != null" "$TMP/likes.json" >/dev/null 2>&1; }
sent() { grep "^$1 " "$TMP/requests.log" | tail -1 | cut -d' ' -f2-; }

# 收藏：账号里收藏着的歌带 ♥；按 f 改的是账号，不是本机
call select '{"index":5}' >/dev/null
key enter
wait_for "the charts never loaded" viewing '.items | length' 4
call select '{"index":1}' >/dev/null
key enter
wait_for "the chart never loaded" viewing '.items | length' 7
heart() { screen | grep -F "$1" | grep -q "♥"; }
wait_for "a song liked in the account should show a heart" heart "Second Song"
heart "First Song" && fail "a song that is not liked shows a heart"
key f
wait_for "the like did not reach the account" liked_in_account 101
shows "Liked: First Song (in your account)" || fail "the like was not announced"
heart "First Song" || fail "the liked song shows no heart"
[ "$(sent /api/radio/like | jq -r '"\(.trackId) \(.like) \(._os) \(.csrf_token)"')" = "101 true pc fake-csrf" ] ||
  fail "the like request is wrong: $(sent /api/radio/like)"
sleep 1
[ "$(saved '.liked // [] | length')" = 0 ] || fail "a like made while signed in should not go to the local list"
key f
unliked() { ! liked_in_account 101; }
wait_for "the unlike did not reach the account" unliked
# 没改成要说出来，画面上不能假装成了
touch "$TMP/down"
key f
wait_for "a failed like should be reported" shows "Could not like First Song"
rm "$TMP/down"
heart "First Song" && fail "a failed like shows a heart"

# 听歌上报：听够几秒再换歌才报，带上是哪个歌单里的
key enter
wait_for "the song never started" is .state playing
[ "$(requests /api/feedback/weblog)" = 0 ] || fail "nothing should be reported yet"
sleep 6.5
key "]"
reported() { [ "$(requests /api/feedback/weblog)" = 1 ]; }
wait_for "the play was not reported" reported
[ "$(sent /api/feedback/weblog | jq -r '.logs | fromjson | .[0] | "\(.action) \(.json.id) \(.json.sourceId) \(.json.end) \(.json.time >= 5)"')" = "play 101 1 playend true" ] ||
  fail "the play report is wrong: $(sent /api/feedback/weblog)"
wait_for "the next song never started" is .track.name "Second Song"
key "]"
wait_for "the song after never started" is .track.name "Members Only"
sleep 1
[ "$(requests /api/feedback/weblog)" = 1 ] || fail "a song skipped after a second should not be reported"

# 心动模式：从选中的歌出发，队列换成服务挑的
call select '{"index":1}' >/dev/null
key i
wait_for "heartbeat mode did not start" shows "Heartbeat mode: 2 songs"
[ "$(st '"\(.track.name) \(.queue)"')" = "First Song 3" ] || fail "the heartbeat queue is wrong: $(st '"\(.track.name) \(.queue)"')"
[ "$(sent /api/playmode/intelligence/list | jq -r '"\(.songId) \(.playlistId)"')" = "101 1" ] || fail "the heartbeat request is wrong"

# Liked songs 是账号里的那个歌单；d 取消收藏
key esc esc
call select '{"index":9}' >/dev/null
key enter
wait_for "the account's liked songs did not load" viewing '.items | length' 7
call select '{"index":2}' >/dev/null
key d
gone() { ! liked_in_account 102; }
wait_for "d did not unlike in the account" gone
wait_for "the unliked song should leave the list" viewing '.items | length' 6
key esc

# 云盘：没对上曲库的歌用上传时的名字
call select '{"index":4}' >/dev/null
key enter
wait_for "the cloud disk did not load" viewing '.items | length' 2
[ "$(view '.items[1].label')" = "My Upload" ] || fail "an unmatched upload lost its name"
key esc

# 私人 FM：一批批要歌，放到最后一首前先要好下一批
call select '{"index":2}' >/dev/null
key enter
wait_for "Private FM never started" is .track.name "Number 1"
wait_for "Private FM is not playing" is .state playing
[ "$(st .fm)" = true ] || fail "the player does not know it is in Private FM"
wait_for "Private FM should open the now playing page" viewing .kind now
shows "◉ private FM" || fail "the page does not say it is Private FM"
key "]"
wait_for "the second FM song never started" is .track.name "Number 2"
wait_for "the queue was not topped up" is .queue 4
key m
wait_for "m should explain itself in Private FM" shows "Private FM picks the order"
[ "$(st .mode)" = order ] || fail "m changed the play mode in Private FM"
key "]"
wait_for "the third FM song never started" is .track.name "Number 3"
# D：这首以后不要再放，换下一首
key shift+d
wait_for "D did not move on" is .track.name "Number 4"
shows "will not play this again: Number 3" || fail "the bin was not announced"
[ "$(sent /api/radio/trash/add | jq -r .songId)" = 1003 ] || fail "the bin request is wrong"
fm_saved() { [ "$(saved .fm)" = true ]; }
wait_for "Private FM was not saved" fm_saved
# 没歌可给时说清楚
touch "$TMP/fm_empty"
call stop >/dev/null
key esc
call select '{"index":2}' >/dev/null
key enter
wait_for "an empty Private FM should be reported" shows "nothing to play right now"
rm "$TMP/fm_empty"

# 放别的列表就离开 FM
call select '{"index":1}' >/dev/null
key enter
wait_for "the daily songs did not load" viewing '.items | length' 2
key enter
wait_for "the daily song never started" is .track.name "First Song"
[ "$(st .fm)" = false ] || fail "playing a list should leave Private FM"
call stop >/dev/null
pass
