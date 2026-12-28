import Foundation

// Run with the macOS Command Line Tools, without a simulator or provisioning.
func expect(_ condition: @autoclosure () throws -> Bool, line: Int = #line) rethrows {
  let passed = try condition()
  precondition(passed, "Share contract failed at line \(line)")
}

let link = "https://www.netflix.com/title/00001"
expect(NetflixLink.reference(in: link) == "00001")
expect(NetflixLink.reference(in: "Try this!\nHTTPS://NETFLIX.COM/en-GB/watch/123456789012/?t=2#clip") == "123456789012")
let caption = String(repeating: "\u{10400}", count: (4096 - link.utf16.count - 1) / 2)
expect(NetflixLink.reference(in: "\(caption) \(link)") == "00001")
for bad in [
  "\(link)?a=\\hidden", "\(link)#\u{00}", "\(link)?a=\u{7f}",
  "12345", "netflix.com/title/12345", "http://netflix.com/title/12345",
  "https://netflix.com.evil.com/title/12345", "https://nеtflix.com/title/12345",
  "https://@netflix.com/title/12345", "https://user@netflix.com/title/12345",
  "https://netflix.com:443/title/12345", "https://netflix.com/title/1234",
  "https://netflix.com/title/１２３４５", "https://netflix.com/title/1234567890123",
  "https://netflix.com/title/12345/extra", "https://netflix.com/wAtch/12345",
  "https://netflix.com/foo/bar/watch/12345", "\(link) \(link)", "hello\(link)",
  "https://other.com \(link)", "example.org \(link)", "\(link)?next=https://evil.com",
  "\(link)#https%3A%2F%2Fbad", "\(link) mailto:user@example.org", "\(caption)\u{10400} \(link)",
] {
  expect(NetflixLink.reference(in: bad) == nil)
}

func receive(_ providers: [NSItemProvider], caption: String? = nil) async -> String? {
  let item = NSExtensionItem()
  item.attachments = providers
  if let caption { item.attributedContentText = NSAttributedString(string: caption) }
  return await withCheckedContinuation { continuation in
    NetflixShareInput.read([item]) { continuation.resume(returning: $0) }
  }
}

let url = NSItemProvider(object: NSURL(string: link)!)
let text = NSItemProvider(object: "Watch this!\n\(link)" as NSString)
let fromURL = await receive([url])
let fromText = await receive([text])
let fromCaption = await receive([], caption: link)
let duplicate = await receive([url, text])
let mixed = await receive([url], caption: "https://example.org")
expect(fromURL == "00001")
expect(fromText == "00001")
expect(fromCaption == "00001")
expect(duplicate == nil && mixed == nil)

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let host = NetflixShareStore(directory: root)
let share = NetflixShareStore(directory: root)
let a = String(repeating: "a1", count: 16)
let b = String(repeating: "20", count: 16)
let now: Int64 = 1_800_000_000_000
expect(NetflixShareStore.configured == nil)
try expect(share.scope(now: now) == nil)
try expect(!share.save("12345", scope: a, now: now))
for invalid in ["", "user-id", String(a.dropLast()), a.uppercased(), a + "\n"] {
  try host.setScope(invalid, now: now)
  try expect(share.scope(now: now) == nil)
}
try host.setScope(a, now: now)
try expect(share.scope(now: now) == a)
try expect(!share.save(link, scope: a, now: now))
try expect(!share.save("12345\n", scope: a, now: now))
try expect(share.save("00001", scope: a, now: now))
try host.setScope(a, now: now + 1)
try expect(host.take(scope: b, now: now + 2) == nil)
let first = try host.take(scope: a, now: now + 599_999)
expect(first?.ref == "00001" && first?.createdAt == now)
expect(UUID(uuidString: first?.id ?? "") != nil)
try expect(host.take(scope: a, now: now + 599_999) == nil)
try expect(share.save("12345", scope: a, now: now))
try expect(share.save("56789", scope: a, now: now))
let last = try host.take(scope: a, now: now)
expect(last?.id != first?.id && last?.ref == "56789")
for stale in [now - 1, now + 600_000, Int64.max] {
  try expect(share.save("12345", scope: a, now: now))
  try expect(host.take(scope: a, now: stale) == nil)
  try expect(host.take(scope: a, now: now) == nil)
}
try expect(share.save("12345", scope: a, now: now))
try host.setScope(b, now: now)
try expect(!share.save("12345", scope: a, now: now))
try expect(host.take(scope: b, now: now) == nil)
try host.setScope(a, now: now)
try expect(host.take(scope: a, now: now) == nil)
try expect(share.save("12345", scope: a, now: now))
try host.setScope(nil, now: now)
try expect(share.scope(now: now) == nil)
try expect(!share.save("12345", scope: a, now: now))
try host.setScope(a, now: now)
try expect(host.take(scope: a, now: now) == nil)

// Invalid or corrupt disk state cannot create a draft.
let record = root.appendingPathComponent("pending.json")
try Data("invalid".utf8).write(to: record)
try expect(share.scope(now: now) == nil)
try host.setScope(a, now: now)
try expect(share.save("12345", scope: a, now: now))
let data = try Data(contentsOf: record)
let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
expect(state?.count == 2 && state?["scope"] as? String == a)
let draft = state?["draft"] as? [String: Any]
expect(draft?.count == 3 && draft?["ref"] as? String == "12345")
let corrupt = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""12345""#, with: #""bad""#)
try Data(corrupt.utf8).write(to: record)
try expect(host.take(scope: a, now: now) == nil)

// Even if two foreground drains overlap, exactly one may receive the draft.
try expect(share.save("12345", scope: a, now: now))
DispatchQueue.concurrentPerform(iterations: 16) { index in
  do {
    if try host.take(scope: a, now: now) != nil {
      try Data().write(to: root.appendingPathComponent("received-\(index)"))
    }
  } catch {
    preconditionFailure("Concurrent drain failed")
  }
}
let receipts = try FileManager.default.contentsOfDirectory(atPath: root.path)
expect(receipts.filter { $0.hasPrefix("received-") }.count == 1)
