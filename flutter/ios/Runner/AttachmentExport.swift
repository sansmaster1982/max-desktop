import Flutter
import UIKit

/// Export a temporary copy through Files. Never write to Documents/<name>
/// before the user confirms, even when that file already exists.
final class AttachmentExport: NSObject, UIDocumentPickerDelegate {
  private let channel: FlutterMethodChannel
  private var pending: FlutterResult?
  private weak var picker: UIDocumentPickerViewController?

  init(controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: "maxim/attachment_export", binaryMessenger: controller.binaryMessenger)
    super.init()
    channel.setMethodCallHandler { [weak self, weak controller] call, result in
      guard call.method == "save" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self = self, self.pending == nil, let controller = controller,
        controller.viewIfLoaded?.window != nil, controller.presentedViewController == nil,
        UIApplication.shared.applicationState == .active,
        let args = call.arguments as? [String: Any], let path = args["path"] as? String,
        let name = args["name"] as? String,
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      else {
        result(FlutterError(code: "unavailable", message: nil, details: nil))
        return
      }
      let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
      let folder = source.deletingLastPathComponent()
      guard source.lastPathComponent == name,
        folder.lastPathComponent.hasPrefix("maxim-private-"),
        folder.deletingLastPathComponent().path == cache.resolvingSymlinksInPath().path,
        FileManager.default.isReadableFile(atPath: source.path)
      else {
        result(FlutterError(code: "invalid", message: nil, details: nil))
        return
      }
      let sheet: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        sheet = UIDocumentPickerViewController(forExporting: [source], asCopy: true)
      } else {
        sheet = UIDocumentPickerViewController(url: source, in: .exportToService)
      }
      sheet.delegate = self
      sheet.modalPresentationStyle = .fullScreen
      self.pending = result
      self.picker = sheet
      controller.present(sheet, animated: true)
      if controller.presentedViewController !== sheet {
        self.finish(sheet, FlutterError(code: "unavailable", message: nil, details: nil))
      }
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(controller, !urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(controller, false)
  }

  private func finish(_ controller: UIDocumentPickerViewController, _ value: Any) {
    guard controller === picker else { return }
    let result = pending
    picker = nil
    pending = nil
    result?(value)
  }
}
