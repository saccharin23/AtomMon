// atommon-helper — AtomMon 自带特权助手（root LaunchDaemon，com.kwartje.atommon.helper）
// 职责：仅当 AtomMon 的租约有效时置 pmset disablesleep=1（合盖不休眠）；
// 租约过期 / 进程死亡 / 校验失败 / 电池低于底线 → 恢复 disablesleep=0。
// 不依赖任何第三方助手；由 install.sh 从本源码构建并安装。
//
// 安全设计（逐条对应 macos-root-daemon 规范）：
//  · 租约文件：lstat 常规文件 + O_NOFOLLOW_ANY + fstat uid/权限校验，任一失败即视为无效。
//  · expiry 用墙钟：机器睡眠期间也要过期；有效 expiry 钳制到 min(expiry, now+120)，
//    同时防篡改续命与时钟回拨（不要把这个钳制当冗余删掉）。
//  · 电池底线在 root 侧独立生效：低于 20% 且未接电源时无条件释放，租约说了不算。
//  · 每条失败路径都走向「释放」（允许休眠），没有任何路径为了好看而保持特权状态。
//  · pmset 用固定绝对路径 + 字面参数，Process 捕获 rc/stderr，写后回读，失败重试一次。
//  · 日志失败绝不阻塞安全动作：丢行继续跑。
import Foundation
import IOKit

let O_NOFOLLOW_ANY: Int32 = 0x20000000
let batteryFloor = 20   // %，root 侧硬底线

// MARK: - 日志（root 拥有、防符号链接、防 FIFO 阻塞）

let logFD: Int32 = {
    var rp = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath("/var/log", &rp) != nil else { return -1 }   // /var → /private/var
    let path = String(cString: rp) + "/atommon-helper.log"
    var st = stat()
    if lstat(path, &st) == 0 && (st.st_mode & S_IFMT) != S_IFREG { return -1 }
    let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW_ANY, 0o640)
    guard fd >= 0 else { return -1 }
    var st2 = stat()
    if fstat(fd, &st2) != 0 || (st2.st_mode & S_IFMT) != S_IFREG || st2.st_uid != 0 {
        close(fd); return -1
    }
    return fd
}()

func logLine(_ s: String) {
    guard logFD >= 0 else { return }   // 日志失败不阻塞安全动作
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = df.string(from: Date()) + " " + s + "\n"
    line.withCString { _ = write(logFD, $0, strlen($0)) }
}

// MARK: - 状态读取（无需特权）

func sleepDisabled() -> Bool {
    let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard e != 0 else { return false }
    defer { IOObjectRelease(e) }
    guard let cf = IORegistryEntryCreateCFProperty(e, "SleepDisabled" as CFString, kCFAllocatorDefault, 0) else {
        return false
    }
    return (cf.takeRetainedValue() as? NSNumber)?.boolValue ?? false
}

/// (电量%, 是否接电源)；读不到时返回 nil（按保守处理：不释放，但也不新置位）
func batteryState() -> (Int, Bool)? {
    let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard e != 0 else { return nil }
    defer { IOObjectRelease(e) }
    var p: Unmanaged<CFMutableDictionary>? = nil
    guard IORegistryEntryCreateCFProperties(e, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let d = p?.takeRetainedValue() as NSDictionary?,
          let cap = (d["CurrentCapacity"] as? NSNumber)?.intValue else { return nil }
    let ac = (d["ExternalConnected"] as? NSNumber)?.boolValue ?? true
    return (cap, ac)
}

// MARK: - 租约校验

func leaseValid() -> Bool {
    let path = BuildConfig.leasePath
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
    let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var st2 = stat()
    guard fstat(fd, &st2) == 0,
          (st2.st_mode & S_IFMT) == S_IFREG,
          st2.st_uid == BuildConfig.expectedUid,
          (st2.st_mode & 0o022) == 0 else { return false }   // 组/其他可写即拒绝
    var buf = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &buf, buf.count)
    guard n > 0, n < buf.count,
          let obj = try? JSONSerialization.jsonObject(with: Data(buf[0..<n])) as? [String: Any],
          (obj["v"] as? NSNumber)?.intValue == 1,
          (obj["armed"] as? NSNumber)?.boolValue == true,
          (obj["buildSha"] as? String) == BuildConfig.helperSha,
          let pid = (obj["pid"] as? NSNumber)?.intValue, pid > 0,
          let expiry = (obj["expiry"] as? NSNumber)?.doubleValue else { return false }
    // 写租约的进程必须活着
    guard kill(pid_t(pid), 0) == 0 || errno == EPERM else { return false }
    let now = Date().timeIntervalSince1970
    // 墙钟 expiry + 钳制到 now+120：防篡改续命，也防时钟回拨任意延长租约。
    let effective = min(expiry, now + 120)
    return now < effective
}

// MARK: - 特权写入（固定路径 + 字面参数 + 回读 + 重试一次）

func applySleepDisabled(_ want: Bool) {
    for attempt in 1...2 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-a", "disablesleep", want ? "1" : "0"]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        do { try p.run() } catch {
            logLine("pmset exec failed: \(error)")
            continue
        }
        p.waitUntilExit()
        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let got = sleepDisabled()
        if got == want {
            logLine("applied disablesleep=\(want ? 1 : 0) (attempt \(attempt))")
            return
        }
        logLine("pmset rc=\(p.terminationStatus) stderr=\(errStr.trimmingCharacters(in: .whitespacesAndNewlines)) readback=\(got) want=\(want) attempt=\(attempt)")
    }
    logLine("FAILED to apply disablesleep=\(want) after retry")
}

// MARK: - 主循环（1s 一拍：置位延迟 ≤1s，释放上界 ≈ TTL10+1s）

logLine("start sha=\(BuildConfig.helperSha.prefix(12)) lease=\(BuildConfig.leasePath) uid=\(BuildConfig.expectedUid) floor=\(batteryFloor)% euid=\(geteuid())")

func tick() {
    var want = leaseValid()
    if want, let (cap, ac) = batteryState(), !ac, cap < batteryFloor {
        logLine("battery \(cap)% < floor \(batteryFloor)% on battery: force release")
        want = false
    }
    if sleepDisabled() != want {
        applySleepDisabled(want)
    }
}

tick()   // 启动即对账：无租约时清掉上次运行残留的 disablesleep=1
let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
timer.schedule(deadline: .now() + 1, repeating: 1.0)
timer.setEventHandler { tick() }
timer.resume()
dispatchMain()
