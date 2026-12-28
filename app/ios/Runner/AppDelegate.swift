import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterEventChannel(
      name: "app.watchparty/network_changes",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setStreamHandler(NetworkChanges())
  }
}

private final class NetworkChanges: NSObject, FlutterStreamHandler {
  private var monitor: NWPathMonitor?
  private var initial = true

  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    monitor?.cancel()
    let next = NWPathMonitor()
    monitor = next
    initial = true
    next.pathUpdateHandler = { [weak self, weak next] path in
      guard let self = self, let next = next, self.monitor === next else { return }
      defer { self.initial = false }
      // Ignore the initial snapshot. Never send interface or network details.
      if !self.initial && path.status == .satisfied { events(nil) }
    }
    next.start(queue: .main)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    monitor?.cancel()
    monitor = nil
    return nil
  }

  deinit {
    monitor?.cancel()
  }
}
