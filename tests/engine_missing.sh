#!/bin/sh
# 播放进程起不来：说清楚原因，停着，别的照常能用。
ENGINE=/nonexistent/rexmusic-engine
. "$(dirname "$0")/lib.sh"
start_server
open_player
open_chart 1
key enter
wait_for "a missing engine should be reported" shows "Could not start the audio engine"
[ "$(st .state)" = idle ] || fail "nothing should be playing"
key esc
wait_for "the menus should still work" viewing '.path | length' 2
pass
