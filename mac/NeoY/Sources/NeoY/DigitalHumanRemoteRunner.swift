import AVFoundation
import CryptoKit
import Foundation

/// Private, paired-node execution. Only selected media and the bundled engine
/// are sent to the configured Worknode; no public upload or remote API charge.
actor DigitalHumanRemoteRunner {
    private let node = NeoYNodeService()
    private let chunkSize = 196_608
    private let limit = 128 * 1024 * 1024

    private struct Envelope: Decodable { let result: String }
    private struct Receipt: Decodable {
        let exitCode: Int
        let stdout: String
        let stderr: String
    }

    private func invoke(_ command: String) async throws -> Data {
        let result = try await node.execute("invoke work " + command)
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
        try FileManager.default.moveItem(at: partial, to: output)
        complete = true
    }

    private func localCommand(_ executable: URL, _ arguments: [String], log: URL, timeout: TimeInterval) async throws {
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
                guard Date() < deadline else { throw DigitalHumanError.message("口型分析超时") }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0 else { throw DigitalHumanError.message("口型分析失败，请查运行日志") }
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

    func run(id: String, video: URL, voice: URL, output: URL, engine: URL, supervisor: URL, maya: Bool = false, ownerEngine: String? = nil) async throws -> String {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
            throw DigitalHumanError.message("Invalid run id")
        }
        if let engine = ownerEngine, engine.range(of: "^personal-[a-z0-9-]{1,48}$", options: .regularExpression) == nil {
            throw DigitalHumanError.message("Invalid owner-local runner id")
        }
        let cues = maya ? try await makeMayaCues(voice: voice, directory: output.deletingLastPathComponent()) : nil
        let home = try await shell("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard home.hasPrefix("/"), !home.contains("\n") else { throw DigitalHumanError.message("Worknode home invalid") }
        let base = home + "/.neo/data/app/digital-human"
        let runtime = base + "/gnm-runtime-v1"
        let remote = base + "/gnm-runs/" + id
        if let ownerEngine {
            _ = try await shell("test -f \(quote(runtime + "/owner-engines/" + ownerEngine + "/run.py"))")
        }
        _ = try await shell("umask 077; test -f \(quote(runtime + "/ready")) && mkdir -p \(quote(base + "/gnm-runs")) && mkdir \(quote(remote))")
        var started = false
        do {
            _ = try await upload(video, to: remote + "/video." + video.pathExtension.lowercased())
            _ = try await upload(voice, to: remote + "/voice." + voice.pathExtension.lowercased())
            _ = try await upload(engine, to: remote + "/engine.py")
            _ = try await upload(supervisor, to: remote + "/job.py")
            if let cues { _ = try await upload(cues, to: remote + "/cues.json") }
            try Task.checkCancellation()
            let videoName = "video." + video.pathExtension.lowercased(), voiceName = "voice." + voice.pathExtension.lowercased()
            let mode = ownerEngine.map { " personal " + quote($0) } ?? (maya ? " maya" : "")
            let launch = "set -e; cd \(quote(remote)); umask 077; nohup \(quote(runtime + "/venv/bin/python")) job.py \(quote(runtime)) \(quote(videoName)) \(quote(voiceName))\(mode) > supervisor.log 2>&1 </dev/null &"
            started = true
            // The receipt may be lost even after launch. Never retry a launch.
            _ = try await shell(launch)
            let deadline = Date().addingTimeInterval(1_000)
            while Date() < deadline {
                try Task.checkCancellation()
                let state = try await shell("if test -f \(quote(remote + "/status")); then cat \(quote(remote + "/status")); else printf pending; fi")
                if state.trimmingCharacters(in: .whitespacesAndNewlines) == "0" {
                    try await download(from: remote + "/result.mp4", to: output)
                    let media = AVURLAsset(url: output)
                    let length: Double
                    let audio: [AVAssetTrack], videoTracks: [AVAssetTrack]
                    if #available(macOS 12.0, *) {
                        length = (try await media.load(.duration)).seconds
                        audio = try await media.loadTracks(withMediaType: .audio)
                        videoTracks = try await media.loadTracks(withMediaType: .video)
                    } else {
                        length = media.duration.seconds
                        audio = media.tracks(withMediaType: .audio)
                        videoTracks = media.tracks(withMediaType: .video)
                    }
                    let expected: Double
                    let reference = AVURLAsset(url: voice)
                    if #available(macOS 12.0, *) { expected = (try await reference.load(.duration)).seconds }
                    else { expected = reference.duration.seconds }
                    guard length.isFinite, expected.isFinite, abs(length-expected) <= 0.12, !audio.isEmpty, !videoTracks.isEmpty else {
                        throw DigitalHumanError.message("Worknode 未返回带声音的完整视频")
                    }
                    return try await shell("cat \(quote(remote + "/result.json"))")
                }
                if state.trimmingCharacters(in: .whitespacesAndNewlines) != "pending" {
                    let log = try await shell("tail -n 6 \(quote(remote + "/run.log"))")
                    throw DigitalHumanError.message("GNM Worknode failed: " + String(log.suffix(700)))
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            throw DigitalHumanError.message("GNM Worknode运行超时")
        } catch {
            // A private cancellation file belongs exclusively to this run.
            if started {
                _ = try? await Task.detached { try await self.shell("touch \(self.quote(remote + "/cancel"))") }.value
            }
            throw error
        }
    }
}
