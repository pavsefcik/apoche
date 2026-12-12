import Darwin
import Foundation

/// Resident memory per process tree (main process + its helper processes such
/// as CEF or Cineware). Uses libproc, so no elevated privileges are needed.
enum ProcessMemory {
    static func totals(forRoots roots: [pid_t]) -> [pid_t: UInt64] {
        guard !roots.isEmpty else { return [:] }

        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.size * pids.count))
        guard count > 0 else { return [:] }

        var children: [pid_t: [pid_t]] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            let parent = parentPID(of: pid)
            if parent > 0 { children[parent, default: []].append(pid) }
        }

        var result: [pid_t: UInt64] = [:]
        for root in roots {
            var total = residentBytes(of: root)
            var queue = children[root] ?? []
            while let child = queue.popLast() {
                total += residentBytes(of: child)
                queue.append(contentsOf: children[child] ?? [])
            }
            result[root] = total
        }
        return result
    }

    private static func residentBytes(of pid: pid_t) -> UInt64 {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
        return info.pti_resident_size
    }

    private static func parentPID(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }

    static func format(_ bytes: UInt64) -> String {
        guard bytes > 0 else { return "\u{2013}" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: Int64(bytes))
    }
}
