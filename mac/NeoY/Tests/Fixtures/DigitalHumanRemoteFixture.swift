import CryptoKit
import Foundation

@testable import NeoY

private actor ScriptedNode {
  private let content = Data("synthetic isolated result bytes".utf8)
  private var statusCalls = 0
  private var commands: [String] = []
  func invoke(_ command: String) throws -> String {
    commands.append(command)
    let stdout: String
    if command.contains("printf '%s'") {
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
  }
}
