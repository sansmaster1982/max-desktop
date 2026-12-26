import Foundation
import MobileCoreServices

/// Compiled into both targets. The extension has no access to Runner's chats,
/// credentials or outbox. The group holds only explicitly shared files.
struct IncomingShareStore {
  static let groupID = "group.com.sansmaster.maxim.share"
  static let notificationName = "com.sansmaster.maxim.share.pending"
  static let maxItems = 10
  static let maxBytes = 1024 * 1024 * 1024

  enum Failure: Error { case unavailable, unsupported, tooLarge }

  private let files = FileManager.default
  private let root: URL
  private static let protection: [FileAttributeKey: Any] = [
    .protectionKey: FileProtectionType.complete
  ]

  static func shared() throws -> Self {
    guard let group = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: groupID) else {
      throw Failure.unavailable
    }
    return try Self(root: group.appendingPathComponent("Incoming-v1", isDirectory: true))
  }

  init(root: URL) throws {
    self.root = root
    try Self.prepare(root)
  }

  private static func prepare(_ directory: URL) throws {
    var url = directory
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                          attributes: protection)
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try url.setResourceValues(flags)
  }

  /// Timestamps belong to our own queue. Do not depend on source file dates.
  private func batches() throws -> [URL] {
    let cutoff = Int64((Date().timeIntervalSince1970 - 24 * 3600) * 1000)
    let contents = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    return contents.filter { url in
      let parts = url.lastPathComponent.split(separator: "-", maxSplits: 2)
      guard parts.count == 3, ["staging", "pending"].contains(String(parts[0])),
        let time = Int64(parts[1]), UUID(uuidString: String(parts[2])) != nil else {
        return false
      }
      if time < cutoff {
        try? files.removeItem(at: url)
        return false
      }
      return parts[0] == "pending"
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  func begin() throws -> Batch {
    _ = try batches()
    let id = "\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
    let folder = root.appendingPathComponent("staging-\(id)", isDirectory: true)
    try Self.prepare(folder)
    return Batch(staging: folder, pending: root.appendingPathComponent("pending-\(id)", isDirectory: true))
  }

  final class Batch {
    private let staging: URL
    private let pending: URL
    private var count = 0
    private var bytes = 0

    fileprivate init(staging: URL, pending: URL) {
      self.staging = staging
      self.pending = pending
    }

    func discard() {
      try? FileManager.default.removeItem(at: staging)
    }

    func add(file: URL, suggestedName: String?, type: String) throws {
      let size = try IncomingShareStore.fileSize(file)
      guard size <= IncomingShareStore.maxBytes - bytes else { throw Failure.tooLarge }
      let name = IncomingShareStore.filename(suggestedName, source: file, type: type)
      let target = try destination(name)
      try FileManager.default.copyItem(at: file, to: target)
      try FileManager.default.setAttributes(IncomingShareStore.protection, ofItemAtPath: target.path)
      guard try IncomingShareStore.fileSize(target) == size else { throw Failure.unsupported }
      bytes += size
      count += 1
    }

    func add(png: Data, suggestedName: String?) throws {
      guard !png.isEmpty, png.count <= IncomingShareStore.maxBytes - bytes else { throw Failure.tooLarge }
      let stem = ((suggestedName ?? "Image") as NSString).deletingPathExtension
      let name = IncomingShareStore.filename(stem + ".png", source: nil, type: kUTTypePNG as String)
      try png.write(to: destination(name), options: [.completeFileProtection, .withoutOverwriting])
      bytes += png.count
      count += 1
    }

    private func destination(_ name: String) throws -> URL {
      guard count < IncomingShareStore.maxItems else { throw Failure.tooLarge }
      // Equal filenames are common when sharing from two different directories.
      let slot = staging.appendingPathComponent(String(count), isDirectory: true)
      try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: false,
                                              attributes: IncomingShareStore.protection)
      return slot.appendingPathComponent(name, isDirectory: false)
    }

    func publish() throws {
      guard count > 0 else { throw Failure.unsupported }
      // Only a complete batch is visible to the app, even during an iPad split-view share.
      try FileManager.default.moveItem(at: staging, to: pending)
    }
  }

  /// Called serially by Runner. Move a single batch out of the group before
  /// returning it. Resume and the notification can both arrive for one share.
  func takePending(into privateDirectory: URL) throws -> [[String: String]] {
    guard let batch = try batches().first else { return [] }
    try Self.prepare(privateDirectory)
    let target = privateDirectory.appendingPathComponent(batch.lastPathComponent, isDirectory: true)
    try files.moveItem(at: batch, to: target)
    do {
      let slots = try children(target)
      guard (1...Self.maxItems).contains(slots.count) else { throw Failure.unsupported }
      var bytes = 0
      return try (0..<slots.count).map { index in
        let items = try children(target.appendingPathComponent(String(index), isDirectory: true))
        guard items.count == 1, let file = items.first else { throw Failure.unsupported }
        let size = try Self.fileSize(file)
        guard size <= Self.maxBytes - bytes else { throw Failure.tooLarge }
        bytes += size
        return ["path": file.path, "name": file.lastPathComponent, "mime": Self.mime(file)]
      }
    } catch {
      try? files.removeItem(at: target)
      throw error
    }
  }

  private func children(_ url: URL) throws -> [URL] {
    let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    guard info.isSymbolicLink == false, info.isDirectory == true else { throw Failure.unsupported }
    return try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
  }

  private static func fileSize(_ url: URL) throws -> Int {
    guard url.isFileURL else { throw Failure.unsupported }
    // A provider can finish writing or replace a file at a previously inspected
    // URL. Never reuse a cached size or file type from the previous attempt.
    var current = url
    current.removeAllCachedResourceValues()
    let info = try current.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
    guard info.isSymbolicLink == false, info.isRegularFile == true,
      let size = info.fileSize, size > 0 else { throw Failure.unsupported }
    return size
  }

  private static func filename(_ suggested: String?, source: URL?, type: String) -> String {
    let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
    func clean(_ value: String) -> String {
      value.components(separatedBy: invalid).joined(separator: "_")
        .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }
    var name = clean(suggested ?? "")
    if name.isEmpty { name = clean(source?.lastPathComponent ?? "") }
    if name.isEmpty { name = "File" }
    let namedExt = (name as NSString).pathExtension
    let sourceExt = clean(source?.pathExtension ?? "")
    var ext = namedExt.isEmpty ? sourceExt : namedExt
    var stem = (name as NSString).deletingPathExtension
    // Photos can supply a dotted title and a temporary .tmp URL. Dart uses
    // the actual filename for media classification, even when MIME is known.
    let uti = type as CFString
    if let suffix = UTTypeCopyPreferredTagWithClass(uti, kUTTagClassFilenameExtension)?.takeRetainedValue() {
      let preferred = clean(suffix as String)
      let media = UTTypeConformsTo(uti, kUTTypeImage) || UTTypeConformsTo(uti, kUTTypeAudio)
        || UTTypeConformsTo(uti, kUTTypeMovie)
      func matches(_ value: String) -> Bool {
        guard !value.isEmpty, let declared = UTTypeCreatePreferredIdentifierForTag(
          kUTTagClassFilenameExtension, value as CFString, nil)?.takeRetainedValue() else { return false }
        return UTTypeConformsTo(declared, uti)
      }
      if !preferred.isEmpty && (ext.isEmpty || ext.lowercased() == "tmp" || (media && !matches(ext))) {
        if !namedExt.isEmpty && namedExt.lowercased() != "tmp" { stem = name }
        ext = matches(sourceExt) ? sourceExt : preferred
      }
    }
    if ext.utf8.count > 24 { ext = "" }
    var prefix = ""
    for char in stem {
      guard prefix.utf8.count + String(char).utf8.count <= 190 else { break }
      prefix.append(char)
    }
    if prefix.isEmpty { prefix = "File" }
    return ext.isEmpty ? prefix : "\(prefix).\(ext)"
  }

  private static func mime(_ file: URL) -> String {
    if let type = UTTypeCreatePreferredIdentifierForTag(
      kUTTagClassFilenameExtension, file.pathExtension as CFString, nil)?.takeRetainedValue(),
      let mime = UTTypeCopyPreferredTagWithClass(type, kUTTagClassMIMEType)?.takeRetainedValue() {
      return mime as String
    }
    return "application/octet-stream"
  }
}
