import UIKit

final class ShareViewController: UIViewController {
  private let message = UILabel()
  private let saveButton = UIButton(type: .system)
  private let closeButton = UIButton(type: .system)
  private let storage = DispatchQueue(label: "app.watchparty.share.storage")
  private var review: (store: NetflixShareStore, scope: String, ref: String)?
  private var saved = false

  override func viewDidLoad() {
    super.viewDidLoad()
    configureView()
    guard let store = NetflixShareStore.configured else {
      unavailable()
      return
    }
    // Capture the account boundary before asking the host app for content.
    storage.async { [weak self] in
      let scope = try? store.scope()
      DispatchQueue.main.async { [weak self] in
        guard let scope else {
          self?.unavailable()
          return
        }
        self?.loadShare(store: store, scope: scope)
      }
    }
  }

  private func loadShare(store: NetflixShareStore, scope: String) {
    NetflixShareInput.read(extensionContext?.inputItems ?? []) { [weak self] ref in
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        guard let ref else {
          self.invalid()
          return
        }
        self.review = (store, scope, ref)
        self.message.text = "Save Netflix title \(ref) for review in SyncRoom? "
          + "This replaces any pending draft. Nothing is sent to a room."
        self.saveButton.isHidden = false
        UIAccessibility.post(notification: .layoutChanged, argument: self.message)
      }
    }
  }

  @objc private func save() {
    guard let review else { return }
    self.review = nil
    saveButton.isHidden = true
    closeButton.isEnabled = false
    storage.async { [weak self] in
      let stored = try? review.store.save(review.ref, scope: review.scope)
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.closeButton.isEnabled = true
        guard stored == true else {
          self.unavailable()
          return
        }
        self.saved = true
        self.message.text = "Draft saved. Open SyncRoom within 10 minutes to review it."
        self.closeButton.setTitle("Done", for: .normal)
        UIAccessibility.post(notification: .layoutChanged, argument: self.message)
      }
    }
  }

  @objc private func close() {
    if saved {
      extensionContext?.completeRequest(returningItems: nil)
    } else {
      extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
  }

  private func invalid() {
    message.text = "Share a single Netflix title link, or paste it in SyncRoom."
  }

  private func unavailable() {
    message.text = "Open SyncRoom and check that you’re signed in. You can also paste the link there."
  }

  private func configureView() {
    view.backgroundColor = .systemBackground
    let heading = UILabel()
    heading.text = "SyncRoom"
    heading.font = .preferredFont(forTextStyle: .title1)
    heading.adjustsFontForContentSizeCategory = true
    heading.accessibilityTraits = .header
    message.font = .preferredFont(forTextStyle: .body)
    message.adjustsFontForContentSizeCategory = true
    message.numberOfLines = 0
    message.text = "Checking link…"
    saveButton.configuration = .filled()
    saveButton.setTitle("Save draft", for: .normal)
    saveButton.isHidden = true
    saveButton.addTarget(self, action: #selector(save), for: .touchUpInside)
    closeButton.setTitle("Cancel", for: .normal)
    closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)

    let stack = UIStackView(arrangedSubviews: [heading, message, saveButton, closeButton])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.addSubview(stack)
    let safe = view.safeAreaLayoutGuide
    let content = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: safe.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
      saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      closeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }
}
