import SwiftUI

@preconcurrency internal import Expo
@preconcurrency internal import EXUpdates
@preconcurrency import React
@preconcurrency import ReactAppDependencyProvider

/// Stable module names from mobile/index.tsx. Keep them compatible with signed OTA bundles.
enum NeoReactScreen: String {
    case jobs = "main"
    case chat = "NeoChat"
    case review = "NeoReview"
    case connector = "NeoConnector"
    case practice = "NeoPractice"
}

/// One runtime, one update controller, no replacement of the SwiftUI window.
/// The React application receives display-only snapshots, never credentials.
@MainActor
final class NeoReactRuntime: NSObject, ObservableObject, @preconcurrency AppControllerDelegate {
    static let shared = NeoReactRuntime()
    @Published private(set) var ready = false
    @Published private(set) var failed = false
    private let factoryDelegate = NeoReactFactoryDelegate()
    private lazy var factory: ExpoReactNativeFactory = {
        factoryDelegate.dependencyProvider = RCTAppDependencyProvider()
        return ExpoReactNativeFactory(delegate: factoryDelegate)
    }()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        AppController.initializeWithoutStarting()
        let controller = AppController.sharedInstance
        controller.delegate = self
        controller.start()
    }

    func appController(_ appController: AppControllerInterface, didStartWithSuccess _: Bool) {
        ready = factoryDelegate.bundleURL() != nil
        failed = !ready
    }

    func view(screen: NeoReactScreen, props: [AnyHashable: Any]) -> UIView {
        factory.rootViewFactory.view(withModuleName: screen.rawValue, initialProperties: props, launchOptions: nil)
    }
}

private final class NeoReactFactoryDelegate: ExpoReactNativeFactoryDelegate {
    override func sourceURL(for bridge: RCTBridge) -> URL? { bundleURL() }
    override func bundleURL() -> URL? {
        AppController.sharedInstance.launchAssetUrl() ?? Bundle.main.url(forResource: "main", withExtension: "jsbundle")
    }
}

/// React startup failures must never bring back a stale Swift-only UI.
struct NeoReactUnavailableView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.title2)
            Text("Neo Mobile UI could not start.").font(.headline)
            Text("Close and reopen Neo Mobile.").font(.footnote)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("neoReactUnavailable")
    }
}

struct NeoReactHost: UIViewControllerRepresentable {
    let screen: NeoReactScreen
    let props: [AnyHashable: Any]
    let onUnsupported: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view = NeoReactRuntime.shared.view(screen: screen, props: props)
        context.coordinator.lastProps = NSDictionary(dictionary: props)
        return controller
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator {
        var lastProps: NSDictionary?
        var didRequestFallback = false
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let incoming = NSDictionary(dictionary: props)
        guard incoming != context.coordinator.lastProps else { return }
        if let view = controller.view as? RCTSurfaceHostingProxyRootView {
            view.appProperties = props
        } else if let view = controller.view as? RCTRootView {
            view.appProperties = props
        } else if !context.coordinator.didRequestFallback {
            context.coordinator.didRequestFallback = true
            Task { @MainActor in onUnsupported() }
        }
        context.coordinator.lastProps = incoming
    }
}
