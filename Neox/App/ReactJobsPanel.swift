#if NEO_RN_PILOT
import SwiftUI
@preconcurrency internal import Expo
@preconcurrency internal import EXUpdates
@preconcurrency import React
@preconcurrency import ReactAppDependencyProvider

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

    func appController(_ appController: AppControllerInterface, didStartWithSuccess success: Bool) {
        ready = factoryDelegate.bundleURL() != nil
        failed = !ready
    }

    func view(module: String = "main", props: [AnyHashable: Any]) -> UIView {
        factory.rootViewFactory.view(withModuleName: module, initialProperties: props, launchOptions: nil)
    }
}

private final class NeoReactFactoryDelegate: ExpoReactNativeFactoryDelegate {
    override func sourceURL(for bridge: RCTBridge) -> URL? { bundleURL() }
    override func bundleURL() -> URL? {
        AppController.sharedInstance.launchAssetUrl() ?? Bundle.main.url(forResource: "main", withExtension: "jsbundle")
    }
}

struct ReactJobsHost: UIViewControllerRepresentable {
    let props: [AnyHashable: Any]
    let onUnsupported: () -> Void
    var module: String = "main"

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view = NeoReactRuntime.shared.view(module: module, props: props)
        context.coordinator.lastProps = NSDictionary(dictionary: props)
        return controller
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator {
        var lastProps: NSDictionary?
        var failed = false
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let incoming = NSDictionary(dictionary: props)
        guard incoming != context.coordinator.lastProps else { return }
        if let view = controller.view as? RCTSurfaceHostingProxyRootView {
            view.appProperties = props
        } else if let view = controller.view as? RCTRootView {
            view.appProperties = props
        } else if !context.coordinator.failed {
            context.coordinator.failed = true
            Task { @MainActor in onUnsupported() }
        }
        context.coordinator.lastProps = incoming
    }
}
#endif
