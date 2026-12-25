#!/bin/sh
# 音质：b 换一档，正在放的歌从原来的位置用新的音质接着放；设置里关掉听歌上报就不报。
TONE_SECONDS=30
export TONE_SECONDS
SETTINGS="report_plays = false,"
. "$(dirname "$0")/lib.sh"
seed_session
start_server
open_player 100 30
call select '{"index":5}' >/dev/null
key enter
wait_for "the charts never loaded" viewing '.items | length' 4
call select '{"index":1}' >/dev/null
key enter
wait_for "the chart never loaded" viewing '.items | length' 7
key enter
wait_for "the song never started" is .state playing
[ "$(st '"\(.level) \(.quality)"')" = "exhigh 320k" ] || fail "the default quality is wrong: $(st '"\(.level) \(.quality)"')"
level_asked() { grep "player/url/v1" "$TMP/requests.log" | tail -1 | grep -q "\"level\": \"$1\""; }
level_asked exhigh || fail "the song address was not asked for at 320k"
shows "320k" || fail "the quality is not on screen"

call seek '{"to":12}' >/dev/null
sleep 1
key b
wait_for "b did not switch to lossless" is .quality "FLAC 999k"
level_asked lossless || fail "the song address was not asked for again as lossless"
shows "Sound quality: lossless" || fail "the change was not announced"
shows "FLAC 999k" || fail "the new quality is not on screen"
wait_for "the song should keep playing after the switch" is .state playing
[ "$(st '.pos >= 12')" = true ] || fail "the switch lost the position: $(st .pos)"
level_saved() { [ "$(saved .level)" = lossless ]; }
wait_for "the quality was not saved" level_saved

# 暂停着换：不自己响起来，按空格时用新的音质接着放
key space
wait_for "space did not pause" is .state paused
key b
sleep 1
[ "$(st .state)" = paused ] || fail "changing the quality while paused should not start playing"
key space
wait_for "resume did not use the new quality" is .quality "FLAC 1999k"
wait_for "resume did not play" is .state playing
[ "$(st '.pos >= 12')" = true ] || fail "resume lost the position: $(st .pos)"
key b
wait_for "after hi-res comes 128k" is .quality 128k

# 设置里关了上报：听得再久也不报
sleep 6
key "]"
wait_for "the next song never started" is .track.name "Second Song"
sleep 1
[ "$(requests /api/feedback/weblog)" = 0 ] || fail "plays were reported although the setting turns that off"
call stop >/dev/null
pass
