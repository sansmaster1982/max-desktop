import AVFoundation
import Contacts
import CoreFoundation
import Flutter
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var phonebookChannel: FlutterMethodChannel?
  private var officialAppChannel: FlutterMethodChannel?
  private var darkQRShareChannel: FlutterMethodChannel?
  private var callChannel: FlutterMethodChannel?
  private var callScreen: UIViewController?
  private var attachmentExport: AttachmentExport?
  private var attachmentActionsChannel: FlutterMethodChannel?
  private var incomingShareChannel: FlutterMethodChannel?
  private let incomingShareQueue = DispatchQueue(label: "com.sansmaster.maxim.incoming")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Chat history and downloads are private, device-local caches.
    let files = FileManager.default
    if let base = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      var cache = base.appendingPathComponent("Maxim", isDirectory: true)
      try? files.createDirectory(at: cache, withIntermediateDirectories: true)
      var flags = URLResourceValues()
      flags.isExcludedFromBackup = true
      try? cache.setResourceValues(flags)
    }
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "maxim/phonebook", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler(Phonebook.handle)
      phonebookChannel = channel
      installOfficialApp(on: controller)
      installDarkQRShare(on: controller)
      installCalls(on: controller)
      attachmentExport = AttachmentExport(controller: controller)
      installAttachmentActions(on: controller)
      installIncomingShare(on: controller)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func installAttachmentActions(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "maxim/attachment_actions", binaryMessenger: controller.binaryMessenger)
    attachmentActionsChannel = channel
    channel.setMethodCallHandler { [weak controller] call, result in
      guard call.method == "shareFiles" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let owner = controller, let view = owner.viewIfLoaded, view.window != nil,
        owner.presentedViewController == nil, !owner.isBeingDismissed,
        UIApplication.shared.applicationState == .active,
        let share = AttachmentShare(call.arguments) else {
        result(false)
        return
      }
      // Pass file URLs unchanged, including encrypted .darkm files.
      let sheet = UIActivityViewController(activityItems: share.urls, applicationActivities: nil)
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = view
        popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      sheet.completionWithItemsHandler = { _, _, _, _ in
        // The receiving app can read these copies until sharing finishes or is cancelled.
        DispatchQueue.global(qos: .utility).async { share.discard() }
      }
      owner.present(sheet, animated: true)
      result(owner.presentedViewController === sheet)
    }
  }

  private func installIncomingShare(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "maxim/incoming_share", binaryMessenger: controller.binaryMessenger)
    incomingShareChannel = channel
    channel.setMethodCallHandler { [queue = incomingShareQueue] call, result in
      guard call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      queue.async {
        do {
          // Matches path_provider's getTemporaryDirectory() on iOS, so Dart
          // can safely remove only the staged copies after cancellation.
          guard let cache = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first
          else { throw IncomingShareStore.Failure.unavailable }
          let privateDirectory = URL(fileURLWithPath: cache, isDirectory: true)
            .appendingPathComponent("incoming_share", isDirectory: true)
          let items = try IncomingShareStore.shared().takePending(into: privateDirectory)
          DispatchQueue.main.async { result(items) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "share_unavailable", message: "Unable to import files.", details: nil))
          }
        }
      }
    }
    // A share can arrive while Runner stays active in iPad split view. This
    // cross-process signal carries no filenames, payloads or account details.
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
      { _, _, _, _, _ in
        DispatchQueue.main.async {
          guard UIApplication.shared.applicationState == .active,
            let app = UIApplication.shared.delegate as? AppDelegate else { return }
          app.incomingShareChannel?.invokeMethod("pending", arguments: nil)
        }
      }, IncomingShareStore.notificationName as CFString, nil, .deliverImmediately)
  }

  deinit {
    CFNotificationCenterRemoveEveryObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
  }

  private func installOfficialApp(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "one.maxim/official_app", binaryMessenger: controller.binaryMessenger)
    officialAppChannel = channel
    channel.setMethodCallHandler { call, result in
      if call.method == "openMaxWeb" {
        guard call.arguments == nil, UIApplication.shared.applicationState == .active,
          let url = URL(string: "https://web.max.ru/") else {
          result(false)
          return
        }
        // Opening the site is independent of authentication in MAXIM.
        UIApplication.shared.open(url, options: [:]) { opened in
          result(opened)
        }
        return
      }
      guard call.method == "openOfficialMax" else {
        result(FlutterMethodNotImplemented)
        return
      }
      // MAX excludes the domain root from its universal links. Request only
      // the settings page, with no account identifiers or credentials.
      guard call.arguments == nil, UIApplication.shared.applicationState == .active,
        let url = URL(string: "https://max.ru/:settings/privacy") else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
        result(opened)
      }
    }
  }

  private func installDarkQRShare(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "maxim/dark_qr_share", binaryMessenger: controller.binaryMessenger)
    darkQRShareChannel = channel
    channel.setMethodCallHandler { [weak controller] call, result in
      guard call.method == "sharePng" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let png = (call.arguments as? FlutterStandardTypedData)?.data,
        png.count <= 4 * 1024 * 1024,
        png.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
        let image = UIImage(data: png), let pixels = image.cgImage,
        pixels.width == pixels.height, (1...2048).contains(pixels.width) else {
        result(FlutterError(code: "invalid", message: "Некорректное изображение QR.", details: nil))
        return
      }
      guard let owner = controller, let view = owner.viewIfLoaded, view.window != nil,
        owner.presentedViewController == nil, !owner.isBeingDismissed,
        UIApplication.shared.applicationState == .active else {
        result(FlutterError(code: "unavailable", message: "Сейчас нельзя поделиться QR.", details: nil))
        return
      }
      // Only the freshly rendered encrypted QR image. No file, caption or PIN.
      let sheet = UIActivityViewController(
        activityItems: [UIImage(cgImage: pixels)], applicationActivities: nil)
      sheet.excludedActivityTypes = [.saveToCameraRoll]
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = view
        popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      owner.present(sheet, animated: true)
      if owner.presentedViewController === sheet {
        result(nil)
      } else {
        result(FlutterError(code: "unavailable", message: "Сейчас нельзя поделиться QR.", details: nil))
      }
    }
  }

  private func installCalls(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "maxim/ordinary_call", binaryMessenger: controller.binaryMessenger)
    callChannel = channel
    channel.setMethodCallHandler { [weak self, weak channel, weak controller] call, result in
      guard #available(iOS 15.0, *), let self = self, let channel = channel else {
        result(false)
        return
      }
      let current = self.callScreen as? CallScreen
      switch call.method {
      case "isSupported": result(true)
      case "open":
        guard current == nil, let owner = controller, owner.viewIfLoaded?.window != nil,
          owner.presentedViewController == nil, UIApplication.shared.applicationState == .active,
          let options = CallOptions(call.arguments) else {
          result(false)
          return
        }
        let screen = CallScreen(options, channel: channel)
        screen.onClose = { [weak self, weak screen] in
          guard let self = self, let screen = screen, self.callScreen === screen else { return }
          self.callScreen = nil
          channel.invokeMethod("closed", arguments: nil)
        }
        self.callScreen = screen
        owner.present(screen, animated: false)
        result(true)
      case "post": result(current?.post(call.arguments) == true)
      case "close":
        current?.close()
        result(true)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
}

private struct AttachmentShare {
  let urls: [URL]
  private let batch: URL

  init?(_ arguments: Any?) {
    guard let args = arguments as? [String: Any], let items = args["files"] as? [[String: String]],
      (1...32).contains(items.count),
      let cache = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first
      else { return nil }
    // Match path_provider's temporary directory. Allow exactly one batch, with a
    // separate slot per file so that duplicate names from different messages work.
    let prefix = cache + "/maxim-share/"
    let root = URL(fileURLWithPath: cache, isDirectory: true).resolvingSymlinksInPath()
      .appendingPathComponent("maxim-share", isDirectory: true)
    var directory: URL?
    var total = 0
    var files = [URL]()
    for (index, item) in items.enumerated() {
      guard let path = item["path"], path.hasPrefix(prefix), !path.utf8.contains(0),
        let name = item["name"], !name.isEmpty, name != ".", name != "..",
        item["mimeType"] != nil else { return nil }
      let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
      guard parts.count == 3, UUID(uuidString: String(parts[0])) != nil,
        parts[1] == String(index), parts[2] == name else { return nil }
      let folder = root.appendingPathComponent(String(parts[0]), isDirectory: true)
      let url = folder.appendingPathComponent(String(parts[1]), isDirectory: true)
        .appendingPathComponent(name, isDirectory: false)
      guard directory == nil || directory == folder,
        url.resolvingSymlinksInPath().path == url.path,
        let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
        info.isRegularFile == true, info.isSymbolicLink == false,
        let size = info.fileSize, size > 0, size <= 1024 * 1024 * 1024 - total,
        FileManager.default.isReadableFile(atPath: url.path) else { return nil }
      total += size
      directory = folder
      files.append(url)
    }
    guard let directory = directory else { return nil }
    batch = directory
    urls = files
  }

  func discard() {
    guard batch.resolvingSymlinksInPath().path == batch.path else { return }
    try? FileManager.default.removeItem(at: batch)
  }
}

private enum Phonebook {
  private static let queue = DispatchQueue(label: "maxim.phonebook", qos: .userInitiated)

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "lookup" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
      let raw = args["query"] as? String, let phone = args["phone"] as? Bool else {
      result(FlutterError(code: "arguments", message: nil, details: nil))
      return
    }
    let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      result([])
      return
    }
    let store = CNContactStore()
    func lookup() {
      queue.async {
        let response: Any
        if !canRead {
          response = FlutterError(code: "permission", message: nil, details: nil)
        } else {
          do {
            response = try matches(in: store, query: query, phone: phone)
          } catch {
            response = FlutterError(
              code: canRead ? "lookup" : "permission", message: nil, details: nil)
          }
        }
        DispatchQueue.main.async { result(response) }
      }
    }
    if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
      guard args.flag("silent") != true else {
        result(FlutterError(code: "permission", message: nil, details: nil))
        return
      }
      // Recheck the status after the prompt, including limited access on iOS 18.
      store.requestAccess(for: .contacts) { _, _ in lookup() }
    } else {
      lookup()
    }
  }

  private static var canRead: Bool {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    if #available(iOS 18.0, *), status == .limited { return true }
    return status == .authorized
  }

  private static func matches(in store: CNContactStore, query: String, phone: Bool) throws
    -> [[String: String]] {
    let request = CNContactFetchRequest(keysToFetch: [
      CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
      CNContactPhoneNumbersKey as CNKeyDescriptor,
    ])
    request.predicate = phone
      ? CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query))
      : CNContact.predicateForContacts(matchingName: query)
    var rows: [[String: String]] = []
    try store.enumerateContacts(with: request) { contact, stop in
      let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
      for item in contact.phoneNumbers {
        let number = item.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !number.isEmpty else { continue }
        // A phone predicate matches a contact, which may also have unrelated numbers.
        if phone && !isSameNumber(number, query: query) { continue }
        rows.append(["name": name, "number": number])
        if rows.count == 30 {
          stop.pointee = true
          return
        }
      }
    }
    return rows
  }

  private static func isSameNumber(_ number: String, query: String) -> Bool {
    let digits = number.filter { $0.isNumber }
    if !number.hasPrefix("+") {
      if digits.count == 10 { return "+7" + digits == query }
      if digits.count == 11 && digits.first == "8" {
        return "+7" + String(digits.dropFirst()) == query
      }
    }
    return "+" + digits == query
  }
}

private typealias CallObject = [String: Any]

private extension Dictionary where Key == String, Value == Any {
  func only(_ fields: String...) -> Bool { keys.allSatisfy { fields.contains($0) } }

  // NSNumber also bridges 0 and 1 to Bool. Require JSON/Flutter booleans.
  func flag(_ key: String) -> Bool? {
    guard let value = self[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID()
      else { return nil }
    return value.boolValue
  }

  var firstGeneration: Bool { flag("generation") == nil && self["generation"] as? Int == 1 }
}

private enum CallLanguage: String {
  case ru, en, es, pt, fr, uz, be

  func closeTitle(diagnostic: Bool) -> String {
    switch self {
    case .ru: return diagnostic ? "Отмена" : "Завершить"
    case .en: return diagnostic ? "Cancel" : "End call"
    case .es: return diagnostic ? "Cancelar" : "Colgar"
    case .pt: return diagnostic ? "Cancelar" : "Encerrar"
    case .fr: return diagnostic ? "Annuler" : "Raccrocher"
    case .uz: return diagnostic ? "Bekor qilish" : "Tugatish"
    case .be: return diagnostic ? "Скасаваць" : "Завяршыць"
    }
  }
}

private struct CallOptions {
  let language: CallLanguage
  let page: URL
  let check: Bool
  let video: Bool
  let accessAPI: String?
  var diagnostic: Bool { check || accessAPI != nil }

  init?(_ raw: Any?) {
    guard let args = raw as? CallObject,
      args.only("pageUrl", "check", "accessCheck", "video", "title", "apiBaseUrl", "uiLanguage"),
      let code = (args["uiLanguage"] ?? "ru") as? String,
      let language = CallLanguage(rawValue: code),
      let address = args["pageUrl"] as? String, address.utf8.count <= 96,
      address.range(
        of: #"\Ahttp://127\.0\.0\.1:[1-9][0-9]{3,4}/[a-f0-9]{48}/index\.html\z"#,
        options: .regularExpression) != nil,
      let url = URL(string: address), let port = url.port, (1024...65535).contains(port),
      let check = args.flag("check"), let video = args.flag("video"),
      let title = args["title"] as? String, title.utf16.count <= 256,
      args["accessCheck"] == nil || args.flag("accessCheck") != nil else { return nil }
    if args.flag("accessCheck") == true {
      guard !check, !video, let api = args["apiBaseUrl"] as? String,
        Self.validAPI(api) else { return nil }
      accessAPI = api
    } else {
      guard args["apiBaseUrl"] == nil, !(check && video) else { return nil }
      accessAPI = nil
    }
    self.language = language
    self.page = url
    self.check = check
    self.video = video
  }

  static func validAPI(_ address: String) -> Bool {
    guard address.utf8.count <= 8192, address.hasPrefix("https://"),
      address.range(of: #"[\x00-\x20\\@]"#, options: .regularExpression) == nil,
      let url = URLComponents(string: address), let host = url.host,
      !host.isEmpty, host.utf8.count <= 253, !host.hasSuffix("."),
      host.range(of: #"[^a-zA-Z0-9.-]"#, options: .regularExpression) == nil,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      (1...65535).contains(url.port ?? 443) else { return false }
    return true
  }

  // Match the local page's network policy to the mode selected by Flutter.
  func acceptsPolicy(_ policy: String) -> Bool {
    var directives = [String: String]()
    for item in policy.split(separator: ";") {
      let parts = item.split(whereSeparator: { $0.isWhitespace })
      guard let first = parts.first, directives[String(first)] == nil else { return false }
      directives[String(first)] = parts.dropFirst().joined(separator: " ")
    }
    guard directives["default-src"] == "'none'",
      directives["script-src"] == "'self' 'wasm-unsafe-eval'",
      directives["frame-src"] == nil || directives["frame-src"] == "'none'",
      directives["child-src"] == nil || directives["child-src"] == "'none'",
      directives["base-uri"] == "'none'", directives["form-action"] == "'none'",
      let connect = directives["connect-src"] else { return false }
    if check { return connect == "'none'" }
    guard let address = accessAPI else { return connect == "'self' https: wss:" }
    guard let api = URLComponents(string: address), let host = api.host else { return false }
    let port = api.port ?? 443
    let suffix = port == 443 ? "" : ":\(port)"
    return connect == "https://\(host.lowercased())\(suffix)"
  }
}

/// One bridge per document. Dart independently binds the session, recipient and conversation.
private final class CallMessages {
  let options: CallOptions
  private(set) var ready = false
  private(set) var started = false
  private(set) var cancelling = false
  private var tokenRequests = 0
  private var tokenReplied = false
  private var pending = [String: String]()
  private var seen = Set<String>()
  var canCapture: Bool { !options.diagnostic && started && tokenReplied && !cancelling }

  init(_ options: CallOptions) { self.options = options }
  func stop() { cancelling = true }

  private static func parse(_ value: Any?) -> CallObject? {
    guard let text = value as? String, !text.isEmpty, text.utf16.count <= 1_048_576
      else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? CallObject
  }

  static func encode(_ value: CallObject) -> String? {
    guard JSONSerialization.isValidJSONObject(value),
      let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
      else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private static let authReports: Set<String> = [
    "stage_startup", "stage_assets", "stage_authorize", "stage_token", "stage_auth_timeout",
    "stage_auth_network", "stage_auth_denied", "stage_auth_server", "stage_auth_sdk",
    "stage_auth_limit", "error", "cancel",
  ]
  private static let outgoingReports: Set<String> = [
    "permissions", "ringing", "active", "ended", "device_change", "stage_call",
    "stage_permissions", "stage_media", "audio_on", "audio_off", "video_on", "video_off",
  ]

  private func acceptReport(_ name: String) -> Bool {
    if !ready {
      guard name == "ready", !cancelling else { return false }
      ready = true
      return true
    }
    guard started, !options.check else { return false }
    if name == "access_ready" {
      guard options.accessAPI != nil, tokenReplied, !cancelling else { return false }
    } else if !Self.authReports.contains(name) {
      guard !options.diagnostic, Self.outgoingReports.contains(name) else { return false }
    }
    if ["cancel", "ended", "error", "access_ready"].contains(name) { stop() }
    return true
  }

  func receive(_ value: Any?) -> String? {
    guard let obj = Self.parse(value), let type = obj["type"] as? String else { return nil }
    switch type {
    case "report":
      guard obj.only("type", "name"), let name = obj["name"] as? String, acceptReport(name)
        else { return nil }
    case "checked":
      guard options.check, started, !cancelling, obj.only("type", "ok"), obj.flag("ok") != nil
        else { return nil }
      stop()
    case "rpc":
      guard started, !options.check, obj.only("type", "id", "generation", "payload", "op"),
        obj.firstGeneration, let op = obj["op"] as? String,
        let id = obj["id"] as? String, (1...18).contains(id.utf8.count),
        id.utf8.allSatisfy({ (48...57).contains($0) }), !seen.contains(id), seen.count < 128,
        pending.count < 8, let payload = obj["payload"] as? String, payload.utf16.count <= 300_000
        else { return nil }
      switch op {
      case "call_token":
        guard !cancelling, payload == "{}", tokenRequests < (options.diagnostic ? 1 : 2)
          else { return nil }
        tokenRequests += 1
      case "fast_start":
        guard canCapture, let data = Self.parse(payload),
          data.only("conversationId", "internalParams", "isVideo"),
          data.flag("isVideo") == options.video else { return nil }
      case "fast_hangup":
        guard !options.diagnostic, tokenReplied, let data = Self.parse(payload),
          data.only("conversationId", "reason", "internalParams") else { return nil }
        stop()
      default: return nil
      }
      seen.insert(id)
      pending[id] = op
    default: return nil
    }
    return Self.encode(obj)
  }

  private func validConfig(_ config: CallObject) -> Bool {
    guard config.only("appVersion", "apiBaseUrl", "apiKey", "domain", "fastHangup"),
      let address = config["apiBaseUrl"] as? String, CallOptions.validAPI(address),
      config["apiKey"] is String, config["appVersion"] is String, config.flag("fastHangup") != nil,
      config["domain"] is NSNull || config["domain"] is String else { return false }
    return options.accessAPI == nil || options.accessAPI == address
  }

  private func reply(_ obj: CallObject) -> String? {
    guard obj.only("type", "id", "raw"), let id = obj["id"] as? String, let op = pending[id],
      !cancelling || op == "fast_hangup", let raw = Self.parse(obj["raw"]),
      raw.only("ok", "result"), let ok = raw.flag("ok") else { return nil }
    if ok {
      guard let data = raw["result"] as? CallObject else { return nil }
      switch op {
      case "call_token":
        guard data.only("token", "lifetimeTs", "refreshTs"), let token = data["token"] as? String,
          token.utf16.count <= 32768, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          data["lifetimeTs"] is NSNumber, data["refreshTs"] is NSNumber,
          data.flag("lifetimeTs") == nil, data.flag("refreshTs") == nil else { return nil }
        tokenReplied = true
      case "fast_start":
        guard data.only("internalCallerParams", "rejectedParticipants") else { return nil }
      case "fast_hangup":
        guard data.only("success"), data.flag("success") != nil else { return nil }
      default: return nil
      }
    } else if raw["result"] != nil && !(raw["result"] is NSNull) {
      return nil
    }
    pending.removeValue(forKey: id)
    guard let text = Self.encode(raw) else { return nil }
    return Self.encode(["type": "reply", "id": id, "raw": text])
  }

  /// Return a re-encoded, validated message, never executable source.
  func outgoing(_ value: Any?) -> String? {
    guard ready, let obj = Self.parse(value), let type = obj["type"] as? String else { return nil }
    if type == "reply" { return reply(obj) }
    guard !started, !cancelling else { return nil }
    if options.check {
      guard type == "check", obj.count == 1 else { return nil }
    } else {
      guard type == "command", obj.only("type", "method", "args"),
        let args = obj["args"] as? [CallObject], let config = args.last, validConfig(config)
        else { return nil }
      if options.accessAPI != nil {
        guard obj["method"] as? String == "checkAccess", args.count == 1 else { return nil }
      } else {
        guard obj["method"] as? String == "launch", args.count == 2, let intent = args.first,
          intent.only("generation", "mode", "isVideo", "contactId", "title"),
          intent.firstGeneration, intent["mode"] as? String == "outgoing",
          intent.flag("isVideo") == options.video, let title = intent["title"] as? String,
          title.utf16.count <= 256, let peer = intent["contactId"] as? String,
          let number = Int64(peer), number > 0, String(number) == peer else { return nil }
      }
    }
    started = true
    return Self.encode(obj)
  }
}

@available(iOS 15.0, *)
private final class CallScreen: UIViewController, WKNavigationDelegate, WKUIDelegate,
  WKScriptMessageHandler {
  private let channel: FlutterMethodChannel
  private let messages: CallMessages
  private var options: CallOptions { messages.options }
  private var web: WKWebView?
  private var requested = false
  private var accepted = false
  private var prompting = false
  private var closed = false
  private var previousIdleTimer: Bool?
  var onClose: (() -> Void)?

  init(_ options: CallOptions, channel: FlutterMethodChannel) {
    self.messages = CallMessages(options)
    self.channel = channel
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
  }

  required init?(coder: NSCoder) { return nil }
  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 1)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.allowsInlineMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = false
    config.allowsAirPlayForMediaPlayback = false
    config.mediaTypesRequiringUserActionForPlayback = []
    let source = """
      Object.defineProperty(window, 'MaximNative', {value: Object.freeze({
        uiLanguage: '\(options.language.rawValue)',
        postMessage: text => window.webkit.messageHandlers.maximCall.postMessage(text)
      })})
      """
    config.userContentController.addUserScript(WKUserScript(
      source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    config.userContentController.add(self, name: "maximCall")
    let browser = WKWebView(frame: .zero, configuration: config)
    web = browser
    browser.navigationDelegate = self
    browser.uiDelegate = self
    browser.isOpaque = false
    browser.allowsLinkPreview = false
    browser.scrollView.contentInsetAdjustmentBehavior = .never
    browser.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(browser)

    // Native cancel stays available even before the module imports have finished.
    let cancel = UIButton(type: .system)
    cancel.setTitle(options.language.closeTitle(diagnostic: options.diagnostic), for: .normal)
    cancel.setTitleColor(.white, for: .normal)
    cancel.addTarget(self, action: #selector(cancelCall), for: .touchUpInside)
    cancel.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(cancel)
    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      cancel.topAnchor.constraint(equalTo: safe.topAnchor),
      cancel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
      cancel.heightAnchor.constraint(equalToConstant: 44),
      browser.topAnchor.constraint(equalTo: cancel.bottomAnchor),
      browser.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      browser.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      browser.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
    ])
    NotificationCenter.default.addObserver(self, selector: #selector(backgrounded),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    if !options.diagnostic {
      previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
      UIApplication.shared.isIdleTimerDisabled = true
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
      if self?.messages.ready == false { self?.fail("stage_assets") }
    }
    browser.load(URLRequest(url: options.page, cachePolicy: .reloadIgnoringLocalCacheData))
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || presentingViewController == nil { close() }
  }

  // One local main document. No additional navigation, redirected loads or subframes.
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
    guard !closed, !requested, web === webView, action.targetFrame?.isMainFrame == true,
      action.request.httpMethod == "GET", action.request.url == options.page else {
      decisionHandler(.cancel)
      return
    }
    requested = true
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
    guard !closed, requested, !accepted, web === webView, navigation.isForMainFrame,
      let response = navigation.response as? HTTPURLResponse, response.statusCode == 200,
      response.url == options.page, response.mimeType == "text/html",
      let policy = response.value(forHTTPHeaderField: "Content-Security-Policy"),
      options.acceptsPolicy(policy) else {
      decisionHandler(.cancel)
      fail("stage_assets")
      return
    }
    accepted = true
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
    fail("stage_assets")
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error) { fail("stage_assets") }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    fail("stage_assets")
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    fail(!messages.ready ? "stage_assets" : options.diagnostic ? "stage_auth_sdk" : "stage_media")
  }

  private func local(_ origin: WKSecurityOrigin) -> Bool {
    origin.protocol == "http" && origin.host == "127.0.0.1" && origin.port == options.page.port
  }

  private func trusted(_ frame: WKFrameInfo) -> Bool {
    !closed && accepted && frame.isMainFrame && local(frame.securityOrigin)
      && web?.url == options.page && frame.request.url == options.page
  }

  func userContentController(_ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage) {
    guard message.webView === web, message.name == "maximCall", trusted(message.frameInfo),
      let text = messages.receive(message.body) else {
      fail("stage_startup")
      return
    }
    channel.invokeMethod("message", arguments: text)
  }

  func post(_ value: Any?) -> Bool {
    guard !closed, accepted, let browser = web, browser.url == options.page,
      let text = messages.outgoing(value) else { return false }
    // WebKit serializes the argument separately from the constant function body.
    browser.callAsyncJavaScript("window.maximReceive(text)", arguments: ["text": text],
      in: nil, in: .page) { [weak self] result in
        if case .failure = result { self?.fail("stage_startup") }
      }
    return true
  }

  private var mayCapture: Bool {
    !closed && messages.canCapture && viewIfLoaded?.window != nil
      && UIApplication.shared.applicationState != .background && web?.url == options.page
  }

  func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
    guard webView === web, mayCapture, UIApplication.shared.applicationState == .active,
      !prompting, local(origin), trusted(frame) else {
      return .deny
    }
    let required: [AVMediaType]
    switch type {
    case .microphone: required = [.audio]
    case .camera where options.video: required = [.video]
    case .cameraAndMicrophone where options.video: required = [.audio, .video]
    default: return .deny
    }
    prompting = true
    defer { prompting = false }
    for medium in required {
      if AVCaptureDevice.authorizationStatus(for: medium) == .notDetermined {
        _ = await AVCaptureDevice.requestAccess(for: medium)
      }
      guard mayCapture, trusted(frame) else { return .deny }
      guard AVCaptureDevice.authorizationStatus(for: medium) == .authorized else {
        fail("stage_permissions")
        return .deny
      }
    }
    return .grant
  }

  private func report(_ name: String) {
    if let text = CallMessages.encode(["type": "report", "name": name]) {
      channel.invokeMethod("message", arguments: text)
    }
  }

  private func fail(_ stage: String) {
    guard !closed else { return }
    report(stage)
    report("error")
    close()
  }

  private func stopMedia() {
    guard !options.diagnostic, let browser = web else { return }
    browser.setMicrophoneCaptureState(.none, completionHandler: nil)
    if options.video { browser.setCameraCaptureState(.none, completionHandler: nil) }
    if messages.started && browser.url == options.page {
      browser.evaluateJavaScript("window.callsUI?.stopTracks(); window.callsUI?.hangup()",
        completionHandler: nil)
    }
  }

  @objc private func cancelCall() {
    guard !closed else { return }
    guard !options.diagnostic, messages.started, !messages.cancelling else {
      close()
      return
    }
    messages.stop()
    report("cancel")
    stopMedia()
    // Keep the bridge available only for the final fast_hangup and its acknowledgement.
    DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) { [weak self] in self?.close() }
  }

  @objc private func backgrounded() {
    if !closed && !options.diagnostic && !messages.cancelling { report("cancel") }
    close()
  }

  func close() {
    guard !closed else { return }
    closed = true
    messages.stop()
    NotificationCenter.default.removeObserver(self)
    if let previous = previousIdleTimer { UIApplication.shared.isIdleTimerDisabled = previous }
    stopMedia()
    web?.configuration.userContentController.removeScriptMessageHandler(forName: "maximCall")
    web?.configuration.userContentController.removeAllUserScripts()
    web?.navigationDelegate = nil
    web?.uiDelegate = nil
    web?.stopLoading()
    web?.removeFromSuperview()
    web = nil
    if presentingViewController != nil && !isBeingDismissed { dismiss(animated: false) }
    onClose?()
    onClose = nil
  }
}
