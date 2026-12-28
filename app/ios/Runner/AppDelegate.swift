import Flutter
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
    let channel = FlutterMethodChannel(
      name: "app.watchparty/netflix_share",
      binaryMessenger: messenger,
      codec: FlutterStandardMethodCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?()
    )
    let store = NetflixShareStore.configured
    channel.setMethodCallHandler { call, result in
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
