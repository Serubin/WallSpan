// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Darwin
import Foundation

/// What the system says about the background agent's process and the binary it runs, so an
/// agent that predates an in-place upgrade can be told from one that does not.
enum AgentProcess {
    /// When `pid` started, from `KERN_PROC_PID`; nil when it is gone or unreadable.
    static func startTime(pid: Int) -> Date? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == Int32(pid) else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec)
                    + TimeInterval(start.tv_usec) / 1_000_000)
    }

    /// The binary's modification time, symlinks resolved so a Homebrew link is the file.
    static func modified(_ url: URL) -> Date? {
        let resolved = url.resolvingSymlinksInPath()
        return (try? FileManager.default.attributesOfItem(atPath: resolved.path))?[.modificationDate]
            as? Date
    }
}
