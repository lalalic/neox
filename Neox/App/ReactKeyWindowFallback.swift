import ObjectiveC
import os
import UIKit

/// React Native's `RCTKeyWindow()` falls back to `UIApplication.delegate.window`
/// when no foreground scene reports a key window, and it only skips that
/// fallback for apps that list `UISceneConfigurations` in Info.plist. Neo Mobile
/// is a SwiftUI app: its scenes are created at run time, so React treats it as
/// a legacy app-delegate host. The delegate it gets is the
/// `@UIApplicationDelegateAdaptor` object (later a runtime subclass of it),
/// which has no `window` property, so the message raised
/// "unrecognized selector" and aborted the app while the keyboard opened
/// (`RCTKeyboardObserver keyboardWillChangeFrame:`), for example when typing a
/// 口播 topic.
///
/// The fix gives that delegate a read-only `window` that answers with the
/// window the user is actually looking at. It touches nothing when the
/// delegate already responds to `window`.
@MainActor
enum ReactKeyWindowFallback {
    private static let log = Logger(subsystem: "com.neox.app", category: "ReactKeyWindowFallback")
    private static let selector = #selector(getter: UIApplicationDelegate.window)

    /// Safe to call repeatedly; it only adds the getter where it is missing.
    static func install(on application: UIApplication = .shared) {
        guard let delegate = application.delegate as? NSObject else { return }
        let classes: [AnyClass] = [object_getClass(delegate), delegate.classForCoder].compactMap { $0 }
        for cls in classes where addWindowGetter(to: cls) {
            log.info("Added window getter to \(NSStringFromClass(cls), privacy: .public)")
        }
        log.info("App delegate responds to window: \(delegate.responds(to: selector), privacy: .public)")
    }

    /// Adds the getter only when the class lacks one. Returns whether it added.
    @discardableResult
    static func addWindowGetter(to cls: AnyClass) -> Bool {
        guard !class_respondsToSelector(cls, selector) else { return false }
        let block: @convention(block) (AnyObject) -> UIWindow? = { _ in currentWindow() }
        return class_addMethod(cls, selector, imp_implementationWithBlock(block), "@@:")
    }

    /// The key window of the foreground scene, else its first visible window.
    /// UIKit reads windows on the main thread only; anywhere else answer nil,
    /// which React already handles, rather than trap.
    nonisolated static func currentWindow() -> UIWindow? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let ordered = scenes.sorted { rank($0.activationState) < rank($1.activationState) }
            for scene in ordered {
                if let key = scene.keyWindow { return key }
                if let key = scene.windows.first(where: \.isKeyWindow) { return key }
            }
            for scene in ordered {
                if let visible = scene.windows.first(where: { !$0.isHidden && $0.windowLevel == .normal }) {
                    return visible
                }
            }
            return nil
        }
    }

    private nonisolated static func rank(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: 0
        case .foregroundInactive: 1
        case .background: 2
        default: 3
        }
    }
}
