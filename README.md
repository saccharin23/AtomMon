# AtomMon

> macOS 菜单栏硬件监控 + 合盖不休眠工具  
> 大学生 Vibe Coding 创意征集参评作品

## 一分钟了解

AtomMon 常驻 macOS 菜单栏，实时显示整机功耗（`⚛ 18W`），点开面板能看到 **CPU 每核使用率/频率、内存五段占用、GPU 使用率/显存/功率、磁盘读写、网络速率与 IP、CPU/GPU 温度、风扇转速、瞬时与累计能耗**；还提供 **合盖不休眠**（自带 root 小助手，租约失效/电量<20% 自动恢复）和 **清洁屏幕 / 清洁键盘** 两个小工具。

全部用 Swift + SwiftUI 原生实现，**无第三方依赖、不联网**，app 体积约 2.5 MB。

## 在线演示（无需安装）

单文件 HTML 交互演示（模拟 4 种机型：MacBook Air 8 核无风扇 → Mac Studio 38 核 2 风扇）：
`docs/demo.html`（下载后双击用浏览器打开即可，零依赖）
或在线预览：https://htmlpreview.github.io/?https://github.com/saccharin23/AtomMon/main/docs/demo.html

## 功能截图

- 主窗口（双列自适应）：`docs/screenshots/main.png`
- 简洁面板：`docs/screenshots/compact.png`
- 设置弹层（含特权助手/Xcode 命令行工具实时状态）：`docs/screenshots/settings.png`

> 注：截图文件随仓库提供，位于 `docs/screenshots/`。

## 技术栈

| 项 | 内容 |
|---|---|
| 语言 | Swift 5，目标 macOS 12.0+，arm64 |
| 界面 | SwiftUI + AppKit（NSStatusItem / NSPopover / NSWindow / NSAlert） |
| 硬件数据 | IOReport（能耗/频率）、AppleSMC（温度/风扇/功率）、IOKit（电池/显存/磁盘）、getifaddrs（网络） |
| 特权助手 | 独立 Swift LaunchDaemon + 租约 JSON + `pmset`；电池 20% 硬底线 |
| 打包 | 手写 `build.sh` → .app → ad-hoc 签名 → UDZO DMG |

## 目录结构

```
atommon-src/
├── src/
│   ├── main.swift          入口（5 行）
│   ├── App.swift           UI：状态栏/主窗口/设置弹层/简洁面板
│   ├── Sensors.swift       全部硬件采样（SMC / IOReport / IOKit / 网络）
│   ├── Tools.swift         合盖不休眠 / 清洁屏幕 / 清洁键盘
│   └── HelperSetup.swift   特权助手 / Xcode CLT 状态监测与安装
├── helper/
│   ├── main.swift          root 助手源码
│   ├── install.sh          安装器（现场 swiftc 编译）
│   ├── uninstall.sh        卸载器
│   ├── verify.sh           验收脚本
│   └── AUDIT.md            安全自审清单
├── probe_layout/main.swift 布局沙盒（6–38 核 / 0–2 风扇模拟）
├── build.sh / run_build.sh 构建脚本
├── Info.plist
└── README.md
```

## 本地运行步骤（从源码）

前提：macOS 12+，已安装 Xcode 命令行工具（`xcode-select --install`）。

```bash
# 1) 编译
bash run_build.sh

# 2) 安装到 /Applications
cp -R build/AtomMon.app /Applications/AtomMon.app
open /Applications/AtomMon.app

# 3) 首次使用「合盖不休眠」时，按界面提示在终端执行（需输入开机密码）：
#    cd /Applications/AtomMon.app/Contents/Resources/helper && sudo ./install.sh
#    装完回到 AtomMon 再点「合盖不休眠」
```

也可以直接用交付的 `AtomMon-安装包.dmg`：挂载后把 `AtomMon.app` 拖进 Applications。

## 快捷键

- `⌃⌥X`：呼出简洁面板（状态栏图标被其他工具挤掉时的备用入口）

## 安全设计（要点）

- 特权助手用**租约**工作：App 每 2s 续约（expiry=now+10），退出/崩溃/电量<20%（未接电源）→ ≤11s 内自动恢复 `disablesleep 0`。
- `sudo` 密码**只由用户本人在终端输入**，App 不经手任何凭据。
- 助手无网络访问、无 shell、无环境变量依赖；安装器展示文件清单与 SHA 后才执行。
- 详见 `helper/AUDIT.md`。

## 作者 / 声明

本项目由一位非专业大学生由于 token 额度月末用不完，通过 AI 辅助开发（Vibe Coding）。
