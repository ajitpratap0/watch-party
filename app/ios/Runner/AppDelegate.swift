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

    let messenger = engineBridge.applicationRegistrar.messenger()
    let networkChannel = FlutterEventChannel(
      name: "app.watchparty/network_changes",
      binaryMessenger: messenger
    )
    networkChannel.setStreamHandler(NetworkChanges())

    let awakeChannel = FlutterMethodChannel(
      name: "app.watchparty/keep_awake",
      binaryMessenger: messenger
    )
    awakeChannel.setMethodCallHandler { call, result in
      guard call.method == "set", let on = call.arguments as? Bool else {
        result(FlutterMethodNotImplemented)
        return
      }
      UIApplication.shared.isIdleTimerDisabled = on
      result(nil)
    }

    let shareChannel = FlutterMethodChannel(
      name: "app.watchparty/netflix_share",
      binaryMessenger: messenger,
      codec: FlutterStandardMethodCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?()
    )
    let store = NetflixShareStore.configured
    shareChannel.setMethodCallHandler { call, result in
      let scope = call.arguments as? String
      do {
        switch call.method {
        case "setScope":
          try store?.setScope(scope)
          result(nil)
        case "take":
          guard let scope, let draft = try store?.take(scope: scope) else {
            result(nil)
            return
          }
          result(["id": draft.id, "ref": draft.ref, "createdAt": draft.createdAt])
        default:
          result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "share_unavailable", message: nil, details: nil))
      }
    }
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
