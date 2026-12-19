import AppKit

/// Copies a new local one-time code without creating or activating a window.
@MainActor
enum NeoPersonalCodeClipboard {
    @discardableResult
    static func copy(
        mint: () -> NeoPersonalBrowser.LocalCode?,
        to board: NSPasteboard = .general,
        now: () -> Date = Date.init,
        schedule: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { delay, clear in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: clear)
        }
    ) -> Bool {
        guard let code = mint() else { return false }
        let remaining = code.expiresAt.timeIntervalSince(now())
        guard remaining > 0 else { return false }

        let item = NSPasteboardItem()
        item.setString(code.digits, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        guard board.writeObjects([item]) else { return false }

        let count = board.changeCount
        schedule(remaining) {
            guard board.changeCount == count else { return }
            board.clearContents()
        }
        return true
    }
}
