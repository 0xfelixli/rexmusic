#!/bin/sh
# 跑 tests/ 下的所有检查。每个检查起自己的隔离 Rex server 和假音乐服务，不碰正在用的，不联网，不出声。
# 用法：./test.sh          全部
#       ./test.sh core     只跑 tests/core.sh
cd "$(dirname "$0")" || exit 1
failed=0
for t in tests/${1:-*}.sh; do
  [ "$(basename "$t")" = lib.sh ] && continue
  sh "$t" >"/tmp/rexmusic.$$.out" 2>&1 && tail -1 "/tmp/rexmusic.$$.out" || { failed=1; cat "/tmp/rexmusic.$$.out"; echo "FAILED $(basename "$t")"; }
done
rm -f "/tmp/rexmusic.$$.out"
[ $failed = 0 ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
