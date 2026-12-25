#!/bin/bash
# AtomMon 特权助手卸载器。用法：sudo ./uninstall.sh
set -euo pipefail
LABEL="com.kwartje.atommon.helper"
[ "$(id -u)" = 0 ] || { echo "请用 sudo 运行"; exit 1; }
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL.plist"
rm -rf /usr/local/libexec/atommon
# 恢复默认：允许休眠
/usr/bin/pmset -a disablesleep 0 || true
sleep 1
if launchctl print "system/$LABEL" >/dev/null 2>&1; then
  echo "!! 服务仍存在"; launchctl print "system/$LABEL"; exit 1
fi
sd="$(pmset -g | awk '/SleepDisabled/ {print $2}')"
echo "卸载完成：无服务、无文件，SleepDisabled=${sd:-0}"
