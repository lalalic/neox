import AppKit
import LocalAuthentication

/// Local UI only. Neither macOS verification nor this panel runs an app-modal loop.
@MainActor
final class NeoPersonalCodePanel: NSObject, NSWindowDelegate {
    private var authentication: LAContext?
    private var panel: NSPanel?
    private var timer: Timer?
    private var visibleCode: NeoPersonalBrowser.LocalCode?

    func request(mint: @escaping @MainActor () -> NeoPersonalBrowser.LocalCode?) {
        if let panel = panel { bringForward(panel); return }
        guard authentication == nil else { return }
        let context = LAContext()
        NSApp.activate(ignoringOtherApps: true)
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            showError("Mac owner verification is unavailable.")
            return
        }
        authentication = context
        context.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "Generate a one-time code for Neo Personal") { [weak self] approved, error in
            let status = (error as? LAError)?.code.rawValue
            Task { @MainActor in
                guard let self = self else { return }
                self.authentication = nil
                guard approved else {
                    if status != LAError.Code.userCancel.rawValue && status != LAError.Code.systemCancel.rawValue
                        && status != LAError.Code.appCancel.rawValue {
                        self.showError("Mac verification didn’t finish. No code was generated.")
                    }
                    return
                }
                guard let code = mint() else {
                    self.showError("Make sure Neo Personal is running on this Mac, then try again.")
                    return
                }
                self.display(code)
            }
        }
    }

    static func makeWindow() -> NSPanel {
        let panel = SignInPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 188),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Neo Personal sign-in"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        return panel
    }

    private func bringForward(_ panel: NSPanel) {
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
    }

    private func show(_ views: [NSView]) {
        let panel = Self.makeWindow()
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        panel.contentView = stack
        panel.delegate = self
        self.panel = panel
        panel.center()
        bringForward(panel)
    }

    private func closeButton() -> NSButton {
        let button = NSButton(title: "Close", target: self, action: #selector(closePanel))
        button.keyEquivalent = "\u{1b}"
        return button
    }

    private func showError(_ message: String) {
        show([NSTextField(wrappingLabelWithString: message), closeButton()])
    }

    func display(_ code: NeoPersonalBrowser.LocalCode) {
        visibleCode = code
        let digits = NSTextField(labelWithString: "")
        digits.font = .monospacedDigitSystemFont(ofSize: 31, weight: .semibold)
        let expiry = NSTextField(labelWithString: "")
        expiry.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        expiry.textColor = .secondaryLabelColor
        let copy = NSButton(title: "Copy Code", target: self, action: #selector(copyVisibleCode(_:)))
        let buttons = NSStackView(views: [copy, closeButton()])
        let instruction = NSTextField(wrappingLabelWithString: "Enter this one-time code on \(NeoPersonalBrowser.host).")
        let update: @MainActor () -> Void = { [weak self] in
            guard let self = self, let code = self.visibleCode else { return }
            let seconds = max(0, Int(ceil(code.expiresAt.timeIntervalSinceNow)))
            digits.stringValue = seconds > 0 ? code.digits : "Code expired"
            expiry.stringValue = seconds > 0
                ? String(format: "Expires in %d:%02d", seconds / 60, seconds % 60)
                : "Open the Neo menu to get a new code."
            copy.isEnabled = seconds > 0
            if seconds == 0 {
                self.visibleCode = nil
                self.timer?.invalidate()
                self.timer = nil
            }
        }
        update()
        show([instruction, digits, expiry, buttons])
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            Task { @MainActor in update() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func closePanel() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        visibleCode = nil
        panel = nil
    }

    @objc private func copyVisibleCode(_ sender: NSButton) {
        guard let code = visibleCode, code.expiresAt > Date() else { return }
        let pasteboard = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setString(code.digits, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return }
        sender.title = "Copied"
        let writeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, code.expiresAt.timeIntervalSinceNow)) {
            let board = NSPasteboard.general
            guard board.changeCount == writeCount else { return }
            board.clearContents()
        }
    }
}

@MainActor
private final class SignInPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { close() }
}
