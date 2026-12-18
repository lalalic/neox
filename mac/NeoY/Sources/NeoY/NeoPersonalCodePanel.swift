import AppKit
import LocalAuthentication

/// A local AppKit interaction, not a browser, connector, or MCP capability.
@MainActor
final class NeoPersonalCodePanel {
    private var isPresenting = false
    private var authentication: LAContext?

    func request(mint: @escaping @MainActor () -> NeoPersonalBrowser.LocalCode?) {
        guard !isPresenting else { return }
        isPresenting = true
        let context = LAContext()
        NSApp.activate(ignoringOtherApps: true)
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            isPresenting = false
            showError("Mac owner verification is unavailable.")
            return
        }
        authentication = context
        context.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "Generate a one-time code for Neo Personal") { [weak self] approved, _ in
            Task { @MainActor in
                guard let self else { return }
                self.authentication = nil
                defer { self.isPresenting = false }
                guard approved else { return }
                guard let code = mint() else {
                    self.showError("Make sure Neo Personal is running on this Mac, then try again.")
                    return
                }
                self.display(code)
            }
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t get a Neo Personal code"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func display(_ code: NeoPersonalBrowser.LocalCode) {
        let alert = NSAlert()
        alert.messageText = "Neo Personal sign-in"
        alert.informativeText = "Enter this code on \(NeoPersonalBrowser.host). It works once."
        let copy = alert.addButton(withTitle: "Copy Code")
        alert.addButton(withTitle: "Close")
        let digits = NSTextField(labelWithString: "")
        digits.font = .monospacedDigitSystemFont(ofSize: 31, weight: .semibold)
        let expiry = NSTextField(labelWithString: "")
        expiry.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        expiry.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [digits, expiry])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.frame = NSRect(x: 0, y: 0, width: 240, height: 70)
        alert.accessoryView = stack
        let update: @MainActor () -> Void = {
            let seconds = max(0, Int(ceil(code.expiresAt.timeIntervalSinceNow)))
            digits.stringValue = seconds > 0 ? code.digits : "Code expired"
            expiry.stringValue = seconds > 0
                ? String(format: "Expires in %d:%02d", seconds / 60, seconds % 60)
                : "Open the Neo menu to get a new code."
            copy.isEnabled = seconds > 0
        }
        update()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { update() } }
        RunLoop.main.add(timer, forMode: .modalPanel)
        alert.window.sharingType = .none
        let result = alert.runModal()
        timer.invalidate()
        if result == .alertFirstButtonReturn, code.expiresAt > Date() { copyCode(code) }
    }

    private func copyCode(_ code: NeoPersonalBrowser.LocalCode) {
        let pasteboard = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setString(code.digits, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return }
        let writeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, code.expiresAt.timeIntervalSinceNow)) {
            let board = NSPasteboard.general
            guard board.changeCount == writeCount else { return }
            board.clearContents()
        }
    }
}
