import Darwin
import Foundation

/// Exact provider-submission gate. A missing receipt is different from a
/// corrupt/inaccessible one, and not proof a still-running uploader has ended.
enum DigitalHumanRetalkReceipt {
    enum Disposition: Equatable { case absent, terminal, uncertain }

    static func disposition(directory: URL) -> Disposition {
        var folder = stat()
        guard directory.path.withCString({ Darwin.lstat($0, &folder) }) == 0,
              folder.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              folder.st_uid == getuid(), folder.st_mode & 0o077 == 0
        else { return .uncertain }
        let path = directory.appendingPathComponent("videoretalk-receipt.json")
        var file = stat()
        let (rc, code) = path.path.withCString { ptr -> (Int32, Int32) in
            let rc = Darwin.lstat(ptr, &file)
            return (rc, errno)
        }
        if rc != 0 { return code == ENOENT ? .absent : .uncertain }
        guard file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              file.st_uid == getuid(), file.st_mode & 0o077 == 0,
              file.st_size > 0, file.st_size <= 4096,
              let bytes = try? Data(contentsOf: path), bytes.count == Int(file.st_size),
              let obj = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let task = obj["task_id"] as? String, UUID(uuidString: task) != nil,
              let state = obj["state"] as? String, ["FAILED", "CANCELED"].contains(state)
        else { return .uncertain }
        return .terminal
    }

    static func permitsFreshRetry(_ disposition: Disposition, requireLocalEnd: Bool, localEnded: Bool) -> Bool {
        switch disposition {
        case .terminal: return true // terminal does not imply no charge
        case .absent: return !requireLocalEnd || localEnded
        case .uncertain: return false
        }
    }
}
