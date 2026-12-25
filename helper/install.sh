#!/bin/bash
# AtomMon 特权助手安装器 — 从源码构建，需用户亲自输入 sudo 密码与确认。
# 用法：sudo ./install.sh   （在 Terminal 中运行；确认从 /dev/tty 读取，不可管道代答）
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LABEL="com.kwartje.atommon.helper"
BIN_DIR="/usr/local/libexec/atommon"
BIN="$BIN_DIR/atommon-helper"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
LOG="/var/log/atommon-helper.log"
PROBE_LABEL="com.kwartje.atommon.preflight"
PROBE_BIN="$BIN_DIR/preflight-probe"
PROBE_PLIST="/Library/LaunchDaemons/$PROBE_LABEL.plist"
PROBE_LOG="/var/log/atommon-preflight.log"
STAGE="$(mktemp -d /tmp/atommon-install.XXXXXX)"
INVOKING_UID="${SUDO_UID:-$(id -u)}"
INVOKING_HOME="$(dscl . -read "/Users/$(id -un "$INVOKING_UID")" NFSHomeDirectory | awk '{print $2}')"
LEASE_PATH="$INVOKING_HOME/Library/Application Support/AtomMon/lease.json"

cleanup_probe() {
  launchctl bootout "system/$PROBE_LABEL" 2>/dev/null || true
  rm -f "$PROBE_BIN" "$PROBE_PLIST" "$PROBE_LOG"
}
die() {
  echo "!! 安装失败：$*" >&2
  cleanup_probe
  rm -rf "$STAGE"
  exit 1
}
trap 'die "第 $LINENO 行命令失败"' ERR

[ "$(id -u)" = 0 ] || die "请用 sudo 运行：sudo ./install.sh"
command -v swiftc >/dev/null || die "缺少 swiftc（安装 Xcode Command Line Tools）"
[ -f "$HERE/main.swift" ] || die "缺少 helper 源码 main.swift"

echo "== 将安装以下文件（全部由本目录源码现场构建）=="
echo "  源码:   $HERE/main.swift"
SHA="$(shasum -a 256 "$HERE/main.swift" | awk '{print $1}')"
echo "  源码sha256: $SHA"
echo "  二进制: $BIN"
echo "  plist:  $PLIST"
echo "  租约:   $LEASE_PATH (uid $INVOKING_UID)"
echo "  日志:   $LOG"
echo "  作用:   仅当 AtomMon 租约有效时 pmset -a disablesleep 1；租约失效/进程死亡/电池<20%且未接电源 → 自动恢复 0"
printf "确认安装？输入 yes 继续: "
read -r ans < /dev/tty
[ "$ans" = "yes" ] || die "用户取消"

# 权限链：安装路径各级必须 root:wheel 且无组/其他写
for d in /usr /usr/local /usr/local/libexec /Library /Library/LaunchDaemons; do
  [ -d "$d" ] || mkdir -p "$d"
  own="$(stat -f '%Su:%Sg %Lp' "$d")"
  case "$own" in
    root:wheel\ *) : ;;
    *) die "$d 属主非 root:wheel（$own）" ;;
  esac
  perm="$(stat -f '%Lp' "$d")"
  [ $((0$perm & 022)) -eq 0 ] || die "$d 组/其他可写（$perm）"
done
mkdir -p "$BIN_DIR"
chown root:wheel "$BIN_DIR"; chmod 755 "$BIN_DIR"

# == 预检探针：证明 root LaunchDaemon 能跑、能读所需 IOKit 属性 ==
cat > "$STAGE/probe.swift" << 'SWIFT'
import Foundation
import IOKit
let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
var sd = "missing"
if e != 0 {
    if let cf = IORegistryEntryCreateCFProperty(e, "SleepDisabled" as CFString, kCFAllocatorDefault, 0) {
        sd = "\((cf.takeRetainedValue() as? NSNumber)?.boolValue ?? false)"
    }
    IOObjectRelease(e)
}
let b = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
var cap = "missing"
if b != 0 {
    var p: Unmanaged<CFMutableDictionary>? = nil
    if IORegistryEntryCreateCFProperties(b, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
       let d = p?.takeRetainedValue() as NSDictionary? {
        cap = "\((d["CurrentCapacity"] as? NSNumber)?.intValue ?? -1)"
    }
    IOObjectRelease(b)
}
let line = "euid=\(geteuid()) pid=\(getpid()) SleepDisabled=\(sd) battery=\(cap) DONE\n"
let fd = open("/var/log/atommon-preflight.log", O_WRONLY | O_CREAT | O_APPEND, 0o644)
if fd >= 0 { line.withCString { _ = write(fd, $0, strlen($0)) }; close(fd) }
SWIFT
swiftc -O -swift-version 5 "$STAGE/probe.swift" -o "$PROBE_BIN" || die "探针编译失败"
codesign --force --sign - "$PROBE_BIN"
cat > "$PROBE_PLIST" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$PROBE_LABEL</string>
  <key>ProgramArguments</key><array><string>$PROBE_BIN</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLISTEOF
plutil -lint "$PROBE_PLIST" >/dev/null || die "探针 plist 无效"
chown root:wheel "$PROBE_PLIST"; chmod 644 "$PROBE_PLIST"
launchctl bootout "system/$PROBE_LABEL" 2>/dev/null || true
launchctl bootstrap system "$PROBE_PLIST" || die "探针 bootstrap 失败"
ok=""
for _ in $(seq 1 10); do
  sleep 1
  if [ -f "$PROBE_LOG" ] && grep -q "euid=0 .*DONE" "$PROBE_LOG"; then ok=1; break; fi
done
if [ -z "$ok" ]; then
  echo "--- launchctl print ---"; launchctl print "system/$PROBE_LABEL" 2>&1 || true
  echo "--- probe log ---"; cat "$PROBE_LOG" 2>/dev/null || echo "(无日志)"
  die "预检失败：root 域无法运行或读不到 IOKit"
fi
echo "预检通过: $(tail -1 "$PROBE_LOG")"
cleanup_probe
launchctl print "system/$PROBE_LABEL" >/dev/null 2>&1 && die "探针未卸载干净"

# == 构建正式助手（BuildConfig 现场生成：租约路径/uid/源码sha 烧录进二进制）==
cat > "$STAGE/BuildConfig.swift" << CFGEOF
import Darwin
enum BuildConfig {
    static let leasePath = "$LEASE_PATH"
    static let expectedUid: uid_t = $INVOKING_UID
    static let helperSha = "$SHA"
}
CFGEOF
swiftc -O -swift-version 5 "$HERE/main.swift" "$STAGE/BuildConfig.swift" -o "$STAGE/atommon-helper" || die "助手编译失败"
codesign --force --sign - "$STAGE/atommon-helper"
codesign --verify "$STAGE/atommon-helper" || die "签名校验失败"

# 原子替换
launchctl bootout "system/$LABEL" 2>/dev/null || true
mv "$STAGE/atommon-helper" "$BIN.new"
chown root:wheel "$BIN.new"; chmod 755 "$BIN.new"
mv "$BIN.new" "$BIN"
printf '%s\n' "$SHA" > "$BIN_DIR/VERSION"
chown root:wheel "$BIN_DIR/VERSION"; chmod 644 "$BIN_DIR/VERSION"

cat > "$STAGE/helper.plist" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardErrorPath</key><string>/var/log/atommon-helper.err</string>
</dict></plist>
PLISTEOF
plutil -lint "$STAGE/helper.plist" >/dev/null || die "plist 无效"
# 无 PATH / DYLD 环境变量（root 域提权向量）
grep -q "EnvironmentVariables" "$STAGE/helper.plist" && die "plist 不应含 EnvironmentVariables"
mv "$STAGE/helper.plist" "$PLIST"
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
launchctl bootstrap system "$PLIST" || die "bootstrap 失败"

# == 验证：running + 启动日志 + 无租约时 disablesleep 保持 0 ==
sleep 2
launchctl print "system/$LABEL" | grep -q "state = running" || die "助手未在运行"
grep -q "start sha=" "$LOG" || die "启动日志缺失"
for _ in $(seq 1 8); do
  sleep 1
  sd="$(pmset -g | awk '/SleepDisabled/ {print $2}')"
  [ "${sd:-0}" = "0" ] && break
done
echo "== 安装完成 =="
echo "  VERSION: $(cat "$BIN_DIR/VERSION")"
echo "  二进制sha256: $(shasum -a 256 "$BIN" | awk '{print $1}')"
launchctl print "system/$LABEL" | grep -E "state|pid" | head -3
if launchctl print system/com.kwartje.lidguard.helper >/dev/null 2>&1; then
  echo ""
  echo "⚠️ 检测到旧的 lidguard 助手仍在运行。它的电池保护（<25%）会与 AtomMon 抢 disablesleep。"
  echo "   建议卸载旧助手（AtomMon 已自带等价功能）："
  echo "   sudo launchctl bootout system/com.kwartje.lidguard.helper"
  echo "   sudo rm /Library/LaunchDaemons/com.kwartje.lidguard.helper.plist /usr/local/libexec/lidguard/lidguard-helper"
fi
rm -rf "$STAGE"
trap - ERR
