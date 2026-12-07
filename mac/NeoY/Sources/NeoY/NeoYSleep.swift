import Foundation

/// Back-deployable, nanosecond-based task delay for macOS 11 and newer.
/// Swift's `Duration` and `Task.sleep(for:)` are only available from macOS 13.
struct NeoYDelay: Equatable, Sendable {
    let nanoseconds: UInt64
    static let zero = Self(nanoseconds: 0)

    static func milliseconds(_ value: Int) -> Self {
        Self(nanoseconds: UInt64(max(0, value)) * 1_000_000)
    }

    static func seconds(_ value: Int) -> Self {
        Self(nanoseconds: UInt64(max(0, value)) * 1_000_000_000)
    }

    static func seconds(_ value: Double) -> Self {
        Self(nanoseconds: UInt64(min(Double(UInt64.max), max(0, value) * 1_000_000_000)))
    }
}

enum NeoYSleep {
    static func sleep(for duration: NeoYDelay) async throws {
        try await Task<Never, Never>.sleep(nanoseconds: duration.nanoseconds)
    }
}
