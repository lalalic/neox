import AVFoundation
import CryptoKit
import Foundation

/// Private, paired-node execution. Only selected media and the bundled engine
/// are sent to the configured Worknode; no public upload or remote API charge.
actor DigitalHumanRemoteRunner {
    private let execute: @Sendable (String) async throws -> String
    init(execute: (@Sendable (String) async throws -> String)? = nil) {
        if let execute { self.execute = execute }
        else { self.execute = { command in try await NeoYNodeService().execute(command) } }
    }
    private let chunkSize = 196_608
    private let limit = 128 * 1024 * 1024

    private struct Envelope: Decodable { let result: String }
    private struct Receipt: Decodable {
        let exitCode: Int
        let stdout: String
        let stderr: String
    }

    private func invoke(_ command: String) async throws -> Data {
        let result = try await execute("invoke work " + command)
        return Data(try JSONDecoder().decode(Envelope.self, from: Data(result.utf8)).result.utf8)
    }

    private func shell(_ command: String) async throws -> String {
        let receipt = try JSONDecoder().decode(Receipt.self, from: await invoke("exec -- run -- " + command))
        guard receipt.exitCode == 0 else {
            throw DigitalHumanError.message("Worknode command failed: " + String(receipt.stderr.suffix(500)))
        }
        return receipt.stdout
    }

    private nonisolated func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func upload(_ url: URL, to dest: String) async throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256(), total = 0
        while let data = try file.read(upToCount: chunkSize), !data.isEmpty {
            try Task.checkCancellation()
            total += data.count
            guard total <= limit else { throw DigitalHumanError.message("素材超过128 MiB限制") }
            hash.update(data: data)
            let verb = total == data.count ? "write" : "append"
            let receipt = try await invoke("fs -- \(verb) \(quote(dest + ".b64")) -- \(data.base64EncodedString())")
            guard let result = try JSONSerialization.jsonObject(with: receipt) as? [String: Any],
                  (result["bytesWritten"] as? Int) == data.base64EncodedString().utf8.count else {
                throw DigitalHumanError.message("Worknode transfer receipt incomplete")
            }
        }
        guard total > 0 else { throw DigitalHumanError.message("素材文件为空") }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let remote = try await shell("umask 077; /usr/bin/base64 -D -i \(quote(dest + ".b64")) -o \(quote(dest)) && /usr/bin/shasum -a 256 \(quote(dest))")
        guard remote.split(separator: " ").first.map(String.init) == checksum else { throw DigitalHumanError.message("Worknode素材校验失败") }
        _ = try await shell("rm -f \(quote(dest + ".b64"))")
        return checksum
    }

    private func download(from src: String, to output: URL) async throws {
        let info = try await shell("wc -c < \(quote(src)); /usr/bin/shasum -a 256 \(quote(src))")
        let fields = info.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, let size = Int(fields[0]), size > 0, size <= 256 * 1024 * 1024 else {
            throw DigitalHumanError.message("Worknode output size invalid")
        }
        let expected = String(fields[1])
        let partial = output.appendingPathExtension("partial")
        _ = FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let file = try FileHandle(forWritingTo: partial)
        var complete = false
        defer {
            try? file.close()
            if !complete { try? FileManager.default.removeItem(at: partial) }
        }
        var hash = SHA256(), offset = 0
        while offset < size {
            try Task.checkCancellation()
            let count = min(chunkSize, size - offset)
            let encoded = try await shell("/bin/dd if=\(quote(src)) bs=\(chunkSize) skip=\(offset / chunkSize) count=1 2>/dev/null | /usr/bin/base64")
            guard let data = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters),
                  data.count == count else { throw DigitalHumanError.message("Worknode output transfer incomplete") }
            try file.write(contentsOf: data)
            hash.update(data: data); offset += data.count
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected else {
            throw DigitalHumanError.message("Worknode output checksum mismatch")
        }
        try file.close()
        if FileManager.default.fileExists(atPath: output.path) {
            _ = try FileManager.default.replaceItemAt(output, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: output)
        }
        complete = true
    }

    private func localCommand(_ executable: URL, _ arguments: [String], log: URL, timeout: TimeInterval, label: String = "口型分析") async throws {
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        process.arguments = arguments
        _ = FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard Date() < deadline else { throw DigitalHumanError.message(label + "超时") }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0 else { throw DigitalHumanError.message(label + "失败，请查运行日志") }
    }

    private struct NormalizationReceipt: Decodable {
        struct Artifact: Decodable { let sha256: String; let bytes: Int }
        let profile: String; let video: Artifact; let voice: Artifact
    }
    private func normalize(video: URL, voice: URL, directory: URL) async throws -> (URL, URL, NormalizationReceipt) {
        guard let script = Bundle.main.url(forResource: "neo_dh_media", withExtension: "py") else {
            throw DigitalHumanError.message("缺少共享素材标准化程序")
        }
        // Use the same Python module as every cloud runner. It selects the
        // installed FFmpeg tools and verifies codec, dimensions, duration and bytes.
        guard let python = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
                .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw DigitalHumanError.message("找不到 Python 3") }
        try await localCommand(URL(fileURLWithPath: python),
                               [script.path, video.path, voice.path, directory.path],
                               log: directory.appendingPathComponent("normalization.log"),
                               timeout: 900, label: "素材标准化")
        let root = directory.appendingPathComponent("normalized", isDirectory: true)
        let receiptURL = root.appendingPathComponent("receipt.json")
        let data = try Data(contentsOf: receiptURL)
        guard data.count <= 8192 else { throw DigitalHumanError.message("素材标准化回执无效") }
        let receipt = try JSONDecoder().decode(NormalizationReceipt.self, from: data)
        let v = root.appendingPathComponent("video.mp4"), a = root.appendingPathComponent("voice.mp3")
        func valid(_ url: URL, _ artifact: NormalizationReceipt.Artifact) -> Bool {
            guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let size = info[.size] as? NSNumber, size.intValue == artifact.bytes,
                  (1...limit).contains(artifact.bytes), artifact.sha256.count == 64,
                  artifact.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return false }
            return true
        }
        guard receipt.profile == "playground-h264-720p25-mp3-mono16k48-v1",
              valid(v, receipt.video), valid(a, receipt.voice) else {
            throw DigitalHumanError.message("素材标准化回执不匹配")
        }
        return (v, a, receipt)
    }

    private func makeMayaCues(voice: URL, directory: URL) async throws -> URL {
        let tools = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".neo/data/app/digital-human/gnm-maya-tools/Rhubarb-Lip-Sync-1.14.0-macOS/rhubarb")
        guard FileManager.default.isExecutableFile(atPath: tools.path) else { throw DigitalHumanError.message("GNM-Maya Rhubarb 1.14 尚未安装") }
        let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let ffmpeg else { throw DigitalHumanError.message("找不到 ffmpeg") }
        let wav = directory.appendingPathComponent("rhubarb-voice.wav"), cues = directory.appendingPathComponent("cues.json")
        try await localCommand(URL(fileURLWithPath: ffmpeg), ["-nostdin","-loglevel","error","-y","-i",voice.path,"-ar","16000","-ac","1","-c:a","pcm_s16le",wav.path],
                               log: directory.appendingPathComponent("rhubarb-ffmpeg.log"), timeout: 60)
        try await localCommand(tools, ["-r","phonetic","--threads","1","-f","json","-o",cues.path,wav.path],
                               log: directory.appendingPathComponent("rhubarb.log"), timeout: 150)
        return cues
    }

    private func basePath() async throws -> String {
        let home = try await shell("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard home.hasPrefix("/"), !home.contains("\n") else { throw DigitalHumanError.message("Worknode home invalid") }
        return home + "/.neo/data/app/digital-human"
    }

    private nonisolated func valid(_ id: String) -> Bool {
        id.range(of: "^r-[0-9]{4}-[0-9]{6}-[0-9a-f]{4}$", options: .regularExpression) != nil
    }

    /// Reattach to the exact private remote run; never upload or launch.
    func resume(id: String, output: URL) async throws -> String {
        guard valid(id) else { throw DigitalHumanError.message("Invalid run id") }
        let base = try await basePath()
        return try await observe(remote: base + "/gnm-runs/" + id, output: output)
    }

    private func observe(remote: String, output: URL) async throws -> String {
        do { return try await waitForResult(remote: remote, output: output) }
        catch {
            if Task.isCancelled {
                _ = try? await Task.detached { try await self.shell("touch \(self.quote(remote + "/cancel"))") }.value
            }
            throw error
        }
    }

    private func waitForResult(remote: String, output: URL) async throws -> String {
        let deadline = Date().addingTimeInterval(1_020)
        var errors = 0
        while Date() < deadline {
            do {
                try Task.checkCancellation()
                let state = try await shell("test -d \(quote(remote)) || exit 1; if test -f \(quote(remote + "/status")); then cat \(quote(remote + "/status")); else printf pending; fi")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if state == "0" {
                    try await download(from: remote + "/result.mp4", to: output)
                    return (try? await shell("cat \(quote(remote + "/result.json"))")) ?? "Worknode result checksum verified"
                }
                if state != "pending" {
                    let log = (try? await shell("tail -n 6 \(quote(remote + "/run.log"))")) ?? "exit " + state
                    throw DigitalHumanRemoteTerminal(message: "Worknode task failed: " + String(log.suffix(700)))
                }
                errors = 0
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch let error as DigitalHumanRemoteTerminal {
                throw error
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                errors += 1
                // Keep the receipt/result intact on a network outage. A later
                // explicit resume can query the same task after reconnect.
                if errors >= 8 { throw DigitalHumanError.message("Worknode 连接或下载中断；可恢复取回原任务，不会重新运行。") }
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        throw DigitalHumanError.message("Worknode 暂未返回结束回执；可恢复查询原任务。")
    }

    func run(id: String, video: URL, voice: URL, output: URL, engine: URL, supervisor: URL, maya: Bool = false, ownerEngine: String? = nil) async throws -> String {
        guard valid(id) else { throw DigitalHumanError.message("Invalid run id") }
        if let engine = ownerEngine, engine.range(of: "^personal-[a-z0-9-]{1,48}$", options: .regularExpression) == nil {
            throw DigitalHumanError.message("Invalid owner-local runner id")
        }
        let local = output.deletingLastPathComponent()
        let (visual, narration, normalized) = try await normalize(video: video, voice: voice, directory: local)
        let cues = maya ? try await makeMayaCues(voice: narration, directory: local) : nil
        let base = try await basePath()
        let runtime = base + "/gnm-runtime-v1"
        let remote = base + "/gnm-runs/" + id
        if let ownerEngine {
            _ = try await shell("test -f \(quote(runtime + "/owner-engines/" + ownerEngine + "/run.py"))")
        }
        _ = try await shell("umask 077; test -f \(quote(runtime + "/ready")) && mkdir -p \(quote(base + "/gnm-runs")) && mkdir \(quote(remote))")
        guard try await upload(visual, to: remote + "/video.mp4") == normalized.video.sha256,
              try await upload(narration, to: remote + "/voice.mp3") == normalized.voice.sha256 else {
            throw DigitalHumanError.message("标准化素材传输后的校验不匹配")
        }
        _ = try await upload(engine, to: remote + "/engine.py")
        _ = try await upload(supervisor, to: remote + "/job.py")
        if let cues { _ = try await upload(cues, to: remote + "/cues.json") }
        try Task.checkCancellation()
        let videoName = "video.mp4", voiceName = "voice.mp3"
        let mode = ownerEngine.map { " personal " + quote($0) } ?? (maya ? " maya" : "")
        let launch = "set -e; cd \(quote(remote)); umask 077; nohup \(quote(runtime + "/venv/bin/python")) job.py \(quote(runtime)) \(quote(videoName)) \(quote(voiceName))\(mode) > supervisor.log 2>&1 </dev/null &"
        let receipt = output.deletingLastPathComponent().appendingPathComponent("worknode-attempt")
        try Data(id.utf8).write(to: receipt, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receipt.path)
        try Task.checkCancellation()
        // The response may be lost even after launch. Always check only
        // this exact remote ID; never retry the shell launch.
        _ = try? await shell(launch)
        return try await observe(remote: remote, output: output)
    }
}

struct DigitalHumanRemoteTerminal: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
