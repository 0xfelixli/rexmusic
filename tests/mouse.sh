#!/bin/sh
# 鼠标：点一下选中，再点一下打开或播放；滚轮移动；点进度条跳到那里；点「现在这首」那行暂停、继续。
TONE_SECONDS=30
export TONE_SECONDS
. "$(dirname "$0")/lib.sh"
start_server
open_player 100 30
# mouse 按钮 列 行：列和行按屏幕上数，从 1 开始（接口里是从 0 开始的）
mouse() { rex api call block.event "{\"session_id\":\"$SID\",\"block_id\":\"$PLAYER\",\"event\":{\"type\":\"mouse\",\"payload\":{\"action\":\"press\",\"button\":\"$1\",\"x\":$(($2 - 1)),\"y\":$(($3 - 1))}}}" >/dev/null; }

# wheel 方向 列 行：1 往下滚，-1 往上滚
wheel() { rex api call block.event "{\"session_id\":\"$SID\",\"block_id\":\"$PLAYER\",\"event\":{\"type\":\"wheel\",\"payload\":{\"delta_y\":$1,\"x\":$(($2 - 1)),\"y\":$(($3 - 1))}}}" >/dev/null; }

# 第 3 行是第一项，第 4 行是第二项
mouse left 10 4
wait_for "a click did not select the item" viewing .selected 2
mouse left 10 3
wait_for "a click did not select the first item" viewing .selected 1
mouse left 10 3
wait_for "a second click did not open the menu" viewing '.path[1]' Charts
wait_for "the charts never loaded" viewing '.items | length' 4
mouse left 10 3
wait_for "a second click did not open the playlist" viewing .kind tracks
wait_for "the playlist never loaded" viewing '.items | length' 7

wheel 1 10 5
wait_for "the wheel did not move down" viewing .selected 2
wheel -1 10 5
wait_for "the wheel did not move up" viewing .selected 1
# 点空白处不出错
mouse left 10 20
mouse left 99 1

mouse left 10 3
wait_for "a click on the selected song did not play it" is .state playing
# 进度条在倒数第二行：点中间，跳到一半左右
mouse left 45 29
half() { [ "$(st '.pos > 10 and .pos < 22')" = true ]; }
wait_for "a click on the progress bar did not seek" half
# 「现在这首」在倒数第三行
mouse left 10 28
wait_for "a click on the song line did not pause" is .state paused
mouse left 10 28
wait_for "a click on the song line did not resume" is .state playing
call stop >/dev/null
pass
