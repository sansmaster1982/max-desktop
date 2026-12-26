import CoreFoundation
import MobileCoreServices
import UIKit

/// The extension never logs in or sends messages. The user chooses the chat
/// and confirms sending in Runner, including when it was previously closed.
final class ShareViewController: UIViewController {
  private let status = UILabel()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let confirm = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private var providers: [NSItemProvider] = []
  private var batch: IncomingShareStore.Batch?
  private var progress: Progress?
  private let russian = Locale.preferredLanguages.first?.hasPrefix("ru") == true

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let title = UILabel()
    title.text = "MAXIM"
    title.font = .preferredFont(forTextStyle: .title1)
    title.adjustsFontForContentSizeCategory = true
    title.textAlignment = .center
    status.numberOfLines = 0
    status.font = .preferredFont(forTextStyle: .body)
    status.adjustsFontForContentSizeCategory = true
    status.textAlignment = .center
    status.text = russian
      ? "После переноса откройте MAXIM, выберите чат и подтвердите отправку."
      : "After importing, open MAXIM, choose a chat and confirm sending."
    confirm.setTitle(russian ? "Перенести в MAXIM" : "Import into MAXIM", for: .normal)
    confirm.addTarget(self, action: #selector(begin), for: .touchUpInside)
    cancel.setTitle(russian ? "Отмена" : "Cancel", for: .normal)
    cancel.addTarget(self, action: #selector(cancelShare), for: .touchUpInside)
    spinner.hidesWhenStopped = true
    spinner.isHidden = true
    let stack = UIStackView(arrangedSubviews: [title, status, spinner, confirm, cancel])
    stack.axis = .vertical
    stack.spacing = 12
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.addSubview(stack)
    let safe = view.safeAreaLayoutGuide
    let content = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: safe.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
      confirm.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    preferredContentSize = CGSize(width: 420, height: 320)
    providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }
    if providers.isEmpty || providers.count > IncomingShareStore.maxItems {
      fail(IncomingShareStore.Failure.tooLarge)
    }
  }

  @objc private func begin() {
    guard batch == nil else { return }
    confirm.isHidden = true
    spinner.startAnimating()
    isModalInPresentation = true
    do {
      batch = try IncomingShareStore.shared().begin()
      load(0)
    } catch {
      fail(error)
    }
  }

  private func load(_ index: Int) {
    guard let batch = batch else { return }
    guard index < providers.count else {
      do {
        try batch.publish()
        self.batch = nil
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName(rawValue: IncomingShareStore.notificationName as CFString), nil, nil, true)
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
      } catch {
        fail(error)
      }
      return
    }
    status.text = russian ? "Переносим файл \(index + 1) из \(providers.count)…"
      : "Importing file \(index + 1) of \(providers.count)…"
    let provider = providers[index]
    // Prefer the original representation over a thumbnail or a serialized URL.
    let types = provider.registeredTypeIdentifiers.filter { identifier in
      let uti = identifier as CFString
      return UTTypeConformsTo(uti, kUTTypeData) && !UTTypeConformsTo(uti, kUTTypeURL)
    }
    let type = types.first {
      UTTypeCopyPreferredTagWithClass($0 as CFString, kUTTagClassFilenameExtension)?.takeRetainedValue() != nil
    } ?? types.first
    guard let identifier = type else {
      if provider.hasItemConformingToTypeIdentifier(kUTTypeFileURL as String) {
        loadScopedFile(provider, index: index, batch: batch)
      } else {
        loadImage(provider, index: index, batch: batch)
      }
      return
    }
    // iOS deletes this temporary file as soon as the callback returns.
    progress = provider.loadFileRepresentation(forTypeIdentifier: identifier) { [weak self] url, error in
      guard let url = url else {
        DispatchQueue.main.async {
          guard self?.batch === batch else { return }
          if provider.canLoadObject(ofClass: UIImage.self) {
            self?.loadImage(provider, index: index, batch: batch)
          } else if provider.hasItemConformingToTypeIdentifier(kUTTypeFileURL as String) {
            self?.loadScopedFile(provider, index: index, batch: batch)
          } else {
            self?.fail(error ?? IncomingShareStore.Failure.unsupported)
          }
        }
        return
      }
      let result = Result { try batch.add(file: url, suggestedName: provider.suggestedName, type: identifier) }
      DispatchQueue.main.async { self?.advance(batch, index, result) }
    }
  }

  private func loadScopedFile(_ provider: NSItemProvider, index: Int, batch: IncomingShareStore.Batch) {
    provider.loadItem(forTypeIdentifier: kUTTypeFileURL as String, options: nil) {
      [weak self] item, _ in
      let result = Result {
        let file = (item as? URL) ?? (item as? Data).flatMap {
          URL(dataRepresentation: $0, relativeTo: nil)
        }
        guard let url = file, url.isFileURL, url.startAccessingSecurityScopedResource() else {
          throw IncomingShareStore.Failure.unsupported
        }
        defer { url.stopAccessingSecurityScopedResource() }
        try batch.add(file: url, suggestedName: provider.suggestedName, type: kUTTypeData as String)
      }
      DispatchQueue.main.async { self?.advance(batch, index, result) }
    }
  }

  private func loadImage(_ provider: NSItemProvider, index: Int, batch: IncomingShareStore.Batch) {
    guard provider.canLoadObject(ofClass: UIImage.self) else {
      fail(IncomingShareStore.Failure.unsupported)
      return
    }
    progress = provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
      let result = Result {
        guard let image = object as? UIImage else { throw IncomingShareStore.Failure.unsupported }
        // Only object-only providers need PNG encoding. Bound decoded pixels
        // here because share extensions have a much smaller memory budget.
        guard image.size.width * image.size.height * image.scale * image.scale <= 8_000_000 else {
          throw IncomingShareStore.Failure.tooLarge
        }
        guard let png = image.pngData() else { throw IncomingShareStore.Failure.unsupported }
        try batch.add(png: png, suggestedName: provider.suggestedName)
      }
      DispatchQueue.main.async { self?.advance(batch, index, result) }
    }
  }

  private func advance(_ current: IncomingShareStore.Batch, _ index: Int, _ result: Result<Void, Error>) {
    guard batch === current else { return }
    switch result {
    case .success: load(index + 1)
    case .failure(let error): fail(error)
    }
  }

  private func fail(_ error: Error) {
    batch?.discard()
    batch = nil
    spinner.stopAnimating()
    confirm.isHidden = true
    isModalInPresentation = false
    if let reason = error as? IncomingShareStore.Failure, reason == .tooLarge {
      status.text = russian ? "Выберите до 10 файлов общим размером до 1 ГБ. Большие изображения сохраните в «Файлы» и поделитесь оттуда."
        : "Select up to 10 files totalling up to 1 GB. Save large images to Files and share them from there."
    } else {
      status.text = russian ? "Не удалось перенести файлы. Проверьте, что они загружены на устройство."
        : "Could not import the files. Check that they are downloaded on this device."
    }
    cancel.setTitle(russian ? "Закрыть" : "Close", for: .normal)
  }

  @objc private func cancelShare() {
    progress?.cancel()
    batch?.discard()
    batch = nil
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }
}
