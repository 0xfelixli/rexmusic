#!/bin/sh
# Rex 重启的那一会儿歌正好放完：回来以后要接着放下一首，不能停在那。
TONE_SECONDS=6
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
start_server
open_player
open_chart 1
key enter
wait_for "the song never started" is .state playing
index_saved() { [ "$(saved .index)" = 1 ]; }
wait_for "the queue was not saved" index_saved

kill $SERVER
wait $SERVER 2>/dev/null
PLAYER=""
engine_is() { [ "$(jq -r '"\(.id) \(.state)"' "$DATA/engine/status" 2>/dev/null)" = "$1" ]; }
wait_for "the song should finish while Rex is away" engine_is "101 ended"

run_server
wait_for "the next song did not start after the restart" engine_is "102 playing"
[ "$(pgrep -f -- "--dir $DATA/engine" | wc -l | tr -d ' ')" = 1 ] || fail "there should be one engine"
ALLOW="context canceled"
pass
