// HelperSetup.swift — 特权助手 / 命令行工具 状态监测与安装引导
import AppKit
import SwiftUI
import Combine

/// 实时监测「特权助手」与「Xcode 命令行工具」的安装状态（1s 轮询，文件系统为准）
final class HelperSetup: ObservableObject {
    // 特权助手
    @Published var helperInstalled = false
    @Published var helperVersionOK = false
    @Published var helperRunning = false      // launchd system 域服务是否在跑
    @Published var helperVersion = ""         // 已装 VERSION 内容（sha 前缀）
    @Published var sleepDisabled = false      // 当前 SleepDisabled 状态
    // Xcode 命令行工具
    @Published var cltInstalled = false
    @Published var cltDeveloperDir = ""       // 当前 xcode-select -p
    @Published var swiftcPath = ""

    private var timer: Timer?
    private let queue = DispatchQueue(label: "atommon.helpersetup", qos: .utility)

    init() { refresh(); start() }
    deinit { timer?.invalidate() }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        queue.async { [weak self] in
            let installed = FileManager.default.fileExists(atPath: "/usr/local/libexec/atommon/atommon-helper")
            var ver = ""
            if let s = try? String(contentsOfFile: "/usr/local/libexec/atommon/VERSION", encoding: .utf8) {
                ver = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let vok = installed && !ver.isEmpty && ver == HelperVersion.sha
            let running = Self.launchctlHas(service: "com.kwartje.atommon.helper")
            let sd = ClamshellControl.sleepDisabled
            let clt = Self.cltPresent()
            let dev = Self.xcodeSelectPath()
            let swiftc = Self.which("swiftc")

            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.helperInstalled != installed { self.helperInstalled = installed }
                if self.helperVersionOK != vok { self.helperVersionOK = vok }
                if self.helperRunning != running { self.helperRunning = running }
                let shortVer = String(ver.prefix(12))
                if self.helperVersion != shortVer { self.helperVersion = shortVer }
                if self.sleepDisabled != sd { self.sleepDisabled = sd }
                if self.cltInstalled != clt { self.cltInstalled = clt }
                if self.cltDeveloperDir != dev { self.cltDeveloperDir = dev }
                let sw = swiftc ?? ""
                if self.swiftcPath != sw { self.swiftcPath = sw }
            }
        }
    }

    /// `launchctl print system/<label>` 是否成功（服务已注册/在跑）
    static func launchctlHas(service: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["print", "system/\(service)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 是否已安装命令行工具（swiftc 可用）
    static func cltPresent() -> Bool {
        if which("swiftc") != nil { return true }
        return FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/swiftc")
    }

    static func xcodeSelectPath() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return "" }
        p.waitUntilExit()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func which(_ name: String) -> String? {
        for dir in ["/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"] {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    // MARK: 动作

    /// 打开终端并执行安装脚本（sudo 密码由用户本人输入，App 不经手凭据）
    func runInstall(reinstall: Bool = false) {
        runScript("install.sh", reinstall: reinstall)
    }

    /// 打开终端并执行卸载脚本
    func runUninstall() {
        runScript("uninstall.sh", reinstall: false)
    }

    private func runScript(_ name: String, reinstall: Bool) {
        guard let helperDir = Bundle.main.resourceURL?.appendingPathComponent("helper"),
              FileManager.default.fileExists(atPath: helperDir.appendingPathComponent(name).path) else {
            return
        }
        let path = helperDir.path.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "cd '\(path)' && sudo ./\(name)"
        let script = """
        tell application "Terminal"
            activate
            do script "\(cmd)"
        end tell
        """
        var err: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&err)
    }

    /// 打开终端执行 xcode-select --install
    func runCLTInstall() {
        let script = """
        tell application "Terminal"
            activate
            do script "xcode-select --install"
        end tell
        """
        var err: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&err)
    }

    /// 点击按钮：已装则询问；没装则弹说明
    func offerHelperInstallIfNeeded() -> Bool {
        if helperInstalled && helperVersionOK { return false }
        let reinstall = helperInstalled && !helperVersionOK
        guard let helperDir = Bundle.main.resourceURL?.appendingPathComponent("helper"),
              FileManager.default.fileExists(atPath: helperDir.appendingPathComponent("install.sh").path) else {
            return false
        }
        let alert = NSAlert()
        alert.messageText = reinstall ? "需要更新特权助手" : "需要安装特权助手"
        alert.informativeText = """
        「合盖不休眠」需要一个以 root 运行的小助手来修改系统休眠设置。

        • 点击「打开安装终端」后，请输入开机密码（sudo）并输入 yes 确认
        • 助手从随附源码现场编译，安装前会展示文件清单与校验值
        • 安全底线：AtomMon 退出或电量低于 20%（未接电源）时自动恢复合盖休眠
        • 随时可用下方「卸载特权助手」或 uninstall.sh 卸载
        """
        alert.addButton(withTitle: "打开安装终端")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return true }
        runInstall(reinstall: reinstall)
        return true
    }
}
