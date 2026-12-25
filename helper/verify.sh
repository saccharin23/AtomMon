#!/bin/bash
# AtomMon 助手验收：arm → 1 → disarm → 0 → kill -9 → 限时恢复。无需 sudo。
set -uo pipefail
LEASE="$HOME/Library/Application Support/AtomMon/lease.json"
SHA="$(cat /usr/local/libexec/atommon/VERSION 2>/dev/null)" || { echo "FAIL: 助手未安装"; exit 1; }
PASS=*** FAIL=0
sd() { pmset -g | awk '/SleepDisabled/ {print $2}'; }
wait_state() { # $1=期望 $2=秒限
  for _ in $(seq 1 "$2"); do sleep 1; [ "$(sd)" = "$1" ] && return 0; done; return 1
}
write_lease() { # $1=armed
  mkdir -p "$(dirname "$LEASE")"
  printf '{"v":1,"armed":%s,"expiry":%s,"pid":%s,"buildSha":"%s"}\n' \
    "$1" "$(( $(date +%s) + 10 ))" "$$" "$SHA" > "$LEASE"
}
ck() { if [ "$1" = 0 ]; then PASS=*** echo "PASS: $2"; else FAIL=$((FAIL+1)); echo "FAIL: $2"; fi }

[ "$(sd)" = 0 ] || { echo "前置不满足：SleepDisabled 已为 1，先退出 AtomMon 等恢复"; exit 1; }

write_lease true
wait_state 1 8; ck $? "arm 后 SleepDisabled=1（8s 内）"
# 续约保活
( for _ in 1 2 3; do sleep 2; write_lease true; done ) &
RENEW=$!
sleep 7
[ "$(sd)" = 1 ]; ck $? "续约期间保持 1"
kill $RENEW 2>/dev/null
write_lease false
wait_state 0 5; ck $? "disarm 后恢复 0（5s 内）"

write_lease true
wait_state 1 8; ck $? "再次 arm=1"
# 模拟进程死亡：租约 pid 指向已退出的子进程
( sleep 30 ) & DEADPID=$!
printf '{"v":1,"armed":true,"expiry":%s,"pid":%s,"buildSha":"%s"}\n' "$(( $(date +%s) + 120 ))" "$DEADPID" "$SHA" > "$LEASE"
kill -9 $DEADPID; wait $DEADPID 2>/dev/null
wait_state 0 5; ck $? "租约进程死亡 → 立即释放（pid 校验）"

write_lease true
wait_state 1 8; ck $? "三次 arm=1"
rm -f "$LEASE"
wait_state 0 5; ck $? "删除租约 → 恢复 0（5s 内）"

echo "== $PASS PASS / $FAIL FAIL =="
[ "$FAIL" = 0 ]
