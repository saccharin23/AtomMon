import Cocoa
import SwiftUI

// 布局沙盒：用模拟机型（6/10/12/20/28/38 核，0/1/2 风扇）离屏渲染主窗口，检查布局是否紧凑
struct FakeCase {
    let name: String
    let cores: Int
    let fans: Int
}

func makeSnap(_ c: FakeCase) -> Snapshot {
    var s = Snapshot()
    s.cpuUsage = 0.23
    s.memUsedPct = 0.58
    s.memUsedGB = 20.6
    s.memTotalGB = 64
    s.swapUsedGB = 0.01
    s.memAppGB = 18.8
    s.memWiredGB = 3.4
    s.memCompGB = 4.8
    s.memCachedGB = 6.2
    s.memFreeGB = 2
    s.gpuUsage = 0.41
    s.gpuFreq = 612
    s.vramGB = 1.2
    s.gpuWatts = 2.4
    s.cpuWatts = 6.8
    s.cpuTemp = 52.3
    s.gpuTemp = 49.8
    s.fans = (0..<c.fans).map { i in i == 0 ? 1780 : 1620 }
    s.powerNow = 21.4
    s.powerIn = 23.9
    s.adapterWatts = 100
    s.onAC = true
    s.energyWh = 72.5
    s.batteryWh = 44.2
    s.battPct = 0.78
    s.bootTime = Date(timeIntervalSince1970: Date().timeIntervalSince1970 - 7200)
    s.ready = true
    // CPU 核：E 核 + P 核
    let eCount = max(2, min(c.cores / 3, 4))
    let pCount = c.cores - eCount
    var cores: [CoreStat] = []
    for i in 0..<eCount {
        cores.append(CoreStat(name: "ECPU0\(i)", label: "E\(i + 1)", usage: 0.22 + Double(i) * 0.03, freq: 2280))
    }
    for i in 0..<pCount {
        cores.append(CoreStat(name: "PCPU\(i)", label: "P\(i + 1)", usage: 0.10 + Double(i % 5) * 0.05, freq: 3100))
    }
    s.cores = cores
    // 磁盘 / 网络
    s.disks = [
        DiskStat(name: "disk0", product: "内置/外接磁盘", sizeGB: 1001, readBps: 5.2e6, writeBps: 1.4e5),
    ]
    s.diskTotalGB = 995; s.diskUsedGB = 133; s.diskAvailGB = 862
    s.nets = [NetStat(name: "en0", ip: "172.29.48.142", upBps: 21000, downBps: 7000, upTotal: 47_200_000, downTotal: 9_500_000)]
    s.netUpBps = 21000; s.netDownBps = 7000; s.netConnected = true
    return s
}

let cases: [FakeCase] = [
    FakeCase(name: "c06_0fan", cores: 6, fans: 0),
    FakeCase(name: "c08_1fan", cores: 8, fans: 1),
    FakeCase(name: "c10_2fan", cores: 10, fans: 2),
    FakeCase(name: "c12_2fan", cores: 12, fans: 2),
    FakeCase(name: "c20_2fan", cores: 20, fans: 2),
    FakeCase(name: "c28_2fan", cores: 28, fans: 2),
    FakeCase(name: "c38_2fan", cores: 38, fans: 2),
]

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let prefs = Prefs()
let login = LoginItem()
let sampler = Sampler()

DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    for c in cases {
        let snap = makeSnap(c)
        let size = NSSize(width: 940, height: 720)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.backgroundColor = .windowBackgroundColor
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MainView(sampler: sampler, prefs: prefs, login: login, preview: snap))
        host.frame = NSRect(origin: .zero, size: size)
        w.contentView = host
        w.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        // 让 SwiftUI 完成至少两轮布局（preference 回调是异步的），measured 高度才就位
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        // 重新按真实内容高度布局一次，确保截到完整高度
        host.frame = NSRect(x: 0, y: 0, width: 940, height: max(fit.height, 200))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "layout_\(c.name).png"))
        }
        print("\(c.name): cores=\(c.cores) fans=\(c.fans) fitted=\(Int(fit.width))x\(Int(fit.height))")
    }
    exit(0)
}
app.run()
