#!/bin/sh
# 对着真的音乐服务查一遍（要联网，所以不在 ./test.sh 里）：排行榜能取到，第一首能放的歌真的放起来、进度在走、有歌词。
# 音量是 0，不出声。顺带查插件自己把播放进程编出来。用法：sh tests/manual/live.sh
LIVE=1
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$(dirname "$0")/../lib.sh"
start_server
open_player 110 32

key g enter
loaded() { [ "$(view '.items | length')" -ge 4 ]; }
wait_for "the charts never loaded" loaded
echo "charts: $(view '[.items[0:4][].label] | join(", ")')"
call select '{"index":4}' >/dev/null
key enter
wait_for "the chart never opened" viewing .kind tracks
wait_for "the chart never finished loading" viewing .loading false
echo "songs in the chart: $(view '.items | length')"

key enter
# 第一次要编播放进程，多等一会儿
playing() { [ "$(st .state)" = playing ] && [ "$(st '.pos > 1')" = true ]; }
n=0; until playing; do n=$((n + 1)); [ $n -gt 90 ] && fail "nothing played"; sleep 0.5; done
echo "playing: $(st '.track.name + " - " + .track.artists')  at $(st .pos)s of $(st .dur)s"
ls "$DATA/bin" | grep -q engine- || fail "the plugin did not build the engine"
wait_for "the cover never arrived" is .cover true
key n
sleep 1
screen
# 真的封面不会只有一两种颜色
colours=$(rex capture -s "$SID" -b "$PLAYER" --format=vt | grep -o '38;2;[0-9]*;[0-9]*;[0-9]*' | sort -u | wc -l | tr -d ' ')
echo "colours in the cover: $colours"
[ "$colours" -gt 20 ] || fail "the cover looks empty"
key n
key "]"
moved() { [ "$(st .index)" != 1 ] && playing; }
n=0; until moved; do n=$((n + 1)); [ $n -gt 60 ] && fail "next did nothing"; sleep 0.5; done
echo "next: $(st '.track.name')"

call search '{"text":"周杰伦"}' >/dev/null
wait_for "search never answered" viewing .loading false
echo "search results: $(view '.items | length'), first: $(view '.items[0].label')"
call stop >/dev/null
pass
