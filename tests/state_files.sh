#!/bin/sh
# 状态文件坏了或者被人改得乱七八糟：照样起来，用默认值，不崩。这个检查不放歌（默认音量不是 0）。
. "$(dirname "$0")/lib.sh"
SEED='this is {{ not json'
start_server
open_player
[ "$(st .state)" = idle ] || fail "the player did not start with a broken state file"
[ "$(st .queue)" = 0 ] || fail "the queue should be empty"
key f m
sleep 0.3

# 形状不对的内容
kill $SERVER; wait $SERVER 2>/dev/null
rm -rf "$TMP/state" "$TMP/config" "$TMP/s.sock"
echo '{"queue":"x","liked":[1,2,{"id":5},{"id":"9","name":"Kept"}],"index":"a","volume":"loud","mode":7,"saved":[3,{"id":"1","name":"Mine"}],"history":{"a":1}}' >"$DATA/state.json"
start_server
open_player
[ "$(st .liked)" = 1 ] || fail "only the well-formed liked song should be kept, got $(st .liked)"
[ "$(st .mode)" = order ] || fail "a bad mode should fall back to order"
[ "$(st .volume)" = 0.8 ] || fail "a bad volume should fall back to the default"
call select '{"index":5}' >/dev/null
key enter
wait_for "the kept liked song is not listed" shows "Kept"
key esc
call select '{"index":8}' >/dev/null
key enter
wait_for "the kept saved playlist is not listed" shows "Mine"
pass
