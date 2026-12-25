#!/bin/sh
# 命令面板里的动作：开、关播放器；不开播放器也能暂停、下一首。
. "$(dirname "$0")/lib.sh"
start_server
players() { rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r '[.blocks[] | select(.flavor == "felix.rexmusic.player" and .placement == "placed")] | length'; }
hidden() { rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r '[.blocks[] | select(.flavor == "felix.rexmusic.player" and .placement != "placed")] | length'; }

for a in rexmusic_panel rexmusic_tab rexmusic_toggle rexmusic_next rexmusic_previous rexmusic_like rexmusic_fm rexmusic_quality; do
  rex actions | grep -q "$a" || fail "the action $a is not offered"
done

R=$(rex do -s "$SID" rexmusic_panel) || fail "rexmusic_panel failed: $R"
[ "$(players)" = 1 ] || fail "the panel did not open"
PLAYER=$(rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r '.blocks[] | select(.flavor == "felix.rexmusic.player") | .block_id')
size "$PLAYER"
wait_for "the panel never drew" shows RexMusic
rex do -s "$SID" rexmusic_panel >/dev/null
[ "$(players)" = 0 ] || fail "the panel did not close"

# 没开播放器时用动作控制：先放起来
rex do -s "$SID" rexmusic_panel >/dev/null
PLAYER=$(rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r '.blocks[] | select(.flavor == "felix.rexmusic.player") | .block_id')
size "$PLAYER"
wait_for "the panel never drew" shows RexMusic
open_chart 1
key enter
wait_for "the song never started" is .state playing
rex do -s "$SID" rexmusic_panel >/dev/null
[ "$(players)" = 0 ] || fail "the panel did not close"

[ "$(rex do -s "$SID" rexmusic_toggle | jq -r .state)" = paused ] || fail "the toggle action did not pause"
[ "$(hidden)" = 1 ] || fail "the action should use one hidden player"
[ "$(rex do -s "$SID" rexmusic_toggle | jq -r .state)" != paused ] || fail "the toggle action did not resume"
[ "$(rex do -s "$SID" rexmusic_next | jq -r .track.name)" = "Second Song" ] || fail "the next action did not change the song"
[ "$(rex do -s "$SID" rexmusic_like | jq -r .liked)" = true ] || fail "the like action did not like the song"
[ "$(hidden)" = 1 ] || fail "the actions should reuse the hidden player"

# 再开面板：隐藏的那个收掉，只留一个看得见的
rex do -s "$SID" rexmusic_panel >/dev/null
[ "$(players)" = 1 ] || fail "the panel did not open again"
[ "$(hidden)" = 0 ] || fail "the hidden player was left behind"
PLAYER=$(rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r '.blocks[] | select(.flavor == "felix.rexmusic.player") | .block_id')
call stop >/dev/null
rex do -s "$SID" rexmusic_panel >/dev/null
[ "$(players)" = 0 ] || fail "the panel did not close"

# 在新标签页里开：多一个标签页，切到它；再来一次不开第二个，还是切到它
tabs() { rex api call session.view "{\"session_id\":\"$SID\"}" | jq -r '.windows | length'; }
active() { rex api call session.view "{\"session_id\":\"$SID\"}" | jq -r .active_window_id; }
window_of() { rex api call session.list_blocks "{\"session_id\":\"$SID\"}" | jq -r --arg b "$1" '.blocks[] | select(.block_id == $b) | .window_id'; }
before=$(tabs); home=$(active)
T=$(rex do -s "$SID" rexmusic_tab | jq -r .id)
[ "$(tabs)" = $((before + 1)) ] || fail "the action did not open a new tab"
[ "$(active)" = "$(window_of "$T")" ] || fail "the new tab is not the one showing"
rex api call session.focus_window "{\"session_id\":\"$SID\",\"window_id\":\"$home\"}" >/dev/null || fail "could not go back to the first tab"
[ "$(active)" = "$home" ] || fail "the first tab is not showing"
[ "$(rex do -s "$SID" rexmusic_tab | jq -r .id)" = "$T" ] || fail "a second run should go to the open player"
[ "$(tabs)" = $((before + 1)) ] || fail "a second run opened another tab"
[ "$(active)" = "$(window_of "$T")" ] || fail "a second run did not go to the player's tab"
pass
