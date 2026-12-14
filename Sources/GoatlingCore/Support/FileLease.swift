import Foundation
import Darwin

/// A kernel lock is released even by SIGKILL. The on-disk PID is diagnostic only:
/// PID reuse and sandbox restrictions make kill(pid, 0) unsuitable for ownership.
final class FileLease: @unchecked Sendable {
    let url: URL
    let descriptor: Int32
    let recovered: Bool
    static let processStarted: Date = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 {
            let start = info.kp_proc.p_un.__p_starttime
            return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
        }
        // Restricted seats may deny process inspection; the kernel lock remains authoritative.
        return Date()
    }()
    private init(url: URL, descriptor: Int32, recovered: Bool) {
        self.url = url; self.descriptor = descriptor; self.recovered = recovered
    }
    static func acquire(_ url: URL) throws -> FileLease {
        for _ in 0..<4 {
            let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd); throw GoatlingError.invalid("Another running Goatling job owns \(url.lastPathComponent).")
            }
            var opened = stat(), named = stat()
            guard fstat(fd, &opened) == 0, lstat(url.path, &named) == 0,
                  opened.st_ino == named.st_ino, opened.st_dev == named.st_dev else {
                close(fd); continue
            }
            let recovered = opened.st_size > 0 || opened.st_mtimespec.tv_sec < Int(Date().timeIntervalSince1970) - 1
            let data = Data("{\"pid\":\(getpid()),\"started\":\(processStarted.timeIntervalSince1970)}\n".utf8)
            guard ftruncate(fd, 0) == 0 else { close(fd); throw POSIXError(.EIO) }
            let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            guard count == data.count, fsync(fd) == 0 else { close(fd); throw POSIXError(.EIO) }
            return FileLease(url: url, descriptor: fd, recovered: recovered)
        }
        throw GoatlingError.invalid("Export reservation changed; try again.")
    }
    deinit {
        // Unlink while holding the lock. A waiter checks inode identity after acquiring.
        _ = unlink(url.path)
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
