import Foundation

enum NetflixLink {
  // Only the first capture crosses the input boundary. Match the raw authority
  // and path before URL parsers can normalize escapes, ports or dot segments.
  static func reference(in text: String) -> String? {
    guard text.utf16.count <= 4096 else { return nil }
    let pattern = #"\A(?i:https://(?:www\.)?netflix\.com)/(?:[a-zA-Z-]+/)?(?:title|watch)/([0-9]{5,12})/?\z"#
    guard let link = try? NSRegularExpression(pattern: pattern) else { return nil }
    var result: String?
    for word in text.split(whereSeparator: \.isWhitespace) {
      let split = word.firstIndex { $0 == "?" || $0 == "#" } ?? word.endIndex
      let base = String(word[..<split])
      if base.utf8.allSatisfy({ $0 < 128 }),
        let match = link.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
        let digits = Range(match.range(at: 1), in: base)
      {
        let suffix = word[split...]
        guard result == nil, !containsLink(suffix),
          !suffix.utf8.contains(where: { $0 < 32 || $0 == 92 || $0 == 127 })
        else { return nil }
        result = String(base[digits])
      } else if containsLink(word) {
        return nil
      }
    }
    return result
  }

  private static func containsLink(_ text: Substring) -> Bool {
    let pattern = #"(?i)(?://|%2f%2f|[a-z0-9-]\.[a-z]{2,}|:(?:/|%2f)|(?:mailto|tel|data|javascript):)"#
    return text.range(of: pattern, options: .regularExpression) != nil
  }
}

struct NetflixShareStore {
  struct Draft: Codable, Equatable {
    let id: String
    let ref: String
    let createdAt: Int64

    func isCurrent(at now: Int64) -> Bool {
      createdAt >= 0 && now >= createdAt && now - createdAt < 600_000
        && UUID(uuidString: id) != nil && NetflixShareStore.validReference(ref)
    }
  }

  private struct State: Codable, Equatable {
    var scope: String?
    var draft: Draft?
  }

  let directory: URL

  static var configured: Self? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "NetflixShareGroup") as? String,
      group.hasPrefix("group."),
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return nil }
    return Self(directory: container.appendingPathComponent("Library/Caches/NetflixShare"))
  }

  static var currentTime: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  private static func validReference(_ ref: String) -> Bool {
    (5...12).contains(ref.utf8.count) && ref.utf8.allSatisfy { (48...57).contains($0) }
  }

  private static func validated(_ scope: String?) -> String? {
    guard let scope, scope.utf8.count == 32,
      scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return scope
  }

  func setScope(_ value: String?, now: Int64 = currentTime) throws {
    try update(now) { state in
      let scope = Self.validated(value)
      if scope == nil || state.scope != scope { state = State(scope: scope) }
    }
  }

  func scope(now: Int64 = currentTime) throws -> String? {
    try update(now) { $0.scope }
  }

  func save(_ ref: String, scope: String, now: Int64 = currentTime) throws -> Bool {
    try update(now) { state in
      guard state.scope == scope, Self.validReference(ref) else { return false }
      state.draft = Draft(id: UUID().uuidString, ref: ref, createdAt: now)
      return true
    }
  }

  func take(scope: String, now: Int64 = currentTime) throws -> Draft? {
    try update(now) { state in
      guard state.scope == scope else { return nil }
      defer { state.draft = nil }
      return state.draft
    }
  }

  // Coordinate both processes over one atomic record. Never return a draft
  // until the write that removes it has succeeded.
  private func update<T>(_ now: Int64, _ change: (inout State) -> T) throws -> T {
    let manager = FileManager.default
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("pending.json")
    var coordinationError: NSError?
    var result: Result<T, Error>?
    NSFileCoordinator().coordinate(writingItemAt: file, error: &coordinationError) { url in
      result = Result {
        let exists = manager.fileExists(atPath: url.path)
        let data = exists ? try Data(contentsOf: url) : nil
        let previous = data.flatMap { try? JSONDecoder().decode(State.self, from: $0) }
        var state = previous ?? State()
        if Self.validated(state.scope) == nil { state = State() }
        if state.draft?.isCurrent(at: now) != true { state.draft = nil }
        let value = change(&state)
        if state.scope == nil {
          if exists { try manager.removeItem(at: url) }
        } else if previous != state {
          try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtection])
        }
        return value
      }
    }
    if let coordinationError { throw coordinationError }
    guard let result else { throw CocoaError(.fileWriteUnknown) }
    return try result.get()
  }
}
