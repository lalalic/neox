import Foundation

@main struct ReceiptGateFixture {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("retalk-receipt-fixture-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("run")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let path = dir.appendingPathComponent("videoretalk-receipt.json")
        typealias Gate = DigitalHumanRetalkReceipt
        precondition(Gate.disposition(directory: root.appendingPathComponent("missing")) == .uncertain)
        precondition(Gate.disposition(directory: dir) == .absent)
        precondition(!Gate.permitsFreshRetry(.absent, requireLocalEnd: true, localEnded: false))
        precondition(Gate.permitsFreshRetry(.absent, requireLocalEnd: true, localEnded: true))
        precondition(Gate.permitsFreshRetry(.absent, requireLocalEnd: false, localEnded: false))
        try fm.createSymbolicLink(at: path, withDestinationURL: root.appendingPathComponent("missing"))
        precondition(Gate.disposition(directory: dir) == .uncertain)
        try fm.removeItem(at: path)
        func write(_ state: String, task: String? = nil, mode: Int = 0o600) throws {
            var data = ["state":state]; if let task { data["task_id"] = task }
            try JSONSerialization.data(withJSONObject:data).write(to:path,options:.atomic)
            try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:path.path)
        }
        let id=UUID().uuidString
        try write("submitting")
        precondition(Gate.disposition(directory:dir) == .uncertain)
        try write("uncertain")
        precondition(Gate.disposition(directory:dir) == .uncertain)
        try write("FAILED")
        precondition(Gate.disposition(directory:dir) == .uncertain)
        try write("FAILED",task:id,mode:0o644)
        precondition(Gate.disposition(directory:dir) == .uncertain)
        try write("RUNNING",task:id)
        precondition(Gate.disposition(directory:dir) == .uncertain)
        try write("FAILED",task:id)
        precondition(Gate.disposition(directory:dir) == .terminal)
        try write("CANCELED",task:id)
        precondition(Gate.disposition(directory:dir) == .terminal)
        precondition(Gate.permitsFreshRetry(.terminal,requireLocalEnd:true,localEnded:false))
        precondition(!Gate.permitsFreshRetry(.uncertain,requireLocalEnd:false,localEnded:true))
        print("PASS 14 Retalk receipt/retry gates: only exact terminal or true absence plus known local end")
    }
}
