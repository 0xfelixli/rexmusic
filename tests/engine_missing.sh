#!/bin/sh
# 播放进程起不来（没装编译工具、路径不对）：请求要靠它加密，所以列表取不到。要说清楚原因，窗格照常能用。
ENGINE=/nonexistent/rexmusic-engine
. "$(dirname "$0")/lib.sh"
start_server
open_player
key g enter
wait_for "a missing engine should be reported" shows "Could not run the audio engine"
[ "$(st .state)" = idle ] || fail "nothing should be playing"
key esc
wait_for "the menus should still work" viewing '.path | length' 1
shows "Charts" || fail "the home menu should still draw"
ALLOW="nonexistent"
pass
