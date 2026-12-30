// Isolated QA host: link the Debug dylib, not the production Neo.app main.
// Starting the real app delegate during tests would reconcile the owner's services.
import Foundation

@testable import NeoY

@main struct Fixture {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    guard args.count == 4, let port = UInt16(args[2]), let edge = UInt16(args[3]),
      port > 1024, edge > 1024, port != edge
    else { fatalError("private folder / ports required") }
    let root = URL(fileURLWithPath: args[1], isDirectory: true)
    let otp = root.appendingPathComponent("otp")
    let auth = NeoPersonalBrowser(root: root, otp: otp)
    let server = MCPServer(
      name: "Style Workshop isolated QA", version: "1", port: port, personalBrowser: auth,
      personalAdapterPort: edge, fixtureLoopback: true)
    try server.start()
    defer { server.stop() }
    while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000_000) }
  }
}
