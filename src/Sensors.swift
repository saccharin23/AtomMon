// Sensors.swift — AtomMon 硬件读数层（全部用户态，无需 root）
// 实测依据（2026-12-10 本机 M2 Max / macOS 15.7.9）：
//  · SMC：key 四字节反序写入；选择子偏移 42；data32 小端@44；keyInfo@28(size 小端, type 反序 ASCII)；
//    result@40；值@48；flt 小端、sp78/ui16/ui32 大端。枚举用选择子 8 + 小端索引。
//  · IOReport：dlsym libIOReport；CreateSamplesDelta 直接给每通道增量；
//    Energy Model 单位 mJ/uJ/nJ 需换算；累计值即开机以来。
//  · 频率表：IODeviceTree:/arm-io/pmgr 的 voltage-states*-sram（E 6 档 / P 19 档 / GPU 9 档）。
import Foundation
import IOKit
import IOKit.ps

// MARK: - SMC

final class SMC {
    private var conn: io_connect_t = 0
    private(set) var allKeys: [String] = []

    private func putKey(_ b: inout [UInt8], _ s: String) {
        let a = Array(s.utf8.prefix(4))
        for i in 0..<4 { b[i] = i < a.count ? a[a.count - 1 - i] : 0 }
    }
    private func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o+1]) << 8 | UInt32(b[o+2]) << 16 | UInt32(b[o+3]) << 24
    }
    private func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) << 24 | UInt32(b[o+1]) << 16 | UInt32(b[o+2]) << 8 | UInt32(b[o+3])
    }
    private func putLE(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8(v & 255); b[o+1] = UInt8((v >> 8) & 255)
        b[o+2] = UInt8((v >> 16) & 255); b[o+3] = UInt8((v >> 24) & 255)
    }
    private func raw(_ inp: [UInt8]) -> (kern_return_t, [UInt8]) {
        var out = [UInt8](repeating: 0, count: 80)
        var sz = 80
        let kr = inp.withUnsafeBytes { ip in
            out.withUnsafeMutableBytes { op in
                IOConnectCallStructMethod(conn, 2, ip.baseAddress, 80, op.baseAddress, &sz)
            }
        }
        return (kr, out)
    }

    func open() -> Bool {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 1, &conn) == KERN_SUCCESS else { return false }
        enumerate()
        return true
    }

    private func enumerate() {
        guard let n = read("#KEY"), n > 0, n < 8000 else { return }
        var names: [String] = []
        for i in 0..<UInt32(n) {
            var inp = [UInt8](repeating: 0, count: 80)
            inp[42] = 8
            putLE(&inp, 44, i)
            let (kr, out) = raw(inp)
            if kr == KERN_SUCCESS && out[40] == 0 {
                names.append(String(bytes: Array(out[0..<4]).reversed(), encoding: .ascii) ?? "")
            }
        }
        allKeys = names
    }

    /// 读一个键，返回浮点值（温度℃ / 转速 RPM / 功率 W）
    func read(_ name: String) -> Double? {
        var inp = [UInt8](repeating: 0, count: 80)
        putKey(&inp, name); inp[42] = 9
        let (k1, info) = raw(inp)
        guard k1 == KERN_SUCCESS, info[40] == 0 else { return nil }
        let size = le32(info, 28)
        guard size > 0, size <= 8 else { return nil }
        var rd = [UInt8](repeating: 0, count: 80)
        putKey(&rd, name); rd[42] = 5
        for k in 28..<40 { rd[k] = info[k] }
        let (k2, out) = raw(rd)
        guard k2 == KERN_SUCCESS, out[40] == 0 else { return nil }
        let b = Array(out[48..<48+Int(size)])
        let t = String(bytes: Array(info[32..<36]).reversed(), encoding: .ascii)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        switch t {
        case "flt":  return Double(Float(bitPattern: le32(b, 0)))
        case "sp78": return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256.0
        case "ui8":  return Double(b[0])
        case "si8":  return Double(Int8(bitPattern: b[0]))
        case "ui16": return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "ui32": return Double(be32(b, 0))
        case "si16": return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1])))
        case "fp88": return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 256.0
        default:     return nil
        }
    }

    func keys(prefix: String) -> [String] { allKeys.filter { $0.hasPrefix(prefix) } }
}

// MARK: - IOReport

private typealias CopyChannelsFn = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
private typealias MergeFn = @convention(c) (CFMutableDictionary, CFDictionary?, CFTypeRef?) -> Void
private typealias CreateSubFn = @convention(c) (CFAllocator?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
private typealias CreateSamplesFn = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, CFDictionary?) -> Unmanaged<CFMutableDictionary>?
private typealias DeltaFn = @convention(c) (CFMutableDictionary, CFMutableDictionary, CFDictionary?) -> Unmanaged<CFMutableDictionary>?
private typealias StrFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
private typealias IntFn = @convention(c) (CFDictionary, Int32) -> Int64
private typealias CountFn = @convention(c) (CFDictionary) -> Int32
private typealias IdxFn = @convention(c) (CFDictionary, Int32) -> Int64
private typealias IdxStrFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?

struct IOChannel {
    var group: String
    var name: String
    var unit: String
    var states: [(name: String, residency: Int64)]
    var simple: Int64
}

final class IOReport {
    private var sub: UnsafeMutableRawPointer?
    private var subCh: CFMutableDictionary?
    private var fGroup: StrFn?; private var fName: StrFn?; private var fUnit: StrFn?
    private var fSimple: IntFn?; private var fCount: CountFn?
    private var fStateName: IdxStrFn?; private var fRes: IdxFn?
    private var deltaFn: DeltaFn?
    private var samplesFn: CreateSamplesFn?
    private(set) var ok = false

    func start() -> Bool {
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return false }
        func sym<T>(_ n: String, _ t: T.Type) -> T? {
            guard let p = dlsym(h, n) else { return nil }
            return unsafeBitCast(p, to: t)
        }
        guard let cc: CopyChannelsFn = sym("IOReportCopyChannelsInGroup", CopyChannelsFn.self),
              let merge: MergeFn = sym("IOReportMergeChannels", MergeFn.self),
              let cs: CreateSubFn = sym("IOReportCreateSubscription", CreateSubFn.self),
              let samples: CreateSamplesFn = sym("IOReportCreateSamples", CreateSamplesFn.self),
              let delta: DeltaFn = sym("IOReportCreateSamplesDelta", DeltaFn.self),
              let g: StrFn = sym("IOReportChannelGetGroup", StrFn.self),
              let n: StrFn = sym("IOReportChannelGetChannelName", StrFn.self),
              let u: StrFn = sym("IOReportChannelGetUnitLabel", StrFn.self),
              let si: IntFn = sym("IOReportSimpleGetIntegerValue", IntFn.self),
              let ct: CountFn = sym("IOReportStateGetCount", CountFn.self),
              let sn: IdxStrFn = sym("IOReportStateGetNameForIndex", IdxStrFn.self),
              let rs: IdxFn = sym("IOReportStateGetResidency", IdxFn.self)
        else { return false }
        fGroup = g; fName = n; fUnit = u; fSimple = si; fCount = ct; fStateName = sn; fRes = rs
        deltaFn = delta; samplesFn = samples

        guard let ch = cc("CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0)?.takeRetainedValue() else { return false }
        let nothing: CFTypeRef? = nil
        if let gpu = cc("GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0)?.takeRetainedValue() { merge(ch, gpu, nothing) }
        if let en = cc("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() { merge(ch, en, nothing) }
        var subscribed: Unmanaged<CFMutableDictionary>? = nil
        guard let s = cs(kCFAllocatorDefault, ch, &subscribed, 0, nil), let sc = subscribed?.takeRetainedValue() else { return false }
        sub = s; subCh = sc; ok = true
        return true
    }

    func sample() -> CFMutableDictionary? {
        guard let sub = sub, let sc = subCh, let f = samplesFn else { return nil }
        return f(sub, sc, nil)?.takeRetainedValue()
    }

    func channels(_ d: CFDictionary) -> [IOChannel] {
        let key = "IOReportChannels" as CFString
        guard let p = CFDictionaryGetValue(d, Unmanaged.passUnretained(key).toOpaque()) else { return [] }
        let arr = unsafeBitCast(p, to: CFArray.self)
        var out: [IOChannel] = []
        for i in 0..<CFArrayGetCount(arr) {
            let c = unsafeBitCast(CFArrayGetValueAtIndex(arr, i)!, to: CFDictionary.self)
            let g = (fGroup?(c)?.takeUnretainedValue() as String?) ?? ""
            let n = (fName?(c)?.takeUnretainedValue() as String?) ?? ""
            let u = ((fUnit?(c)?.takeUnretainedValue() as String?) ?? "").trimmingCharacters(in: .whitespaces)
            var ch = IOChannel(group: g, name: n, unit: u, states: [], simple: 0)
            let ns = fCount?(c) ?? 0
            if ns > 0 {
                for k in 0..<ns {
                    let nm = (fStateName?(c, k)?.takeUnretainedValue() as String?) ?? ""
                    let r = fRes?(c, k) ?? 0
                    ch.states.append((nm, r))
                }
            } else {
                ch.simple = fSimple?(c, 0) ?? 0
            }
            out.append(ch)
        }
        return out
    }

    func delta(_ a: CFMutableDictionary, _ b: CFMutableDictionary) -> CFMutableDictionary? {
        deltaFn?(a, b, nil)?.takeRetainedValue()
    }
}

// MARK: - 频率表（pmgr）

struct FreqTables {
    var eCore: [Double] = []   // MHz, 索引 = V 档
    var pCore: [Double] = []
    var gpu: [Double] = []

    static func load() -> FreqTables {
        var t = FreqTables()
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard entry != 0 else { return t }
        defer { IOObjectRelease(entry) }
        var props: Unmanaged<CFMutableDictionary>? = nil
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as NSDictionary? else { return t }
        func table(_ key: String) -> [Double] {
            guard let data = d[key] as? Data else { return [] }
            var mhz: [Double] = []
            data.withUnsafeBytes { p in
                let u = p.bindMemory(to: UInt32.self)
                var i = 0
                while i + 1 < u.count { mhz.append(Double(u[i]) / 1_000_000.0); i += 2 }
            }
            return mhz.contains(where: { $0 > 0 }) ? mhz : []
        }
        // 各代 M 芯片的 DVFS 域编号不同（M1/M2: E=1 P=5/13 GPU=9；M3/M4 会偏移）。
        // 通用识别：收集所有非空 *-sram 表并按内容去重，按最大频率排序：
        //   P 核最高（3~4.5GHz）、E 核次之（2~2.9GHz）、GPU 最低（0.4~1.6GHz）。
        // 再用已知域编号优先校正 GPU，最后做合理性校验；失败回退已知编号。
        var seen = Set<String>()
        var cands: [(key: String, vals: [Double])] = []
        for key in d.allKeys.compactMap({ $0 as? String }).sorted() where key.hasPrefix("voltage-states") && key.hasSuffix("-sram") {
            let v = table(key)
            guard let mx = v.max(), mx > 0 else { continue }
            let sig = "\(v.count)|\(Int(mx))|\(Int(v.first ?? 0))"
            if seen.contains(sig) { continue }
            seen.insert(sig)
            cands.append((key, v))
        }
        cands.sort { ($0.vals.max() ?? 0) > ($1.vals.max() ?? 0) }
        func plausible(_ e: [Double], _ p: [Double], _ g: [Double]) -> Bool {
            let em = e.max() ?? 0, pm = p.max() ?? 0, gm = g.max() ?? 0
            return em > 1200 && em < 3400 && pm > 2400 && pm < 5200 && gm > 200 && gm < 2100 && gm < em && em < pm
        }
        if cands.count >= 3 {
            let p = cands[0].vals, e = cands[1].vals
            let rest = Array(cands[2...])
            let g = (rest.first { $0.key == "voltage-states9-sram" } ?? rest.last!).vals
            if plausible(e, p, g) { t.eCore = e; t.pCore = p; t.gpu = g; return t }
        } else if cands.count == 2 {
            let p = cands[0].vals, e = cands[1].vals
            let g = table("voltage-states9-sram").isEmpty ? table("voltage-states9") : table("voltage-states9-sram")
            if plausible(e, p, g) { t.eCore = e; t.pCore = p; t.gpu = g; return t }
        }
        // 回退：M1/M2 已知域编号
        t.eCore = table("voltage-states1-sram").isEmpty ? table("voltage-states1") : table("voltage-states1-sram")
        t.pCore = table("voltage-states5-sram").isEmpty ? table("voltage-states13-sram") : table("voltage-states5-sram")
        t.gpu = table("voltage-states9-sram").isEmpty ? table("voltage-states9") : table("voltage-states9-sram")
        return t
    }

    func freq(channel: String, state: String) -> Double {
        if channel.hasPrefix("ECPU") {
            if let v = vIndex(state), v < eCore.count { return eCore[v] }
        } else if channel.hasPrefix("PCPU") {
            if let v = vIndex(state), v < pCore.count { return pCore[v] }
        } else if channel.hasPrefix("GPU") {
            if state.hasPrefix("P"), let k = Int(state.dropFirst()) {
                if gpu.isEmpty { return 0 }
                return gpu[min(k, gpu.count - 1)]
            }
        }
        return 0
    }
    private func vIndex(_ s: String) -> Int? {
        guard s.hasPrefix("V"), let p = s.firstIndex(of: "P") else { return nil }
        return Int(s[s.index(after: s.startIndex)..<p])
    }
}

// MARK: - 快照

struct CoreStat: Identifiable {
    var id: String { name }
    var name: String
    var label: String   // E1…/P1…，按实际核数动态编号
    var usage: Double   // 0...1
    var freq: Double    // MHz
}

struct DiskStat: Identifiable {
    var id: String { name }
    var name: String      // BSD 名，如 disk0
    var product: String   // 型号
    var sizeGB: Double
    var readBps: Double   // 字节/秒
    var writeBps: Double
}

struct NetStat: Identifiable {
    var id: String { name }
    var name: String      // BSD 名，如 en0
    var ip: String        // IPv4，空=未获地址
    var upBps: Double
    var downBps: Double
    var upTotal: UInt64   // 自 AtomMon 本次启动累计
    var downTotal: UInt64
}

struct Snapshot {
    var cores: [CoreStat] = []
    var disks: [DiskStat] = []
    var diskTotalGB: Double = 0   // 系统卷所在容器
    var diskUsedGB: Double = 0
    var diskAvailGB: Double = 0
    var nets: [NetStat] = []
    var netUpBps: Double = 0
    var netDownBps: Double = 0
    var netConnected = false
    var cpuUsage: Double = 0
    var memUsedPct: Double = 0
    var memUsedGB: Double = 0
    var memTotalGB: Double = 0
    var swapUsedGB: Double = 0
    var gpuUsage: Double = 0
    var gpuFreq: Double = 0
    var gpuWatts: Double = 0     // GPU 瞬时功率（能耗轨差分）
    var cpuWatts: Double = 0     // CPU 瞬时功率（能耗轨差分）
    var vramGB: Double = 0       // GPU 在用系统内存（统一内存）
    var memAppGB: Double = 0     // App 内存
    var memWiredGB: Double = 0   // 联动内存
    var memCompGB: Double = 0    // 压缩内存
    var memCachedGB: Double = 0  // 缓存文件
    var memFreeGB: Double = 0    // 空闲
    var cpuTemp: Double = 0
    var gpuTemp: Double = 0
    var fans: [Double] = []
    var powerNow: Double = 0     // W，整机瞬时（SMC PSTR）
    var powerIn: Double = 0      // W，外部输入（SMC PDTR）
    var adapterWatts: Double = 0 // 适配器标称
    var onAC: Bool = false
    var energyWh: Double = 0     // 开机以来累计（SoC+内存+显示轨）
    var bootTime: Date = Date()
    var powerPct: Int = 0        // 状态栏百分比
    var batteryWh: Double = 0    // 电池剩余能量（当前容量×电压）
    var etaSeconds: Double? = nil // 预计可用秒数：剩余能量 ÷ 近20s平均净耗电，10s一更
    var chargeEtaSeconds: Double? = nil // 预计充满秒数（自算兜底：未充能量 ÷ 近20s平均净充电）
    var charge80Seconds: Double? = nil // 预计充至80%秒数：(80%容量−当前容量)Wh ÷ 近20s平均净充电；电量<80%时显示
    var battPct: Double = 0      // 电量比例 0–1（AppleRawCurrentCapacity / AppleRawMaxCapacity）
    var sysChargeMin: Int? = nil // 系统自带充满估算（分钟，AvgTimeToFull）；电量≥80%净充电时显示
    var batteryFull = false      // 接电源且已充满
    var ready = false
}

// MARK: - 采样器

final class Sampler: ObservableObject {
    @Published var snap = Snapshot()
    /// 状态栏百分比的满量程功率（W）。M2 Max 16" 整机峰值约 100W 量级。
    static let fullScaleWatts: Double = 100

    private let smc = SMC()
    private let io = IOReport()
    private let tables = FreqTables.load()
    private var prevSample: CFMutableDictionary?
    private var prevTicks: [(u: UInt32, s: UInt32, i: UInt32, n: UInt32)] = []
    private var cpuTempKeys: [String] = []
    private var gpuTempKeys: [String] = []
    private var fanKeys: [String] = []
    private var tickCount = 0
    private let queue = DispatchQueue(label: "atommon.sample", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastEnergy: Double = 0
    private var bootDate = Date()
    private var lastSnap = Snapshot()   // 队列线程私有缓存，避免跨线程读 @Published
    private var prevDiskBytes: [String: (r: Int64, w: Int64, t: Date)] = [:]
    // 网络计数器为 32 位会回绕，用 &- 差分；累计值在采样器内自行累加（自本次启动）
    private var prevNetBytes: [String: (up: UInt32, down: UInt32, t: Date, upAcc: UInt64, downAcc: UInt64)] = [:]
    private var lastRailT = Date()
    private var railWatts: Double = 0
    private var cpuWatts = 0.0, gpuWatts = 0.0
    private var vramSvc: io_service_t = 0
    // 电池净功率历史（W，正=净充电，负=净耗电）：Amperage×Voltage 直接给出「充电−耗电」之差
    private var netHistory: [(t: Date, w: Double)] = []
    private var lastEtaCalc = Date.distantPast
    private var etaCached: Double? = nil
    private var chargeEtaCached: Double? = nil
    private var charge80Cached: Double? = nil
    private var sysChargeMinCached: Int? = nil

    /// 电池放电功率（W）：部分机型 SMC 无 PSTR 时的兜底
    private func batteryWatts() -> Double? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for p in list {
            guard let desc = IOPSGetPowerSourceDescription(info, p)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let a = (desc["Amperage"] as? NSNumber)?.doubleValue,
                  let v = (desc["Voltage"] as? NSNumber)?.doubleValue, a < 0 else { continue }
            return -a * v / 1_000_000.0
        }
        return nil
    }

    // 累计能耗计入的轨（避免 GPU Energy 与 GPU0 重复计）
    private let energyRails: Set<String> = [
        "CPU Energy", "GPU0", "GPU CS0", "GPU SRAM0", "GPU CS SRAM0",
        "ANE0", "ISP0", "AVE0", "MSR0", "DCS0", "DRAM0", "AMCC0",
        "PCIe Port 0 Energy", "PCIe Port 1 Energy",
        "apciec0 Energy", "apciec1 Energy", "apciec2 Energy",
    ]

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            _ = self.smc.open()
            self.cpuTempKeys = self.smc.keys(prefix: "Tp") + self.smc.keys(prefix: "Te")
            self.gpuTempKeys = self.smc.keys(prefix: "Tg")
            let nFan = Int(self.smc.read("FNum") ?? 0)
            self.fanKeys = (0..<max(nFan, 0)).map { "F\($0)Ac" }
            _ = self.io.start()
            self.prevSample = self.io.sample()
            self.prevTicks = self.cpuTicks()
            var bt = timeval(); var sz = MemoryLayout<timeval>.stride
            if sysctlbyname("kern.boottime", &bt, &sz, nil, 0) == 0 {
                self.bootDate = Date(timeIntervalSince1970: Double(bt.tv_sec))
            }
            self.refreshEnergy()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 0.5, repeating: 1.0, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    /// 立即重读开机以来累计能耗（已在采样队列上时用 readEnergyTotal，避免二次派发）
    func refreshEnergy() {
        queue.async { [weak self] in
            guard let self = self, let wh = self.readEnergyTotal() else { return }
            self.lastEnergy = wh
            DispatchQueue.main.async { self.snap.energyWh = wh }
        }
    }

    /// 读取开机以来累计能耗（Wh）：Energy Model 各轨原始读数之和 ÷ 3600
    private func readEnergyTotal() -> Double? {
        guard let s = io.sample() else { return nil }
        let chans = io.channels(s).filter { $0.group == "Energy Model" }
        let present = Set(chans.map(\.name))
        var joules: Double = 0
        for ch in chans where includeRail(ch.name, present) {
            joules += Self.joules(ch.simple, unit: ch.unit)
        }
        return joules / 3600.0
    }

    /// 轨名随芯片代际变化：优先本机实测集合；缺失时回退聚合轨
    /// （GPU Energy / EACC_CPU+PACC*_CPU / DRAM* / AMCC*），避免重复计。
    private func includeRail(_ name: String, _ present: Set<String>) -> Bool {
        if energyRails.contains(name) { return true }
        if !present.contains("GPU0") && name == "GPU Energy" { return true }
        if !present.contains("CPU Energy") {
            if name == "EACC_CPU" { return true }
            if name.range(of: "^PACC[0-9]+_CPU$", options: .regularExpression) != nil { return true }
        }
        if !present.contains("DRAM0") && name.hasPrefix("DRAM") { return true }
        if !present.contains("AMCC0") && name.hasPrefix("AMCC") { return true }
        return false
    }

    private func isCpuRail(_ name: String, _ present: Set<String>) -> Bool {
        if present.contains("CPU Energy") { return name == "CPU Energy" }
        return name == "EACC_CPU" || name.range(of: "^PACC[0-9]+_CPU$", options: .regularExpression) != nil
    }
    private func isGpuRail(_ name: String, _ present: Set<String>) -> Bool {
        if present.contains("GPU0") { return name == "GPU0" || name == "GPU CS0" || name == "GPU SRAM0" || name == "GPU CS SRAM0" }
        return name == "GPU Energy"
    }

    private static func joules(_ v: Int64, unit: String) -> Double {
        switch unit {
        case "mJ": return Double(v) / 1_000
        case "uJ": return Double(v) / 1_000_000
        case "nJ": return Double(v) / 1_000_000_000
        default:   return Double(v) / 1_000   // 未知单位按 mJ
        }
    }

    private func cpuTicks() -> [(u: UInt32, s: UInt32, i: UInt32, n: UInt32)] {
        var count: natural_t = 0
        var info: processor_info_array_t? = nil
        var num: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &num)
        guard kr == KERN_SUCCESS, let p = info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: p), vm_size_t(num) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var out: [(UInt32, UInt32, UInt32, UInt32)] = []
        for c in 0..<Int(count) {
            let b = p.advanced(by: c * Int(CPU_STATE_MAX))
            out.append((UInt32(bitPattern: b[Int(CPU_STATE_USER)]),
                        UInt32(bitPattern: b[Int(CPU_STATE_SYSTEM)]),
                        UInt32(bitPattern: b[Int(CPU_STATE_IDLE)]),
                        UInt32(bitPattern: b[Int(CPU_STATE_NICE)])))
        }
        return out
    }

    private func tick() {
        tickCount += 1
        var s = Snapshot()
        s.bootTime = bootDate

        // CPU 每核使用率
        let t2 = cpuTicks()
        var usages: [Double] = []
        for c in 0..<min(prevTicks.count, t2.count) {
            let du = Double(t2[c].u &- prevTicks[c].u), ds = Double(t2[c].s &- prevTicks[c].s)
            let di = Double(t2[c].i &- prevTicks[c].i), dn = Double(t2[c].n &- prevTicks[c].n)
            let tot = du + ds + di + dn
            usages.append(tot > 0 ? (du + ds + dn) / tot : 0)
        }
        prevTicks = t2
        s.cpuUsage = usages.isEmpty ? 0 : usages.reduce(0, +) / Double(usages.count)

        // IOReport：每核频率 + GPU + 瞬时各轨
        var cpuChans: [(String, Double, Double)] = []
        var railJoules: Double = 0, cpuJoules: Double = 0, gpuJoules: Double = 0
        if let cur = io.sample() {
            if let prev = prevSample, let d = io.delta(prev, cur) {
                let dchans = io.channels(d)
                let presentRails = Set(dchans.filter { $0.group == "Energy Model" }.map(\.name))
                for ch in dchans {
                    if ch.group == "Energy Model" && includeRail(ch.name, presentRails) {
                        let j = Self.joules(ch.simple, unit: ch.unit)
                        railJoules += j
                        if isCpuRail(ch.name, presentRails) { cpuJoules += j }
                        if isGpuRail(ch.name, presentRails) { gpuJoules += j }
                    }
                    if ch.group == "CPU Stats" || ch.group == "GPU Stats" {
                        var total: Int64 = 0, idle: Int64 = 0, weighted: Double = 0
                        for st in ch.states {
                            total += st.residency
                            if st.name == "IDLE" || st.name == "OFF" || st.name == "DOWN" { idle += st.residency }
                            else { weighted += Double(st.residency) * tables.freq(channel: ch.name, state: st.name) }
                        }
                        let active = total - idle
                        let util = total > 0 ? Double(active) / Double(total) : 0
                        let freq = active > 0 ? weighted / Double(active) : 0
                        if ch.group == "CPU Stats" {
                            if ch.name.range(of: "^[EP]CPU[0-9]{3}$", options: .regularExpression) != nil {
                                cpuChans.append((ch.name, util, freq))
                            }
                        } else {
                            s.gpuUsage = util
                            s.gpuFreq = freq
                        }
                    }
                }
            }
            prevSample = cur
        }
        // 核映射不硬编码 E/P 核数与簇大小：IOReport 每核通道名排序后
        // 与 host_processor_info 的逻辑核顺序（E 在前、P 按簇/核升序）一一对应。
        cpuChans.sort { $0.0 < $1.0 }
        let eCount = cpuChans.filter { $0.0.hasPrefix("E") }.count
        for (pos, c) in cpuChans.enumerated() {
            let use = pos < usages.count ? usages[pos] : c.1
            let label = c.0.hasPrefix("E") ? "E\(pos + 1)" : "P\(pos - eCount + 1)"
            s.cores.append(CoreStat(name: c.0, label: label, usage: use, freq: c.2))
        }
        // 能耗轨累计（焦耳），供 PSTR 缺失时的功率兜底
        let nowD = Date()
        if railJoules > 0 {
            let dt = nowD.timeIntervalSince(lastRailT)
            if dt > 0.2 {
                railWatts = railJoules / dt
                cpuWatts = cpuJoules / dt
                gpuWatts = gpuJoules / dt
            }
            lastRailT = nowD
        }
        s.cpuWatts = cpuWatts; s.gpuWatts = gpuWatts

        // 内存 / 交换
        var stats = vm_statistics64()
        var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &cnt)
            }
        }
        let totalMem = Double(ProcessInfo.processInfo.physicalMemory)
        s.memTotalGB = totalMem / 1e9
        if kr == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size)
            let used = (Double(stats.active_count) + Double(stats.wire_count)
                        + Double(stats.compressor_page_count) - Double(stats.purgeable_count)) * page
            s.memUsedGB = max(0, used) / 1e9
            s.memUsedPct = totalMem > 0 ? max(0, used) / totalMem : 0
            // 活动监视器口径：App=internal-purgeable，缓存=external（文件-backed），空闲不含投机页
            s.memAppGB = max(0, Double(stats.internal_page_count) - Double(stats.purgeable_count)) * page / 1e9
            s.memWiredGB = Double(stats.wire_count) * page / 1e9
            s.memCompGB = Double(stats.compressor_page_count) * page / 1e9
            s.memCachedGB = Double(stats.external_page_count) * page / 1e9
            s.memFreeGB = max(0, Double(stats.free_count) - Double(stats.speculative_count)) * page / 1e9
        }
        var xsw = xsw_usage(); var xsz = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &xsw, &xsz, nil, 0) == 0 {
            s.swapUsedGB = Double(xsw.xsu_used) / 1e9
        }

        // 温度 / 风扇 / 功率（2 秒一档，SMC 调用减半）
        if tickCount % 2 == 0 || !lastSnap.ready {
            let ct = cpuTempKeys.compactMap { smc.read($0) }.filter { $0 > 0 && $0 < 150 }
            let gt = gpuTempKeys.compactMap { smc.read($0) }.filter { $0 > 0 && $0 < 150 }
            s.cpuTemp = ct.isEmpty ? 0 : ct.reduce(0, +) / Double(ct.count)
            s.gpuTemp = gt.isEmpty ? 0 : gt.reduce(0, +) / Double(gt.count)
            s.fans = fanKeys.compactMap { smc.read($0) }
            if let ad = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as NSDictionary? {
                s.adapterWatts = (ad["Watts"] as? NSNumber)?.doubleValue ?? 0
                s.onAC = true
            } else {
                s.onAC = false
            }
            // 功率：PSTR 优先；缺失时电池放电功率兜底，再兜底能耗轨差分（仅 SoC）
            if let p = smc.read("PSTR") {
                s.powerNow = p
            } else if !s.onAC, let bw = batteryWatts() {
                s.powerNow = bw
            } else {
                s.powerNow = railWatts
            }
            s.powerIn = smc.read("PDTR") ?? 0
            // 累计能耗自动刷新：每 60 秒重读一次（开机以来累计值单调增长，无需手动刷新）
            if tickCount % 60 == 0, let wh = readEnergyTotal() { lastEnergy = wh }
            s.energyWh = lastEnergy
            s.vramGB = vramBytes() / 1e9
        } else {
            s.cpuTemp = lastSnap.cpuTemp; s.gpuTemp = lastSnap.gpuTemp; s.fans = lastSnap.fans
            s.powerNow = lastSnap.powerNow; s.powerIn = lastSnap.powerIn
            s.adapterWatts = lastSnap.adapterWatts; s.onAC = lastSnap.onAC
            s.energyWh = lastEnergy
            s.vramGB = lastSnap.vramGB
        }
        // 磁盘：读写字节计数器差分 + 容量
        s.disks = diskSample()
        var sf = statfs()
        if statfs("/", &sf) == 0 {
            let bs = Double(sf.f_bsize)
            s.diskTotalGB = Double(sf.f_blocks) * bs / 1e9
            s.diskAvailGB = Double(sf.f_bavail) * bs / 1e9
            s.diskUsedGB = max(0, s.diskTotalGB - s.diskAvailGB)
        }

        // 网络：getifaddrs AF_LINK 字节计数器差分 + AF_INET 地址
        s.nets = netSample()
        s.netUpBps = s.nets.map(\.upBps).reduce(0, +)
        s.netDownBps = s.nets.map(\.downBps).reduce(0, +)
        s.netConnected = s.nets.contains { !$0.ip.isEmpty }

        // 剩余使用/充满时间：近20秒平均「净功率」（充电−耗电），每10秒更新一次。
        // 净充电>0 → 预计充满 = 未充能量 ÷ 平均净充电；净耗电 → 预计可用 = 剩余能量 ÷ 平均净耗电。
        let etaNow = Date()
        let batt = batteryEnergy()
        if let b = batt {
            netHistory.append((etaNow, b.net))
            s.batteryWh = b.rem
            s.battPct = b.pct
            s.batteryFull = s.onAC && b.toFull < 0.5
        } else {
            // 兜底：读不到电池时用整机功耗当净耗电（仅放电场景有意义）
            netHistory.append((etaNow, s.onAC ? 0 : -s.powerNow))
            s.batteryFull = false
        }
        netHistory.removeAll { etaNow.timeIntervalSince($0.t) > 20 }
        if etaNow.timeIntervalSince(lastEtaCalc) >= 10 {
            lastEtaCalc = etaNow
            let avg = netHistory.isEmpty ? 0 : netHistory.map(\.w).reduce(0, +) / Double(netHistory.count)
            if let b = batt {
                if avg > 0.3, b.toFull > 0.05 {
                    chargeEtaCached = b.toFull / avg * 3600
                    if b.pct < 0.8 {
                        // 电量<80%：显示充至80%的自算时间（80%段近似恒流，线性外推较准）
                        charge80Cached = b.to80 / avg * 3600
                        sysChargeMinCached = nil
                    } else {
                        // 电量≥80%：改用系统自带充满估算（含后段降速）；无效时 App 端回退自算
                        charge80Cached = nil
                        sysChargeMinCached = b.fullMin
                    }
                    etaCached = nil
                } else if avg < -0.3, b.rem > 0 {
                    etaCached = b.rem / -avg * 3600
                    chargeEtaCached = nil; charge80Cached = nil; sysChargeMinCached = nil
                } else if netHistory.count >= 10 {
                    etaCached = nil; chargeEtaCached = nil; charge80Cached = nil; sysChargeMinCached = nil  // 净功率≈0（充满/涓流）
                }
            } else if !s.onAC, avg < -0.3, lastSnap.batteryWh > 0 {
                etaCached = lastSnap.batteryWh / -avg * 3600
                chargeEtaCached = nil; charge80Cached = nil; sysChargeMinCached = nil
            } else if netHistory.count >= 10 {
                etaCached = nil; chargeEtaCached = nil; charge80Cached = nil; sysChargeMinCached = nil
            }
        }
        s.etaSeconds = etaCached
        s.chargeEtaSeconds = chargeEtaCached
        s.charge80Seconds = charge80Cached
        s.sysChargeMin = sysChargeMinCached
        if s.batteryWh == 0 { s.batteryWh = lastSnap.batteryWh }

        s.powerPct = Int(min(999, max(0, s.powerNow / Self.fullScaleWatts * 100)))
        s.ready = true
        lastSnap = s
        DispatchQueue.main.async { self.snap = s }
    }

    /// 电池能量与净功率：rem=剩余Wh，toFull=距充满Wh，to80=距80%Wh，pct=电量比例，net=净功率W（正=净充电，负=净耗电）。
    /// net = Amperage(mA,充电为正) × Voltage(mV)，本身就是「充电功率−耗电功率」的差值。
    private func batteryEnergy() -> (rem: Double, toFull: Double, to80: Double, pct: Double, net: Double, fullMin: Int?)? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var p: Unmanaged<CFMutableDictionary>? = nil
        guard IORegistryEntryCreateCFProperties(svc, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = p?.takeRetainedValue() as NSDictionary? else { return nil }
        let mAh = (d["AppleRawCurrentCapacity"] as? NSNumber)?.doubleValue ?? 0
        let mV = (d["Voltage"] as? NSNumber)?.doubleValue ?? 0
        guard mAh > 0, mV > 0 else { return nil }
        let maxmAh = (d["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (d["NominalChargeCapacity"] as? NSNumber)?.doubleValue ?? mAh
        let mA = (d["Amperage"] as? NSNumber)?.doubleValue ?? 0
        let rem = mAh / 1000.0 * mV / 1000.0
        let toFull = max(0, maxmAh - mAh) / 1000.0 * mV / 1000.0
        let to80 = max(0, 0.8 * maxmAh - mAh) / 1000.0 * mV / 1000.0
        let pct = maxmAh > 0 ? mAh / maxmAh : 0
        let net = mA * mV / 1_000_000.0
        // 系统自带充满估算（分钟）：65535=计算中/不可用，0=已满
        var fullMin: Int? = nil
        if let t = (d["AvgTimeToFull"] as? NSNumber)?.intValue, t > 0, t < 65535 { fullMin = t }
        return (rem, toFull, to80, pct, net, fullMin)
    }

    /// GPU 在用系统内存（Apple Silicon 统一内存）：IOAccelerator PerformanceStatistics
    private func vramBytes() -> Double {
        if vramSvc == 0 {
            guard let m = IOServiceMatching("IOAccelerator") else { return 0 }
            var it: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return 0 }
            var svc = IOIteratorNext(it)
            while svc != 0 {
                var p: Unmanaged<CFMutableDictionary>? = nil
                if IORegistryEntryCreateCFProperties(svc, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let d = p?.takeRetainedValue() as NSDictionary?,
                   (d["PerformanceStatistics"] as? NSDictionary)?["In use system memory"] != nil {
                    vramSvc = svc   // 保留服务，后续直接读属性
                    break
                }
                IOObjectRelease(svc); svc = IOIteratorNext(it)
            }
            IOObjectRelease(it)
        }
        guard vramSvc != 0 else { return 0 }
        var p: Unmanaged<CFMutableDictionary>? = nil
        guard IORegistryEntryCreateCFProperties(vramSvc, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = p?.takeRetainedValue() as NSDictionary?,
              let ps = d["PerformanceStatistics"] as? NSDictionary,
              let v = (ps["In use system memory"] as? NSNumber)?.doubleValue else { return 0 }
        return v
    }

    /// 网络：getifaddrs 的 AF_LINK if_data 字节计数器差分得速率，AF_INET 拿 IPv4。
    /// 保留物理网口（en*）与已获 IPv4 的接口；排除回环及 awdl/llw/anpi/bridge 等虚拟噪声口。
    private func netSample() -> [NetStat] {
        var ifap: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        let now = Date()
        var counters: [String: (up: UInt32, down: UInt32)] = [:]
        var ips: [String: String] = [:]
        var flags: [String: UInt32] = [:]
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let name = String(cString: p.pointee.ifa_name)
            flags[name] = p.pointee.ifa_flags
            if let addr = p.pointee.ifa_addr {
                let fam = addr.pointee.sa_family
                if fam == UInt8(AF_LINK), let d = p.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    counters[name] = (d.pointee.ifi_obytes, d.pointee.ifi_ibytes)
                } else if fam == UInt8(AF_INET) {
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        _ = inet_ntop(AF_INET, &sin.pointee.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                    }
                    ips[name] = String(cString: buf)
                }
            }
            cur = p.pointee.ifa_next
        }
        let noise = ["awdl", "llw", "anpi", "bridge", "gif", "stf", "lo"]
        var out: [NetStat] = []
        for (name, c) in counters {
            if (flags[name] ?? 0) & UInt32(IFF_LOOPBACK) != 0 { continue }
            let ip = ips[name] ?? ""
            if noise.contains(where: { name.hasPrefix($0) }) { continue }
            // en1–en6 等多为闲置雷电桥接口：无 IPv4 且无流量的不展示，避免刷屏
            if ip.isEmpty {
                if let prev = prevNetBytes[name] {
                    let idle = c.up == prev.up && c.down == prev.down
                    if idle { continue }
                } else {
                    continue  // 首次采样无历史，无 IP 的先不显示，有流量后自然出现
                }
            }
            var up = 0.0, down = 0.0
            var upAcc: UInt64 = 0, downAcc: UInt64 = 0
            if let prev = prevNetBytes[name] {
                let du = UInt64(c.up &- prev.up), dd = UInt64(c.down &- prev.down)
                upAcc = prev.upAcc &+ du
                downAcc = prev.downAcc &+ dd
                let dt = now.timeIntervalSince(prev.t)
                if dt > 0.05 {
                    up = Double(du) / dt
                    down = Double(dd) / dt
                }
            }
            prevNetBytes[name] = (c.up, c.down, now, upAcc, downAcc)
            out.append(NetStat(name: name, ip: ip, upBps: up, downBps: down, upTotal: upAcc, downTotal: downAcc))
        }
        return out.sorted { a, b in
            if a.name == "en0" { return true }
            if b.name == "en0" { return false }
            return a.name < b.name
        }
    }

    /// IOBlockStorageDriver 的 Bytes (Read/Write) 是开机以来累计字节，差分得速度
    private func diskSample() -> [DiskStat] {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        let now = Date()
        var out: [DiskStat] = []
        var svc = IOIteratorNext(iter)
        while svc != 0 {
            defer { IOObjectRelease(svc); svc = IOIteratorNext(iter) }
            var props: Unmanaged<CFMutableDictionary>? = nil
            guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let d = props?.takeRetainedValue() as NSDictionary?,
                  let st = d["Statistics"] as? NSDictionary else { continue }
            let r = (st["Bytes (Read)"] as? NSNumber)?.int64Value ?? 0
            let w = (st["Bytes (Write)"] as? NSNumber)?.int64Value ?? 0
            // 找整盘介质子设备拿 BSD 名与容量
            var bsd = "", size: Double = 0, mediaProduct = ""
            var child: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(svc, kIOServicePlane, &child) == KERN_SUCCESS {
                var c = IOIteratorNext(child)
                while c != 0 {
                    var cp: Unmanaged<CFMutableDictionary>? = nil
                    if IORegistryEntryCreateCFProperties(c, &cp, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let cd = cp?.takeRetainedValue() as NSDictionary?,
                       let whole = cd["Whole"] as? NSNumber, whole.boolValue,
                       let name = cd["BSD Name"] as? String {
                        bsd = name
                        size = Double((cd["Size"] as? NSNumber)?.int64Value ?? 0) / 1e9
                        mediaProduct = (cd["Product Name"] as? String)?
                            .trimmingCharacters(in: .whitespaces) ?? ""
                    }
                    IOObjectRelease(c)
                    c = IOIteratorNext(child)
                }
                IOObjectRelease(child)
            }
            guard !bsd.isEmpty else { continue }
            var rbps: Double = 0, wbps: Double = 0
            if let prev = prevDiskBytes[bsd] {
                let dt = now.timeIntervalSince(prev.t)
                if dt > 0.05 {
                    rbps = max(0, Double(r &- prev.r)) / dt
                    wbps = max(0, Double(w &- prev.w)) / dt
                }
            }
            prevDiskBytes[bsd] = (r, w, now)
            let product = (d["Product Name"] as? String) ?? (mediaProduct.isEmpty ? "内置/外接磁盘" : mediaProduct)
            out.append(DiskStat(name: bsd, product: product, sizeGB: size, readBps: rbps, writeBps: wbps))
        }
        // 内置盘在前，其余按名排序；过滤无活动的虚拟盘（保留有读写的）
        return out.sorted { a, b in
            if a.name == "disk0" { return true }
            if b.name == "disk0" { return false }
            return a.name < b.name
        }
    }

}
