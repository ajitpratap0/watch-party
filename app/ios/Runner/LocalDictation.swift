#if DEBUG
import AVFoundation
import Flutter
import os
import Speech
import UIKit

/// One short utterance, from the foreground microphone only. There is no
/// fallback to a server recognizer, file recorder or automatic asset download.
@available(iOS 26.0, *)
@MainActor
final class LocalDictation {
  private final class Request {
    let id: String
    let reply: FlutterResult
    let inputFailed = OSAllocatedUnfairLock(initialState: false)
    var work: Task<Void, Never>?
    var deadline: Task<Void, Never>?
    var analyzer: SpeechAnalyzer?
    var engine: AVAudioEngine?
    var input: AsyncStream<AnalyzerInput>.Continuation?
    var observations: [NSObjectProtocol] = []
    var restoreAudio: (() -> Void)?

    init(id: String, reply: @escaping FlutterResult) {
      self.id = id
      self.reply = reply
    }
  }

  private var active: Request?
  private var available: Bool {
    UIApplication.shared.applicationState == .active &&
      ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: String],
          let id = args["id"], !id.isEmpty, id.utf8.count <= 128 else {
      result(nil)
      return
    }
    if call.method == "cancel" {
      if let request = active, request.id == id { finish(request) }
      result(true)
      return
    }
    guard call.method == "start", active == nil, available,
          let tag = args["locale"], !tag.isEmpty, tag.utf8.count < 64 else {
      result(nil)
      return
    }
    let request = Request(id: id, reply: result)
    active = request
    observe(UIApplication.willResignActiveNotification, for: request)
    request.deadline = Task {
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      finish(request)
    }
    request.work = Task {
      do { try await listen(request, language: tag) } catch { finish(request) }
    }
  }

  private func observe(_ name: Notification.Name, for request: Request) {
    let observer = NotificationCenter.default.addObserver(
      forName: name, object: nil, queue: .main
    ) { [weak self, weak request] _ in
      Task { @MainActor in
        if let request { self?.finish(request) }
      }
    }
    request.observations.append(observer)
  }

  private func listen(_ request: Request, language: String) async throws {
    let locale = Locale(identifier: language)
    guard active === request, SpeechTranscriber.isAvailable,
          let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
          await SpeechTranscriber.installedLocales.contains(where: {
            $0.identifier(.bcp47) == supported.identifier(.bcp47)
          }), active === request, available,
          await AVAudioApplication.requestRecordPermission(),
          active === request, available else {
      finish(request)
      return
    }
    let transcriber = SpeechTranscriber(
      locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: []
    )
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
          active === request, available else {
      finish(request)
      return
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    request.analyzer = analyzer
    let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(8))
    request.input = input
    try await analyzer.start(inputSequence: stream)
    guard active === request, available else { finish(request); return }
    try startMicrophone(request, format: format, input: input)
    request.deadline?.cancel()
    request.deadline = Task {
      do { try await Task.sleep(for: .seconds(8)) } catch { return }
      guard active === request else { return }
      stopMicrophone(request)
      request.deadline = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        finish(request)
      }
      do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { finish(request) }
    }

    // Volatile hypotheses never reach the composer. The first finalized
    // utterance ends the capture, even if the eight-second limit has not run.
    for try await segment in transcriber.results {
      guard active === request else { return }
      if segment.isFinal {
        finish(request, text: String(segment.text.characters))
        return
      }
    }
    finish(request)
  }

  private func startMicrophone(
    _ request: Request, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation
  ) throws {
    let session = AVAudioSession.sharedInstance()
    let category = session.category
    let mode = session.mode
    let options = session.categoryOptions
    try session.setCategory(.playAndRecord, mode: .measurement,
                            options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
    request.restoreAudio = {
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(category, mode: mode, options: options)
    }
    try session.setActive(true)
    let engine = AVAudioEngine()
    let node = engine.inputNode
    let source = node.outputFormat(forBus: 0)
    guard source.sampleRate > 0, source.channelCount > 0,
          let converter = AVAudioConverter(from: source, to: format) else {
      throw CancellationError()
    }
    observe(AVAudioSession.interruptionNotification, for: request)
    observe(AVAudioSession.mediaServicesWereResetNotification, for: request)
    observe(AVAudioSession.routeChangeNotification, for: request)
    let failed = request.inputFailed
    let tap = Self.audioTap(converter, input: input) { [weak self, weak request] in
      let firstFailure = failed.withLock { value in
        if value { return false }
        value = true
        return true
      }
      if firstFailure {
        Task { @MainActor in
          if let request { self?.finish(request) }
        }
      }
    }
    node.installTap(onBus: 0, bufferSize: 2048, format: source, block: tap)
    request.engine = engine
    engine.prepare()
    try engine.start()
  }

  // The audio thread must never inherit the UI actor. Each conversion owns
  // its output buffer. Fail closed on an error or a backed-up input stream.
  private nonisolated static func audioTap(
    _ converter: AVAudioConverter,
    input: AsyncStream<AnalyzerInput>.Continuation,
    fail: @escaping @Sendable () -> Void
  ) -> AVAudioNodeTapBlock {
    converter.primeMethod = .none
    return { buffer, _ in
      let target = converter.outputFormat
      let frames = ceil(Double(buffer.frameLength) * target.sampleRate / converter.inputFormat.sampleRate)
      guard frames > 0, frames < 65536,
            let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames)) else {
        fail()
        return
      }
      var supplied = false
      let status = converter.convert(to: converted, error: nil) { _, state in
        if supplied {
          state.pointee = .noDataNow
          return nil
        }
        supplied = true
        state.pointee = .haveData
        return buffer
      }
      guard status != .error else { fail(); return }
      if converted.frameLength > 0,
         case .dropped = input.yield(AnalyzerInput(buffer: converted)) {
        fail()
      }
    }
  }

  private func stopMicrophone(_ request: Request) {
    if let engine = request.engine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      request.engine = nil
    }
    request.input?.finish()
    request.input = nil
    request.restoreAudio?()
    request.restoreAudio = nil
  }

  private func finish(_ request: Request, text: String? = nil) {
    guard active === request else { return }
    active = nil
    for token in request.observations { NotificationCenter.default.removeObserver(token) }
    request.observations.removeAll()
    request.work?.cancel()
    request.deadline?.cancel()
    request.work = nil
    request.deadline = nil
    stopMicrophone(request)
    if let analyzer = request.analyzer {
      request.analyzer = nil
      Task { await analyzer.cancelAndFinishNow() }
    }
    // The microphone and tap are released before either channel reply.
    let failed = request.inputFailed.withLock { $0 }
    request.reply(available && !failed ? text : nil)
  }
}
#endif
