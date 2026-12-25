# AtomMon 特权助手 — 交付与自审

AtomMon 自带 root 助手，**不依赖 lidguard 或任何第三方组件**。功能：合盖不休眠（租约有效时 `pmset -a disablesleep 1`，失效自动恢复 0）。

## 文件与哈希（2026-12-12）

| 文件 | sha256 |
|---|---|
| main.swift | 279737eca1ed67fe070fffb6385fbee15146c5a20014c2a9b378af7ae2bb6d5d |
| install.sh | 9d38ff2e954369305bfd5b946b198c480c398d499be0f8df7a5652a0ed60c9e3 |
| uninstall.sh | 2d8efe4eb71dddc5da69906d3dba757a1acec290981ee8bb811e56bcfd73a469 |

收到后先核对：`shasum -a 256 main.swift install.sh uninstall.sh`

## 安装（你亲自执行，密码与确认都在你手里）

```
cd <解压目录>
sudo ./install.sh
```

安装器行为：显示将安装的文件与源码哈希 → 等你从 /dev/tty 输入 yes → 权限链检查 → root 域预检探针（跑完即删）→ **从 main.swift 现场编译**（swiftc，租约路径/你的 uid/源码 sha 烧录进二进制）→ ad-hoc 签名 → 原子替换到 /usr/local/libexec/atommon/ → bootstrap → 验证 running + 无租约时 SleepDisabled=0。任何一步失败即回滚探针并退出。

卸载：`sudo ./uninstall.sh`（bootout + 删文件 + disablesleep 恢复 0 + 验证服务不存在）。

## 逐行自审（main.swift 副作用清单）

| 位置 | 行为 | 说明 |
|---|---|---|
| logFD | open /var/log/atommon-helper.log（先 realpath /var） | O_NOFOLLOW_ANY + S_IFREG + uid0 校验；非普通文件/FIFO 拒开；失败丢日志不阻塞 |
| sleepDisabled() | IORegistryEntryCreateCFProperty(IOPMrootDomain, SleepDisabled) | 只读，无需特权 |
| batteryState() | AppleSmartBattery CurrentCapacity / ExternalConnected | 只读 |
| leaseValid() | lstat + open(O_RDONLY\|O_NOFOLLOW_ANY) + fstat | 常规文件、uid=你的uid、无组/其他写；JSON v=1、armed=true、buildSha=烧录sha、pid 存活（kill 0）、expiry 墙钟且钳制 min(expiry, now+120) |
| applySleepDisabled() | Process 执行 /usr/bin/pmset -a disablesleep 0/1 | 固定绝对路径+字面参数，无 shell；捕获 rc/stderr；写后回读，失败重试一次 |
| 主循环 | 每 1s 一拍；启动立即对账 | 无租约/过期/进程死/校验失败/电池<20%且未接电源 → 恢复 0；崩溃残留开机即清 |

无网络访问、无其他文件写入、无 shell、无环境变量依赖（plist 无 EnvironmentVariables/PATH/DYLD）。plist：RunAtLoad+KeepAlive+ThrottleInterval 10，ProgramArguments 单一绝对路径。

## 安全边界（root 侧独立于 App）

- 电池 <20% 且未接电源：无条件恢复可休眠，租约说了不算
- AtomMon 退出/被 kill -9：租约 10s 过期 + 1s 轮询，实测上界 ≈11s 恢复
- 时钟回拨/伪造超长租约：钳制 now+120，最坏暴露 120s
- 版本耦合：App 内嵌 helper 源码 sha，与安装的 VERSION 不一致时 App 拒绝启用（只改 App 不触发重装）

## 验收（安装后）

```
./verify.sh          # 自动：arm→SleepDisabled=1→disarm→0→kill -9→限时恢复
```

或手动：AtomMon 面板点「合盖不休眠」→ `pmset -g | grep SleepDisabled` 应为 1；再点关闭 → 数秒内回 0。

## 与旧 lidguard 的冲突（重要）

旧 lidguard 助手若仍在运行，其电池保护阈值 25% 会在电量低于 25% 时把 SleepDisabled 强制打回 0，与 AtomMon 助手（底线 20%）打架。**安装本助手后请卸载旧的**：

```
sudo launchctl bootout system/com.kwartje.lidguard.helper
sudo rm /Library/LaunchDaemons/com.kwartje.lidguard.helper.plist
sudo rm -rf /usr/local/libexec/lidguard
```

（lidguard 的 GUI App 若还在用会失去合盖功能——AtomMon 已完整替代。）
