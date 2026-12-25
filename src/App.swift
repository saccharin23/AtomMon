// App.swift — AtomMon 界面与状态栏
import AppKit
import SwiftUI
import Carbon.HIToolbox
import Combine

// MARK: - 简洁面板显示项（在软件本体中自选）

enum CompactItem: String, CaseIterable, Identifiable {
    case cpu, cores, mem, gpu, temp, fan, power, energy, disk, netRate, netIP
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu:    return "CPU 使用率与频率"
        case .cores:  return "每核心明细"
        case .mem:    return "内存与交换"
        case .gpu:    return "GPU 使用率与频率"
        case .temp:   return "CPU / GPU 温度"
        case .fan:    return "风扇转速"
        case .power:  return "瞬时 / 输入功耗"
        case .energy: return "开机以来累计能耗"
        case .disk:   return "磁盘读写与容量"
        case .netRate: return "网络上传 / 下载速率"
        case .netIP:   return "网络 IP 与接口名"
        }
    }
    static let defaults: Set<CompactItem> = [.cpu, .mem, .gpu, .temp, .power, .energy, .netRate, .netIP]
}

final class Prefs: ObservableObject {
    @Published var enabled: Set<CompactItem> {
        didSet { UserDefaults.standard.set(enabled.map(\.rawValue), forKey: "compactItems") }
    }
    init() {
        if let arr = UserDefaults.standard.stringArray(forKey: "compactItems") {
            var set = Set(arr.compactMap(CompactItem.init(rawValue:)))
            // 迁移：v1.5 的合并网络项拆成速率 / IP 两个独立开关
            if arr.contains("net") {
                set.insert(.netRate); set.insert(.netIP)
            }
            if !UserDefaults.standard.bool(forKey: "compactNetMigrated") {
                set.insert(.netRate); set.insert(.netIP)
                UserDefaults.standard.set(true, forKey: "compactNetMigrated")
            }
            enabled = set
            // init 里 didSet 不触发，迁移结果必须显式落盘，否则重启后 net 丢失
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: "compactItems")
        } else {
            enabled = CompactItem.defaults
            UserDefaults.standard.set(true, forKey: "compactNetMigrated")
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: "compactItems")
        }
    }
    func toggle(_ item: CompactItem) {
        if enabled.contains(item) { enabled.remove(item) } else { enabled.insert(item) }
    }
}

// MARK: - 开机自启（LaunchAgent plist，状态以文件存在为准，可验证）

final class LoginItem: ObservableObject {
    @Published var enabled: Bool
    private let plistURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/com.kwartje.atommon.plist")

    init() {
        enabled = FileManager.default.fileExists(atPath: plistURL.path)
    }

    func set(_ on: Bool) {
        let fm = FileManager.default
        if on {
            let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/AtomMon").path
            let logDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AtomMon")
            try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
            let dict: [String: Any] = [
                "Label": "com.kwartje.atommon",
                "ProgramArguments": [exe],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
                "ProcessType": "Interactive",
                "StandardOutPath": logDir.appendingPathComponent("app.out").path,
                "StandardErrorPath": logDir.appendingPathComponent("app.err").path,
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
                try? data.write(to: plistURL, options: .atomic)
            }
        } else {
            try? fm.removeItem(at: plistURL)
        }
        enabled = fm.fileExists(atPath: plistURL.path)
    }
}

// MARK: - 小工具

func fmt(_ v: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", v) }
func ghz(_ mhz: Double) -> String { mhz >= 1000 ? fmt(mhz / 1000, 2) + " GHz" : fmt(mhz, 0) + " MHz" }
func bytesTotal(_ v: UInt64) -> String {
    let d = Double(v)
    if d >= 1e9 { return fmt(d / 1e9, 2) + " GB" }
    if d >= 1e6 { return fmt(d / 1e6, 1) + " MB" }
    if d >= 1e3 { return fmt(d / 1e3, 0) + " KB" }
    return fmt(d, 0) + " B"
}
func bps(_ v: Double) -> String {
    if v >= 1e9 { return fmt(v / 1e9, 2) + " GB/s" }
    if v >= 1e6 { return fmt(v / 1e6, 1) + " MB/s" }
    if v >= 1e3 { return fmt(v / 1e3, 0) + " KB/s" }
    return fmt(v, 0) + " B/s"
}


struct UsageBar: View {
    var value: Double   // 0...1
    var width: CGFloat = 90
    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3).fill(Color.gray.opacity(0.22))
            RoundedRectangle(cornerRadius: 3)
                .fill(value > 0.85 ? Color.orange : Color.accentColor)
                .frame(width: max(2, width * CGFloat(min(1, max(0, value)))))
        }
        .frame(width: width, height: 7)
    }
}

// MARK: - 简洁面板（状态栏弹出）

struct CompactView: View {
    @ObservedObject var sampler: Sampler
    @ObservedObject var prefs: Prefs
    @ObservedObject var tools: ToolState
    var openMain: () -> Void
    var quit: () -> Void

    var s: Snapshot { sampler.snap }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("⚛").font(.system(size: 15))
                Text("AtomMon").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(etaText).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Divider()
            if prefs.enabled.isEmpty {
                Text("未选择显示项 — 在主窗口中勾选")
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
            ForEach(CompactItem.allCases.filter { prefs.enabled.contains($0) }) { item in
                row(item)
            }
            Divider()
            HStack(spacing: 6) {
                toolButton("合盖不休眠", on: tools.clamshell, busy: tools.clamBusy) { tools.toggleClamshell() }
                toolButton("清洁屏幕", on: tools.screen, busy: false) { tools.toggleScreen() }
                toolButton("清洁键盘", on: tools.keyboard, busy: false) { tools.toggleKeyboard() }
            }
            if let err = tools.lastError {
                Text(err).font(.system(size: 9)).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("主窗口") { openMain() }
                Spacer()
                Button("退出") { quit() }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
        }
        .padding(12)
        .frame(width: 300)
    }

    var etaText: String {
        // 净充电且电量<80%：显示充至80%的自算时间（带秒）
        if let t = s.charge80Seconds, t.isFinite, t >= 0 {
            return "预计充至80%：" + fmtDuration(t)
        }
        // 电量≥80%净充电：系统自带充满估算（分钟粒度，不显示秒）；无效时回退自算
        if let m = s.sysChargeMin, m > 0 {
            let h = m / 60, mm = m % 60
            return h > 0 ? "预计充满：\(h)h·\(mm)min" : "预计充满：\(mm)min"
        }
        if let t = s.chargeEtaSeconds, t.isFinite, t >= 0 {
            return "预计充满：" + fmtDuration(t)
        }
        if s.batteryFull { return "电池已充满" }
        if let t = s.etaSeconds, t.isFinite, t >= 0 {
            return "预计可用：" + fmtDuration(t)
        }
        if s.onAC { return "电源供电" }   // 接电源但净功率≈0（优化充电暂停等）
        return "预计可用：计算中…"
    }

    /// 时长格式：不足1小时不显示小时单位
    private func fmtDuration(_ t: Double) -> String {
        let total = min(Int(t), 999 * 3600 + 59 * 60 + 59)
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        if h > 0 { return "\(h)h·\(m)min·\(sec)s" }
        return "\(m)min·\(sec)s"
    }

    func toolButton(_ title: String, on: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(busy ? "启用中…" : title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(on ? Color.accentColor : Color.gray.opacity(0.18)))
                .foregroundColor(on ? .white : .primary)
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    @ViewBuilder
    func row(_ item: CompactItem) -> some View {
        switch item {
        case .cpu:
            line("CPU", "\(fmt(s.cpuUsage * 100, 0))%", avgCpuFreq)
        case .cores:
            VStack(alignment: .leading, spacing: 2) {
                ForEach(s.cores) { c in
                    HStack(spacing: 6) {
                        Text(c.label).font(.system(size: 10, design: .monospaced))
                            .frame(width: 26, alignment: .leading)
                        UsageBar(value: c.usage, width: 70)
                        Text("\(fmt(c.usage * 100, 0))%").font(.system(size: 10, design: .monospaced))
                            .frame(width: 32, alignment: .trailing)
                        Text(ghz(c.freq)).font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
            }
        case .mem:
            line("内存", "\(fmt(s.memUsedPct * 100, 0))%", "交换 \(fmt(s.swapUsedGB, 2)) GB")
        case .gpu:
            line("GPU", "\(fmt(s.gpuUsage * 100, 0))%", ghz(s.gpuFreq))
        case .temp:
            line("温度", "CPU \(fmt(s.cpuTemp, 0))°C", "GPU \(fmt(s.gpuTemp, 0))°C")
        case .fan:
            if s.fans.isEmpty {
                line("风扇", "无风扇", "被动散热")
            } else if s.fans.count == 1 {
                line("风扇", fmt(s.fans[0], 0) + " RPM", "单风扇")
            } else {
                line("风扇", s.fans.map { fmt($0, 0) }.joined(separator: " / ") + " RPM", "\(s.fans.count) 个")
            }
        case .power:
            line("功耗", "\(fmt(s.powerNow)) W", s.onAC ? "输入 \(fmt(s.powerIn)) W" : "电池供电")
        case .energy:
            HStack(spacing: 6) {
                Text("累计").font(.system(size: 11)).foregroundColor(.secondary).frame(width: 34, alignment: .leading)
                Text("\(fmt(s.energyWh, 0)) Wh").font(.system(size: 11, weight: .medium, design: .monospaced))
                Spacer()
            }
        case .disk:
            VStack(alignment: .leading, spacing: 2) {
                line("磁盘", "读 \(bps(s.disks.first?.readBps ?? 0))", "写 \(bps(s.disks.first?.writeBps ?? 0))")
                if s.diskTotalGB > 0 {
                    line("", "\(fmt(s.diskUsedGB, 0)) / \(fmt(s.diskTotalGB, 0)) GB", "可用 \(fmt(s.diskAvailGB, 0)) GB")
                }
            }
        case .netRate:
            line("网络", "↑ \(bps(s.netUpBps))", "↓ \(bps(s.netDownBps))")
        case .netIP:
            let label = prefs.enabled.contains(.netRate) ? "" : "网络"
            if let n = s.nets.first(where: { !$0.ip.isEmpty }) ?? s.nets.first {
                line(label, n.ip.isEmpty ? "未连接" : n.ip, n.name)
            } else {
                line(label, "无网络接口", "")
            }
        }
    }

    var avgCpuFreq: String {
        let active = s.cores.filter { $0.usage > 0.02 }
        guard !active.isEmpty else { return "空闲" }
        return ghz(active.map(\.freq).reduce(0, +) / Double(active.count))
    }

    func line(_ label: String, _ a: String, _ b: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundColor(.secondary)
                .frame(width: 34, alignment: .leading)
            Text(a).font(.system(size: 11, weight: .medium, design: .monospaced))
            if !b.isEmpty {
                Text(b).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
            }
            Spacer()
        }
    }
}

// MARK: - 主窗口

struct MainHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
extension Notification.Name { static let atomMonContentHeight = Notification.Name("AtomMonContentHeight") }

/// 每个区块的实测高度（自适应两列分配用）
struct PanelHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

// 主窗口区块标识（自适应排布用）
enum MainPanel: String, CaseIterable, Identifiable {
    case cpu, mem, gpu, disk, net, tempFan, power
    var id: String { rawValue }
}

struct MainView: View {
    @ObservedObject var sampler: Sampler
    @ObservedObject var prefs: Prefs
    @ObservedObject var login: LoginItem
    /// 沙盒模拟用：给出快照时覆盖真实采样数据（仅渲染用，不影响运行）
    var preview: Snapshot? = nil
    @State private var showSettings = false
    /// 各区块实测高度（GeometryReader 上报）；未测到时退回估算值
    @State private var measured: [String: CGFloat] = [:]
    var s: Snapshot { preview ?? sampler.snap }

    /// 核心数多时 CPU 区独占整行、每排 4 核；否则留在左列、每排 2 核
    private var wideCPU: Bool { s.cores.count > 12 }
    private var coresPerRow: Int { wideCPU ? 4 : 2 }

    /// 各区块高度的粗略估算（用于把区块分配到两个列里、让两列尽量等高、不留空白）
    private func estHeight(_ p: MainPanel) -> CGFloat {
        if let h = measured[p.rawValue], h > 10 { return h }
        switch p {
        case .cpu:
            let rows = Int(ceil(Double(max(s.cores.count, 1)) / Double(coresPerRow)))
            return 56 + CGFloat(rows) * 18
        case .mem:    return 94
        case .gpu:    return 69
        case .disk:   return 58 + CGFloat(s.disks.count) * 20
        case .net:    return 70 + CGFloat(s.nets.count) * 20
        case .tempFan: return 72
        case .power:  return 61
        }
    }

    /// 两列分配：穷举所有分法（CPU 可放左列或右列），取两列高度差最小；
    /// 剩下的差额均摊到较短一列的块间距里，使两列底边精确对齐、底部不留空白。
    private var panelLayout: (left: [MainPanel], right: [MainPanel], leftGap: CGFloat, rightGap: CGFloat) {
        let order: [MainPanel] = [.mem, .gpu, .disk, .net, .tempFan, .power]
        let gap: CGFloat = 12
        func colH(_ ps: [MainPanel]) -> CGFloat {
            guard !ps.isEmpty else { return 0 }
            return ps.reduce(0) { $0 + estHeight($1) } + gap * CGFloat(ps.count - 1)
        }
        let cpuH = estHeight(.cpu)
        var best: ([MainPanel], [MainPanel]) = (wideCPU ? [] : [.cpu], order)
        var bestDiff = CGFloat.greatestFiniteMagnitude
        let n = order.count
        for mask in 0..<(1 << n) {
            var l: [MainPanel] = [], r: [MainPanel] = []
            for i in 0..<n { if mask & (1 << i) != 0 { l.append(order[i]) } else { r.append(order[i]) } }
            if wideCPU {
                let d = abs(colH(l) - colH(r))
                if d < bestDiff { bestDiff = d; best = (l, r) }
            } else {
                // CPU 固定在左列顶部（位置稳定，不随核心数左右跳）
                let dl = abs((cpuH + (l.isEmpty ? 0 : gap) + colH(l)) - colH(r))
                if dl < bestDiff { bestDiff = dl; best = ([.cpu] + l, r) }
            }
        }
        let lh = colH(best.0), rh = colH(best.1)
        var lg = gap, rg = gap
        // 差额平摊到较短一列的块间间距（列内 >=2 块时）；单块时靠拉伸该块补足
        if lh < rh - 0.5, best.0.count >= 2 { lg = gap + (rh - lh) / CGFloat(best.0.count - 1) }
        if rh < lh - 0.5, best.1.count >= 2 { rg = gap + (lh - rh) / CGFloat(best.1.count - 1) }
        return (best.0, best.1, lg, rg)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("⚛").font(.system(size: 22))
                VStack(alignment: .leading, spacing: 1) {
                    Text("AtomMon").font(.system(size: 16, weight: .semibold))
                    Text("开机于 " + DateFormatter.localizedString(from: s.bootTime, dateStyle: .short, timeStyle: .short))
                        .font(.system(size: 10)).foregroundColor(.secondary)
                }
                Spacer()
                Text("\(fmt(s.powerNow)) W").font(.system(size: 20, weight: .semibold, design: .monospaced))
                Text("瞬时").font(.system(size: 10)).foregroundColor(.secondary)
            }

            let lay = panelLayout
            if wideCPU {
                VStack(alignment: .leading, spacing: 12) {
                    cpuSection
                    HStack(alignment: .top, spacing: 12) {
                        column(lay.left, spacing: lay.leftGap)
                        column(lay.right, spacing: lay.rightGap)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    column(lay.left, spacing: lay.leftGap)
                    column(lay.right, spacing: lay.rightGap)
                }
            }
            HStack {
                Spacer()
                Button(action: { showSettings.toggle() }) {
                    Image(systemName: "gearshape.fill").font(.system(size: 15))
                        .padding(7)
                        .background(Circle().fill(Color.gray.opacity(showSettings ? 0.30 : 0.14)))
                }
                .buttonStyle(.plain)
                .help("设置")
                .popover(isPresented: $showSettings, arrowEdge: .top) {
                    SettingsView(prefs: prefs, login: login)
                }
            }
        }
        .padding(16)
        .frame(width: 940)
        .fixedSize(horizontal: false, vertical: true)   // 高度紧贴内容，不留空
        .background(GeometryReader { geo in
            Color.clear.preference(key: MainHeightKey.self, value: geo.size.height)
        })
        .onPreferenceChange(MainHeightKey.self) { h in
            NotificationCenter.default.post(name: .atomMonContentHeight, object: nil,
                                            userInfo: ["h": h])
        }
        .onPreferenceChange(PanelHeightKey.self) { hs in
            if hs != measured { measured = hs }
        }
    }

    @ViewBuilder private func column(_ panels: [MainPanel], spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(panels) { p in panelView(p) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func panelView(_ p: MainPanel) -> some View {
        panelContent(p)
            .background(GeometryReader { geo in
                Color.clear.preference(key: PanelHeightKey.self,
                                       value: [p.rawValue: geo.size.height])
            })
    }

    @ViewBuilder private func panelContent(_ p: MainPanel) -> some View {
        switch p {
        case .cpu:     cpuSection
        case .mem:     memSection
        case .gpu:     gpuSection
        case .disk:    diskSection
        case .net:     netSection
        case .tempFan: tempFanSection
        case .power:   powerSection
        }
    }

    @ViewBuilder var cpuSection: some View {
        section("CPU") {
            HStack(spacing: 8) {
                Text("总使用率").font(.system(size: 11)).foregroundColor(.secondary)
                UsageBar(value: s.cpuUsage, width: 160)
                Text("\(fmt(s.cpuUsage * 100, 0))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                Spacer()
                Text("功率 " + fmt(s.cpuWatts, 1) + " W")
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: coresPerRow), spacing: 4) {
                    ForEach(s.cores) { c in
                        HStack(spacing: 5) {
                            Text(c.label).font(.system(size: 11, design: .monospaced))
                                .frame(width: 24, alignment: .leading)
                            UsageBar(value: c.usage, width: wideCPU ? 46 : 56)
                            Text("\(fmt(c.usage * 100, 0))%").font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .frame(width: 28, alignment: .trailing)
                            Text(ghz(c.freq)).font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                        }
                    }
                }
        }
    }

    @ViewBuilder var memSection: some View {
        section("内存") {
            HStack(spacing: 8) {
                UsageBar(value: s.memUsedPct, width: 110)
                Text("\(fmt(s.memUsedPct * 100, 0))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Text("\(fmt(s.memUsedGB)) / \(fmt(s.memTotalGB, 0)) GB")
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text("交换 \(fmt(s.swapUsedGB, 2)) GB").font(.system(size: 11, design: .monospaced))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 14) {
                metric("App", fmt(s.memAppGB, 1) + " GB")
                metric("联动", fmt(s.memWiredGB, 1) + " GB")
                metric("压缩", fmt(s.memCompGB, 1) + " GB")
                metric("缓存文件", fmt(s.memCachedGB, 1) + " GB")
                metric("空闲", fmt(s.memFreeGB, 1) + " GB")
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder var gpuSection: some View {
        section("GPU") {
            HStack(spacing: 8) {
                UsageBar(value: s.gpuUsage, width: 160)
                Text("\(fmt(s.gpuUsage * 100, 0))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                Text(ghz(s.gpuFreq)).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                Spacer()
                Text("显存 " + fmt(s.vramGB, 1) + " GB")
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                Text("功率 " + fmt(s.gpuWatts, 1) + " W")
                    .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder var diskSection: some View {
        section("磁盘") {
            VStack(alignment: .leading, spacing: 6) {
                if s.diskTotalGB > 0 {
                    HStack(spacing: 8) {
                        Text("系统卷").font(.system(size: 11)).foregroundColor(.secondary)
                        UsageBar(value: s.diskTotalGB > 0 ? s.diskUsedGB / s.diskTotalGB : 0, width: 160)
                        Text("\(fmt(s.diskUsedGB, 0)) / \(fmt(s.diskTotalGB, 0)) GB")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Text("可用 \(fmt(s.diskAvailGB, 0)) GB")
                            .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Spacer()
                    }
                }
                ForEach(s.disks) { dk in
                    HStack(spacing: 6) {
                        Text(dk.name).font(.system(size: 11, design: .monospaced))
                            .frame(width: 40, alignment: .leading)
                        Text(dk.product).font(.system(size: 10)).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(width: 104, alignment: .leading)
                        Text("读 \(bps(dk.readBps))").font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .frame(width: 88, alignment: .leading)
                        Text("写 \(bps(dk.writeBps))").font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .frame(width: 88, alignment: .leading)
                        Text(dk.sizeGB > 0 ? fmt(dk.sizeGB, 0) + " GB" : "")
                            .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    @ViewBuilder var netSection: some View {
        section("网络") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(s.netConnected ? "已连接" : "未连接")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(s.netConnected ? .green : .orange)
                    Text("↑ \(bps(s.netUpBps))").font(.system(size: 12, weight: .medium, design: .monospaced))
                    Text("↓ \(bps(s.netDownBps))").font(.system(size: 12, weight: .medium, design: .monospaced))
                    Spacer()
                }
                ForEach(s.nets) { n in
                    HStack(spacing: 6) {
                        Text(n.name).font(.system(size: 11, design: .monospaced))
                            .frame(width: 40, alignment: .leading)
                        Text(n.ip.isEmpty ? "无 IPv4" : n.ip)
                            .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
                            .lineLimit(1).frame(width: 96, alignment: .leading)
                        Text("↑ \(bps(n.upBps))").font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1).frame(width: 78, alignment: .leading)
                        Text("↓ \(bps(n.downBps))").font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1).frame(width: 78, alignment: .leading)
                        Text("累计 ↑\(bytesTotal(n.upTotal)) ↓\(bytesTotal(n.downTotal))")
                            .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                    }
                }
                Text("速率为接口字节计数器差分；累计自 AtomMon 本次启动起算。")
                    .font(.system(size: 9)).foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder var tempFanSection: some View {
        section(s.fans.isEmpty ? "温度（无风扇）" : "温度与风扇") {
            HStack(spacing: 18) {
                metric("CPU 平均温度", fmt(s.cpuTemp, 1) + " °C")
                metric("GPU 平均温度", fmt(s.gpuTemp, 1) + " °C")
                if s.fans.isEmpty {
                    metric("散热", "被动散热")
                } else {
                    ForEach(Array(s.fans.enumerated()), id: \.offset) { i, rpm in
                        metric(s.fans.count == 1 ? "风扇" : "风扇 \(i + 1) / \(s.fans.count)",
                               fmt(rpm, 0) + " RPM")
                    }
                }
                Spacer()
            }
        }
    }

    @ViewBuilder var powerSection: some View {
        section("功耗") {
            HStack(spacing: 18) {
                metric("瞬时功耗", fmt(s.powerNow) + " W")
                metric("外部输入", s.onAC ? fmt(s.powerIn) + " W" + (s.adapterWatts > 0 ? "（适配器 \(fmt(s.adapterWatts, 0)) W）" : "") : "0 W（电池）")
                metric("开机以来累计", fmt(s.energyWh, 1) + " Wh")
                Spacer()
            }
            Text("累计为 SoC + 内存 + 显示等能耗计数器之和，不含电池充放电损耗；频率为档位表估算值。")
                .font(.system(size: 9)).foregroundColor(.secondary)
        }
    }

    func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.08)))
    }

    func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundColor(.secondary)
            Text(value).font(.system(size: 13, weight: .medium, design: .monospaced))
        }
    }
}

// MARK: - 设置弹层（右下角齿轮）

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var login: LoginItem
    @StateObject private var helper = HelperSetup()
    @State private var showCLTAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("简洁面板显示内容").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 5) {
                ForEach(CompactItem.allCases) { item in
                    Toggle(isOn: Binding(
                        get: { prefs.enabled.contains(item) },
                        set: { _ in prefs.toggle(item) })) {
                        Text(item.title).font(.system(size: 11))
                    }
                    .toggleStyle(.checkbox)
                }
            }
            Divider()
            Text("通用").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
            Toggle(isOn: Binding(
                get: { login.enabled },
                set: { login.set($0) })) {
                Text("开机自启（登录时自动启动）").font(.system(size: 11))
            }
            .toggleStyle(.checkbox)

            Divider()
            helperSection
        }
        .padding(14)
        .frame(width: 400)
    }

    // MARK: 特权助手 + 命令行工具（实时监看）

    @ViewBuilder private var helperSection: some View {
        Text("特权助手（合盖不休眠）").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(helper.helperInstalled && helper.helperVersionOK ? Color.green : (helper.helperInstalled ? Color.orange : Color.gray.opacity(0.4)))
                    .frame(width: 7, height: 7)
                Text(statusText(helper.helperInstalled, helper.helperVersionOK, helper.helperRunning))
                    .font(.system(size: 11))
                Spacer()
            }
            if helper.helperInstalled {
                Text("版本 \(helper.helperVersion.isEmpty ? "?" : helper.helperVersion)  服务 \(helper.helperRunning ? "运行中" : "未运行")  合盖不休眠 \(helper.sleepDisabled ? "已开启" : "未开启")")
                    .font(.system(size: 10)).foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                if helper.helperInstalled && helper.helperVersionOK {
                    Button("卸载特权助手") { helper.runUninstall() }
                        .font(.system(size: 11))
                } else {
                    Button(helper.helperInstalled ? "重新安装特权助手" : "安装特权助手") {
                        _ = helper.offerHelperInstallIfNeeded()
                    }
                    .font(.system(size: 11))
                }
                Button("刷新") { helper.refresh() }.font(.system(size: 11))
            }
            Text("安装/卸载会在「终端」里运行脚本，需要输入开机密码确认；助手只在 AtomMon 退出或电量 <20% 时自动恢复休眠。")
                .font(.system(size: 9)).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        Text("Xcode 命令行工具").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(helper.cltInstalled ? Color.green : Color.gray.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(helper.cltInstalled ? "已安装" : "未安装")
                    .font(.system(size: 11))
                Spacer()
            }
            if helper.cltInstalled && !helper.swiftcPath.isEmpty {
                Text("swiftc: \(helper.swiftcPath)")
                    .font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if !helper.cltInstalled {
                Text("安装特权助手时需要 swiftc 现场编译源码；没有它，安装脚本会停在「缺少 swiftc」。")
                    .font(.system(size: 9)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("安装 Xcode 命令行工具") { helper.runCLTInstall() }
                    .font(.system(size: 11))
                Text("会弹出系统安装窗口（约几百 MB，几分钟）；装完点「刷新」或等它自动更新。")
                    .font(.system(size: 9)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusText(_ installed: Bool, _ versionOK: Bool, _ running: Bool) -> String {
        if !installed { return "未安装" }
        if !versionOK { return "版本与 App 不一致（需要更新）" }
        return running ? "已安装 · 运行中" : "已安装 · 服务未运行"
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let sampler = Sampler()
    let prefs = Prefs()
    let login = LoginItem()
    let tools = ToolState()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?
    private var hotKeyRef: EventHotKeyRef?
    private var obs: NSObjectProtocol?
    private var visTimer: Timer?
    private var itemOffscreen = false
    private var fallbackHost: NSWindow?
    private var contentHeightObs: NSObjectProtocol?

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.regular)   // 普通应用：Dock 图标 + Cmd+Tab + 台前调度

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.target = self
            b.action = #selector(togglePopover(_:))
            b.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        }
        updateStatusTitle()

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: CompactView(sampler: sampler, prefs: prefs, tools: tools,
                                  openMain: { [weak self] in self?.showMainWindow() },
                                  quit: { NSApp.terminate(nil) }))

        sampler.start()
        // 状态栏文字跟随快照（1Hz）
        obs = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("AtomMonSnap"), object: nil, queue: .main
        ) { [weak self] _ in self?.updateStatusTitle() }
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateStatusTitle()
        }

        registerHotKey()
        visTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.checkVisibility()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.checkVisibility() }
    }

    private var lastStatusTitle = ""
    private func updateStatusTitle() {
        guard let b = statusItem?.button else { return }
        let watts = Int(sampler.snap.powerNow.rounded())
        let title = "⚛ \(watts)W"
        if lastStatusTitle == title { return }
        lastStatusTitle = title
        // ⚛ 用大字号，数字用等宽常规字号（只设 attributedTitle，设 title 会把它覆盖掉）
        let s = NSMutableAttributedString(string: "⚛ ", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .regular),
            .baselineOffset: -1.0,
        ])
        s.append(NSAttributedString(string: "\(watts)W", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
        ]))
        b.attributedTitle = s
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown { popover.performClose(sender) } else { showPanel() }
    }

    func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        if let b = statusItem.button, !itemOffscreen, b.window != nil {
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            return
        }
        // 图标被其他菜单栏工具挤出屏幕时（实测 iBar），锚到屏幕右上角一个透明小窗
        let host = ensureFallbackHost()
        guard let v = host.contentView else { showMainWindow(); return }
        host.orderFront(nil)
        popover.show(relativeTo: v.bounds, of: v, preferredEdge: .minY)
    }

    private func ensureFallbackHost() -> NSWindow {
        if let w = fallbackHost { return w }
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = NSWindow(contentRect: NSRect(x: screen.maxX - 60, y: screen.maxY - 2, width: 2, height: 2),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .statusBar
        w.ignoresMouseEvents = true
        w.hasShadow = false
        fallbackHost = w
        return w
    }

    func showMainWindow() {
        if popover.isShown { popover.performClose(nil) }
        if mainWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "AtomMon"
            let hosting = NSHostingView(rootView: MainView(sampler: sampler, prefs: prefs, login: login))
            w.contentView = hosting
            w.setContentSize(NSSize(width: 940, height: 540))
            w.center()
            contentHeightObs = NotificationCenter.default.addObserver(
                forName: .atomMonContentHeight, object: nil, queue: .main
            ) { [weak self] note in
                guard let h = note.userInfo?["h"] as? CGFloat, h > 200, h < 2000 else { return }
                self?.applyContentHeight(h)
            }
            w.isReleasedWhenClosed = false
            mainWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    private func applyContentHeight(_ h: CGFloat) {
        guard let w = mainWindow else { return }
        let contentH = w.contentLayoutRect.height
        if abs(contentH - h) < 1 { return }
        let titleBarH = w.frame.height - contentH
        var f = w.frame
        let cx = f.midX, cy = f.midY
        f.size = NSSize(width: 940, height: h + titleBarH)
        f.origin = NSPoint(x: cx - f.width / 2, y: cy - f.height / 2)
        w.setFrame(f, display: true, animate: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ note: Notification) {
        tools.shutdown()   // 撤租约、撤键盘拦截、关覆盖层
    }

    // ⌃⌥X 呼出简洁面板（状态栏图标被挤掉时的备用入口）
    private func registerHotKey() {
        var hkID = EventHotKeyID(signature: OSType(0x41544F4D), id: 1)  // 'ATOM'
        RegisterEventHotKey(UInt32(kVK_ANSI_X), UInt32(controlKey | optionKey), hkID,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            let d = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            DispatchQueue.main.async { d.togglePopover(nil) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    private func checkVisibility() {
        guard let b = statusItem.button, let win = b.window else { itemOffscreen = true; return }
        let frame = win.frame
        let onScreen = NSScreen.screens.contains { $0.frame.intersects(frame) }
        itemOffscreen = !onScreen
        // 普通应用常驻 Dock；图标被挤出屏幕时面板靠 fallbackHost 锚点，不再切换激活策略
    }
}
