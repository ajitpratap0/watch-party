import Foundation
import UniformTypeIdentifiers

enum NetflixShareInput {
  static func read(_ items: [Any], completion: @escaping @Sendable (String?) -> Void) {
    guard items.count == 1, let item = items.first as? NSExtensionItem else {
      completion(nil)
      return
    }
    let caption = item.attributedContentText?.string ?? ""
    let attachments = item.attachments ?? []
    guard let provider = attachments.first else {
      completion(NetflixLink.reference(in: caption))
      return
    }
    guard attachments.count == 1, caption.utf16.count <= 4096 else {
      completion(nil)
      return
    }

    // A URL and plain text on one provider are alternative representations.
    // Treat any separate caption as part of the same untrusted input.
    let parse: @Sendable (String?) -> Void = { text in
      guard let text, text.utf16.count <= 4096 else {
        completion(nil)
        return
      }
      completion(NetflixLink.reference(in: caption.isEmpty ? text : "\(caption)\n\(text)"))
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      _ = provider.loadObject(ofClass: URL.self) { value, error in
        parse(error == nil ? value?.absoluteString : nil)
      }
    } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
      _ = provider.loadObject(ofClass: String.self) { value, error in
        parse(error == nil ? value : nil)
      }
    } else {
      completion(nil)
    }
  }
}
