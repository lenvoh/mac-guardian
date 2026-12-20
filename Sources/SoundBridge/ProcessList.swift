import Foundation

/// Lists running processes by exact name without spawning `pgrep`.
enum ProcessList {
    static func pids(of name: String) -> [Int] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let capacity = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = size
        guard sysctl(&mib, UInt32(mib.count), &procs, &actualSize, nil, 0) == 0 else { return [] }
        let count = min(capacity, actualSize / MemoryLayout<kinfo_proc>.stride)
        var result: [Int] = []
        for index in 0..<count {
            let proc = procs[index]
            var comm = proc.kp_proc.p_comm
            let commBytes = MemoryLayout.size(ofValue: comm)
            let commName = withUnsafePointer(to: &comm) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: commBytes) {
                    String(cString: $0)
                }
            }
            if commName == name {
                result.append(Int(proc.kp_proc.p_pid))
            }
        }
        return result
    }

    static func isAlive(_ pid: Int) -> Bool {
        if Darwin.kill(Int32(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    @discardableResult
    static func sendSignal(_ pid: Int, _ signal: Int32) -> Bool {
        if Darwin.kill(Int32(pid), signal) == 0 { return true }
        return errno == ESRCH ? false : false
    }
}
