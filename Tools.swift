// Tools.swift — 合盖不休眠 / 清洁屏幕 / 清洁键盘
import AppKit
import SwiftUI
import IOKit
import CoreGraphics
import ApplicationServices

// MARK: - 合盖不休眠
// AtomMon 自带特权助手（com.kwartje.atommon.helper，helper/ 目录源码 + install.sh 安装），
// 不依赖任何第三方助手。租约协议：写 armed 租约 + 每 2s 续约（expiry=now+10），
// helper 置 pmset disablesleep=1；停止续约/armed=false/进程死亡 → ≤11s 内自动恢复可休眠。
// 电池 <20% 且未接电源时 helper 强制释放（安全底线在 root 侧）。

final class ClamshellControl {
    private let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AtomMon", isDirectory: true)
    private var leaseURL: URL { dir.appendingPathComponent("lease.json") }
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "atommon.clamshell")

    var helperInstalled: Bool {
        FileManager.default.fileExists(atPath: "/usr/local/libexec/atommon/atommon-helper")
    }

    /// 助手 VERSION（helper 源码 sha）必须与 App 内嵌一致，防止半升级状态
    var helperVersionOK: Bool {
        guard let v = try? String(contentsOfFile: "/usr/local/libexec/atommon/VERSION", encoding: .utf8) else { return false }
        return v.trimmingCharacters(in: .whitespacesAndNewlines) == HelperVersion.sha
    }

    static var sleepDisabled: Bool {
        let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard e != 0 else { return false }
        defer { IOObjectRelease(e) }
        guard let cf = IORegistryEntryCreateCFProperty(e, "SleepDisabled" as CFString, kCFAllocatorDefault, 0) else {
            return false
        }
        return (cf.takeRetainedValue() as? NSNumber)?.boolValue ?? false
    }

    private func write(armed: Bool) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "v": 1,
            "armed": armed,
            "expiry": Date().timeIntervalSince1970 + 10,
            "pid": Int(getpid()),
            "buildSha": HelperVersion.sha,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else { return }
        try? data.write(to: leaseURL, options: .atomic)
    }

    // 异步 arming：helper 空闲轮询 5s，按 0.3s 步长轮询实测状态到 9s 截止，失败即撤租约
    func arm(completion: @escaping (Bool) -> Void) {
        queue.async {
            self.write(armed: true)
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 2, repeating: 2)
            t.setEventHandler { self.write(armed: true) }
            t.resume()
            self.timer = t
            let deadline = Date().addingTimeInterval(9)
            var ok = false
            while Date() < deadline {
                if Self.sleepDisabled { ok = true; break }
                Thread.sleep(forTimeInterval: 0.3)
            }
            if !ok {
                self.timer?.cancel()
                self.timer = nil
                self.write(armed: false)
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    func disarm() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.write(armed: false)
        }
    }
}

// MARK: - 清洁屏幕覆盖层

struct CleanOverlayView: View {
    var isMain: Bool
    var done: () -> Void
    var body: some View {
        ZStack {
            Color.black
            if isMain {
                VStack(spacing: 14) {
                    Text("提示")
                        .font(.system(size: 12)).foregroundColor(.white)
                    Text("如果 \"结束清理\" 按钮无法点击，请使用以下快捷键退出清洁模式：")
                        .font(.system(size: 12)).foregroundColor(.white)
                    Text("Cmd + W")
                        .font(.system(size: 13)).foregroundColor(.white)
                    VStack(spacing: 4) {
                        Text("如果已开启键盘清洁，请使用：")
                            .font(.system(size: 12)).foregroundColor(.white)
                        Text("Cmd + ⌥ + ⌃ + ⇧ + Return")
                            .font(.system(size: 12)).foregroundColor(.white)
                    }
                    Button(action: done) {
                        Text("结束清理")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.horizontal, 14).padding(.vertical, 4)
                            .background(Color.white.opacity(0.22))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
                .multilineTextAlignment(.center)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 三合一工具状态

final class ToolState: ObservableObject {
    @Published var clamshell = false
    @Published var clamBusy = false
    @Published var screen = false
    @Published var keyboard = false
    @Published var lastError: String?

    private let clam = ClamshellControl()
    private var overlayWindows: [NSWindow] = []
    private var screenKeyMonitor: Any?
    fileprivate var eventTap: CFMachPort?
    private var runLoopSrc: CFRunLoopSource?

    // MARK: 合盖不休眠

    func toggleClamshell() {
        lastError = nil
        if clamshell {
            clam.disarm()
            clamshell = false
            return
        }
        guard !clamBusy else { return }
        guard clam.helperInstalled, clam.helperVersionOK else {
            offerHelperInstall(reinstall: clam.helperInstalled)
            return
        }
        clamBusy = true
        clam.arm { [weak self] ok in
            guard let self = self else { return }
            self.clamBusy = false
            if ok {
                self.clamshell = true
            } else {
                self.lastError = "启用失败：助手未响应，或电池电量低于保护阈值"
            }
        }
    }

    /// 引导安装特权助手：弹窗说明用途 → 用户确认后打开终端执行安装器。
    /// sudo 密码由用户本人在终端输入，App 不经手任何凭据；安装器自带确认/预检/回滚。
    private func offerHelperInstall(reinstall: Bool) {
        guard let helperDir = Bundle.main.resourceURL?.appendingPathComponent("helper"),
              FileManager.default.fileExists(atPath: helperDir.appendingPathComponent("install.sh").path) else {
            lastError = "安装包内缺少助手组件（Resources/helper），请重新下载完整安装包"
            return
        }
        let alert = NSAlert()
        alert.messageText = reinstall ? "需要更新特权助手" : "需要安装特权助手"
        alert.informativeText = """
        「合盖不休眠」需要一个以 root 运行的小助手来修改系统休眠设置。

        • 点击「打开安装终端」后，请在终端里输入你的开机密码（sudo）并输入 yes 确认
        • 助手从随附源码现场编译，安装前会展示文件清单与校验值
        • 安全底线：AtomMon 退出或电量低于 20%（未接电源）时自动恢复合盖休眠
        • 随时可用助手目录里的 uninstall.sh 卸载
        """
        alert.addButton(withTitle: "打开安装终端")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let path = helperDir.path.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "cd '\(path)' && sudo ./install.sh"
        let script = """
        tell application "Terminal"
            activate
            do script "\(cmd)"
        end tell
        """
        var err: NSDictionary?
        if NSAppleScript(source: script)?.executeAndReturnError(&err) == nil {
            lastError = "无法打开终端：请手动在终端执行 sudo '\(helperDir.path)/install.sh'"
        } else {
            lastError = "已在终端启动安装器：输入密码并确认后，回到这里再点「合盖不休眠」"
        }
    }

    // MARK: 清洁屏幕

    func toggleScreen() {
        lastError = nil
        if screen { closeOverlays(); return }
        for sc in NSScreen.screens {
            let w = NSWindow(contentRect: sc.frame, styleMask: .borderless,
                             backing: .buffered, defer: false, screen: sc)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isOpaque = true
            w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.isReleasedWhenClosed = false
            let isMain = sc == NSScreen.main
            w.contentView = NSHostingView(rootView: CleanOverlayView(isMain: isMain) { [weak self] in
                self?.toggleScreen()
            })
            w.setFrame(sc.frame, display: true)
            w.makeKeyAndOrderFront(nil)
            overlayWindows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        // Cmd+W 退出清洁模式（覆盖层为 key window 时本地监听即可）
        screenKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 13, ev.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                self?.closeOverlays()
                return nil
            }
            return ev
        }
        screen = true
    }

    private func closeOverlays() {
        if let m = screenKeyMonitor { NSEvent.removeMonitor(m); screenKeyMonitor = nil }
        for w in overlayWindows { w.orderOut(nil) }
        overlayWindows.removeAll()
        screen = false
    }

    /// 键盘清洁吞键期间的逃生组合：Cmd+⌥+⌃+⇧+Return → 同时退出键盘清洁与屏幕清洁
    fileprivate func exitCleanAll() {
        stopTap()
        keyboard = false
        closeOverlays()
    }

    // MARK: 清洁键盘（CGEventTap 吞掉全部按键；鼠标不受影响）

    func toggleKeyboard() {
        lastError = nil
        if keyboard { stopTap(); keyboard = false; return }
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            lastError = "需要「辅助功能」权限：请在 系统设置 → 隐私与安全性 → 辅助功能 中允许 AtomMon，然后重试"
            return
        }
        // keyDown/keyUp/flagsChanged + NSSystemDefined(14, 音量/亮度等媒体键)
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << 14)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: keyboardTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            lastError = "无法创建键盘拦截（权限不足）"
            return
        }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSrc = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        keyboard = true
    }

    private func stopTap() {
        if let t = eventTap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = runLoopSrc { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        eventTap = nil
        runLoopSrc = nil
    }

    // MARK: 退出清理（撤租约、撤拦截、关覆盖层）

    func shutdown() {
        if clamshell || clamBusy {
            clam.disarm()
        }
        stopTap()
        closeOverlays()
    }
}

private let keyboardTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let ui = userInfo {
            let ts = Unmanaged<ToolState>.fromOpaque(ui).takeUnretainedValue()
            if let tap = ts.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        }
        return Unmanaged.passUnretained(event)
    }
    // 逃生组合 Cmd+⌥+⌃+⇧+Return：退出全部清洁模式（其余按键一律吞掉）
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 36 {
        let f = event.flags
        if f.contains(.maskCommand), f.contains(.maskAlternate),
           f.contains(.maskControl), f.contains(.maskShift),
           let ui = userInfo {
            let ts = Unmanaged<ToolState>.fromOpaque(ui).takeUnretainedValue()
            DispatchQueue.main.async { ts.exitCleanAll() }
        }
    }
    return nil   // 吞掉按键
}
