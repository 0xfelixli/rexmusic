#!/bin/sh
# 收藏、存歌单、下一首播放、从队列里删、播放模式、音量、最近播放；这些都要存下来，插件重启后还在。
. "$(dirname "$0")/lib.sh"
start_server
open_player
open_chart 1

# 收藏
key f
wait_for "f did not like the song" is .liked 1
shows "♥" || fail "a liked song is not marked"
liked_saved() { [ "$(saved '.liked[0].name')" = "First Song" ]; }
wait_for "the like was not saved" liked_saved
key f
wait_for "f did not unlike the song" is .liked 0
key f
wait_for "f did not like the song again" is .liked 1

# 排到下一首：队列是空的时候就是第一首
key j a
wait_for "a did not queue the song" is .queue 1
key s
playlist_saved() { [ "$(saved '.saved[0].name')" = "Test Chart" ]; }
wait_for "s did not save the playlist" playlist_saved

# 放第一首；再把第四首排到它后面
key g enter
wait_for "the song never started" is .state playing
call select '{"index":4}' >/dev/null
key a
wait_for "a did not add to the queue" is .queue 8
key t
wait_for "t did not show the queue" viewing '.path[1]' Queue
[ "$(view '.items[1].label')" = "Third Song" ] || fail "the queued song is not next: $(view '.items[1].label')"
[ "$(view .selected)" = 1 ] || fail "the queue should open at the song that is playing"
# 从队列里删掉它
call select '{"index":2}' >/dev/null
key d
wait_for "d did not remove from the queue" is .queue 7
[ "$(view '.items[1].label')" = "Second Song" ] || fail "the wrong song was removed"

# 播放模式转一圈
[ "$(st .mode)" = order ] || fail "the default mode should be order"
[ "$(call mode | jq -r .mode)" = loop ] || fail "mode after order should be loop"
[ "$(call mode | jq -r .mode)" = one ] || fail "mode after loop should be one"
# 单曲循环：放完还是这一首，而且是重新取了地址再放的
before=$(requests player/url)
again() { [ "$(requests player/url)" -gt "$before" ] && [ "$(st .track.name)" = "First Song" ] && [ "$(st .state)" = playing ]; }
wait_for "repeat one did not replay the song" again
# 单曲循环时按下一首还是要换歌
key "]"
wait_for "next should still change the song in repeat one" is .track.name "Second Song"
[ "$(call mode | jq -r .mode)" = shuffle ] || fail "mode after one should be shuffle"
key "]"
shuffled() { [ "$(st .track.name)" != "Second Song" ] && [ "$(st .state)" = playing ]; }
wait_for "shuffle did not pick another song" shuffled
[ "$(call mode | jq -r .mode)" = order ] || fail "mode after shuffle should be order"
[ "$(call mode | jq -r .mode)" = loop ] || fail "mode should be loop again"
# 列表循环：最后一首放完回到第一首
call select '{"index":7}' >/dev/null
key enter
wait_for "the last song never started" is .index 7
wait_for "repeat all did not wrap to the first song" is .index 1

# 音量（一直很小，听不见）
key =
wait_for "= did not raise the volume" is .volume 0.05
key -
wait_for "- did not lower the volume" is .volume 0
key -
[ "$(st .volume)" = 0 ] || fail "the volume went below zero"
[ "$(call volume '{"value":500}' | jq -r .volume)" = 1 ] || fail "the volume should stop at 100"
call volume '{"value":0}' >/dev/null

# 最近播放
call stop >/dev/null
key esc esc esc
call select '{"index":6}' >/dev/null
key enter
wait_for "recently played is empty" viewing '.items | length > 2' true
key esc

# 插件重启后：收藏、模式、队列、存的歌单都还在
mode_saved() { [ "$(saved .mode)" = loop ] && [ "$(saved '.queue | length')" = 7 ]; }
wait_for "the state was not saved" mode_saved
rex api call server.plugin_restart '{"name":"rexmusic"}' >/dev/null
can_open() { PLAYER=$(new_tab '{"flavor":"felix.rexmusic.player","options":{}}' 2>/dev/null); [ -n "$PLAYER" ]; }
wait_for "the plugin did not come back" can_open
size "$PLAYER"
wait_for "the new player never drew" shows RexMusic
[ "$(st .liked)" = 1 ] || fail "likes were lost"
[ "$(st .mode)" = loop ] || fail "the mode was lost"
[ "$(st .queue)" = 7 ] || fail "the queue was lost"
[ "$(st .volume)" = 0 ] || fail "the volume was lost"
call select '{"index":8}' >/dev/null
key enter
wait_for "saved playlists were lost" viewing '.items[0].label' "Test Chart"
# 空格接着放上次那首
key space
wait_for "space did not play from the saved queue" is .state playing
call stop >/dev/null
ALLOW="context canceled"
pass
