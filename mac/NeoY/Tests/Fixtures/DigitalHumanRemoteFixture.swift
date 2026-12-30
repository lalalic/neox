import CryptoKit
import Foundation

@testable import NeoY

private actor ScriptedNode {
  private let content = Data("synthetic isolated result bytes".utf8)
  private var statusCalls = 0
  private var commands: [String] = []
  private var pending: [String: String] = [:]
  private var uploaded: [String: Data] = [:]
  private let allowStart: Bool
  init(allowStart: Bool = false) { self.allowStart = allowStart }
  func invoke(_ command: String) throws -> String {
    commands.append(command)
    let stdout: String
    if allowStart && command.contains("invoke work fs -- ") {
      let pieces = command.components(separatedBy: "'")
      guard pieces.count == 3, let b64 = pieces.last?.components(separatedBy: " -- ").last else {
        throw URLError(.cannotParseResponse)
      }
      if command.contains("fs -- write") {
        pending[pieces[1]] = b64
      } else {
        pending[pieces[1], default: ""] += b64
      }
      let data = try JSONSerialization.data(withJSONObject: ["bytesWritten": b64.utf8.count])
      return String(
        decoding: try JSONSerialization.data(withJSONObject: [
          "result": String(decoding: data, as: UTF8.self)
        ]), as: UTF8.self)
    } else if allowStart && command.contains("/usr/bin/base64 -D") {
      let pieces = command.components(separatedBy: "'")
      guard pieces.count >= 5, let raw = pending[pieces[1]], let data = Data(base64Encoded: raw)
      else { throw URLError(.cannotDecodeContentData) }
      let name = URL(fileURLWithPath: pieces[3]).lastPathComponent
      uploaded[name] = data
      stdout = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + " " + name
    } else if allowStart && (command.contains("mkdir ") || command.contains("rm -f")) {
      stdout = ""
    } else if allowStart && command.contains("nohup") {
      precondition(command.contains("'video.mp4'") && command.contains("'voice.mp3'"))
      stdout = ""
    } else if command.contains("printf '%s'") {
      stdout = "/private/tmp/synthetic-remote"
    } else if command.contains("/status") {
      statusCalls += 1
      if statusCalls == 1 { throw URLError(.networkConnectionLost) }
      stdout = "0"
    } else if command.contains("wc -c") {
      stdout =
        "\(content.count) " + SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        + " result.mp4"
    } else if command.contains("/bin/dd") {
      stdout = content.base64EncodedString()
    } else if command.contains("result.json") {
      stdout = "{\"fixture\":true}"
    } else {
      throw URLError(.unsupportedURL)
    }
    let inner = try JSONSerialization.data(withJSONObject: [
      "stdout": stdout, "stderr": "", "exitCode": 0,
    ])
    return String(
      decoding: try JSONSerialization.data(withJSONObject: [
        "result": String(decoding: inner, as: UTF8.self)
      ]), as: UTF8.self)
  }
  func verifyStart(_ directory: URL) throws {
    precondition(statusCalls == 2)
    precondition(commands.filter { $0.contains("nohup") }.count == 1)
    precondition(uploaded.keys.sorted() == ["engine.py", "job.py", "video.mp4", "voice.mp3"])
    for name in ["video.mp4", "voice.mp3"] {
      precondition(
        uploaded[name]
          == (try? Data(contentsOf: directory.appendingPathComponent("normalized/" + name))))
    }
    precondition(
      FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("normalized/receipt.json").path))
  }
  func verify(_ output: URL) throws {
    precondition(statusCalls == 2)
    precondition(
      !commands.contains { $0.contains("nohup") || $0.contains("fs --") || $0.contains("/cancel") })
    let bytes = try Data(contentsOf: output)
    precondition(bytes == content)
  }
}

@main struct RemoteFixture {
  static func main() async throws {
    let node = ScriptedNode()
    let runner = DigitalHumanRemoteRunner(execute: { try await node.invoke($0) })
    let out = URL(fileURLWithPath: CommandLine.arguments[1])
    _ = try await runner.resume(id: "r-1230-091200-12ab", output: out)
    try await node.verify(out)
    print(
      "PASS exact Worknode run resumed after dropped status response; checksum download; no launch/upload/cancel call"
    )
    if CommandLine.arguments.count == 5 {
      let video = URL(fileURLWithPath: CommandLine.arguments[2])
      let voice = URL(fileURLWithPath: CommandLine.arguments[3])
      let directory = URL(fileURLWithPath: CommandLine.arguments[4])
      let fixture = ScriptedNode(allowStart: true)
      let start = DigitalHumanRemoteRunner(execute: { try await fixture.invoke($0) })
      let script = Bundle.main.url(forResource: "neo-dh-gnm-composite", withExtension: "py")!
      let job = Bundle.main.url(forResource: "neo-dh-gnm-job", withExtension: "py")!
      _ = try await start.run(
        id: "r-1230-091201-12ac", video: video, voice: voice,
        output: directory.appendingPathComponent("result.mp4"), engine: script, supervisor: job)
      try await fixture.verifyStart(directory)
      print(
        "PASS actual local Worknode normalization + mocked paired transport: only digest-matched H.264/MP3 uploaded, one launch"
      )
    }
  }
}
