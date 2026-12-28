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
    #if DEBUG
    if #available(iOS 26.0, *) {
      let dictation = LocalDictation()
      FlutterMethodChannel(
        name: "syncroom/dictation", binaryMessenger: messenger
      ).setMethodCallHandler { call, result in dictation.handle(call, result: result) }
    }
    if #available(iOS 18.0, *) {
      let bridge = TranslationBridge()
      FlutterMethodChannel(
        name: "app.watchparty/translation",
        binaryMessenger: messenger
      ).setMethodCallHandler { call, result in bridge.handle(call, result) }
    }
    #endif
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

#if DEBUG
import SwiftUI
import Translation

// Sessions belong to the foreground SwiftUI view. Never retain a session or
// send text to prepareTranslation. The system owns download consent.
@available(iOS 18.0, *)
@MainActor private final class TranslationBridge {
  private var pending: FlutterResult?
  private var revision = 0
  private var host: UIViewController?
  private var check: Task<Void, Never>?

  private var ready: Bool {
    UIApplication.shared.applicationState == .active &&
      ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
  }

  private func finish(_ status: String, _ text: String? = nil) {
    revision += 1
    check?.cancel()
    check = nil
    host?.willMove(toParent: nil)
    host?.view.removeFromSuperview()
    host?.removeFromParent()
    host = nil
    let send = pending
    pending = nil
    var response = ["status": status]
    if let text { response["text"] = text }
    send?(response)
  }

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if call.method == "cancel" {
      finish("cancelled")
      result(["status": "cancelled"])
      return
    }
    guard pending == nil, ready else { result(["status": "busy"]); return }
    guard let args = call.arguments as? [String: String],
      let from = args["source"], let to = args["target"],
      (from == "en" && to == "hi") || (from == "hi" && to == "en")
    else { result(["status": "unsupported"]); return }
    pending = result
    let ticket = revision
    let source = Locale.Language(identifier: from)
    let target = Locale.Language(identifier: to)
    check = Task {
      let state = await LanguageAvailability().status(from: source, to: target)
      guard ticket == revision else { return }
      guard ready else { finish("cancelled"); return }
      switch state {
      case .unsupported: finish("unsupported"); return
      case .supported:
        if call.method != "download" { finish("missing"); return }
      case .installed:
        if call.method != "translate" { finish("available"); return }
      @unknown default: finish("unsupported"); return
      }
      guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController,
        root.presentedViewController == nil
      else { finish("busy"); return }
      let task = Color.clear.translationTask(source: source, target: target) { [weak self] session in
        guard let self, self.revision == ticket else { return }
        guard self.ready else { self.finish("cancelled"); return }
        do {
          var text: String?
          if call.method == "download" {
            try await session.prepareTranslation()
          } else if let original = args["text"] {
            text = try await session.translate(original).targetText
          }
          guard ticket == self.revision else { return }
          if !self.ready { self.finish("cancelled"); return }
          self.finish(text == nil ? "available" : "ok", text)
        } catch {
          if ticket == self.revision { self.finish(error is CancellationError ? "cancelled" : "failed") }
        }
      }
      let child = UIHostingController(rootView: task)
      root.addChild(child)
      child.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
      child.view.backgroundColor = .clear
      root.view.addSubview(child.view)
      child.didMove(toParent: root)
      host = child
    }
  }
}
#endif
