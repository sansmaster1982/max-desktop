#include "maxim_attachments.h"

#include <memory>
#include <string>
#include <vector>

#include "utils.h"

namespace {
using Value = flutter::EncodableValue;
using Response = flutter::MethodResult<Value>;

// Only called from the focused composer's explicit Paste action. Do not
// subscribe to clipboard changes or request any text or file-list data.
void ReadImage(HWND window, Response* response) {
  const UINT png = RegisterClipboardFormatW(L"PNG");
  if (!OpenClipboard(window)) {
    response->Success();
    return;
  }
  const UINT format = png && IsClipboardFormatAvailable(png) ? png : CF_DIB;
  if (IsClipboardFormatAvailable(CF_UNICODETEXT) ||
      !IsClipboardFormatAvailable(format)) {
    CloseClipboard();
    response->Success();
    return;
  }
  const HGLOBAL handle = GetClipboardData(format);
  const SIZE_T bytes = handle ? GlobalSize(handle) : 0;
  const SIZE_T limit = (format == png ? 16u : 40u) * 1024 * 1024;
  if (bytes == 0 || bytes > limit) {
    CloseClipboard();
    response->Error("image_size");
    return;
  }
  const auto* data = static_cast<const uint8_t*>(GlobalLock(handle));
  if (!data) {
    CloseClipboard();
    response->Error("image_unavailable");
    return;
  }
  std::vector<uint8_t> copy(data, data + bytes);
  GlobalUnlock(handle);
  CloseClipboard();
  flutter::EncodableList result;
  result.emplace_back(format == png);
  result.emplace_back(std::move(copy));
  response->Success(Value(std::move(result)));
}
}  // namespace

MaximAttachments::MaximAttachments(flutter::BinaryMessenger* messenger,
                                   HWND window)
    : window_(window),
      channel_(messenger, "maxim/windows_attachments",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<Response> response) {
        if (call.method_name() == "pasteImage") {
          ReadImage(window_, response.get());
        } else if (call.method_name() == "acceptFiles") {
          const bool* enabled = std::get_if<bool>(call.arguments());
          DragAcceptFiles(window_, enabled && *enabled);
          response->Success();
        } else {
          response->NotImplemented();
        }
      });
}

MaximAttachments::~MaximAttachments() {
  channel_.SetMethodCallHandler(nullptr);
  if (IsWindow(window_)) DragAcceptFiles(window_, FALSE);
}

void MaximAttachments::Drop(HDROP data) {
  POINT point{};
  const UINT count = DragQueryFileW(data, 0xffffffff, nullptr, 0);
  if (!DragQueryPoint(data, &point) || count == 0 || count > 20) return;
  flutter::EncodableList result;
  result.emplace_back(static_cast<int32_t>(point.x));
  result.emplace_back(static_cast<int32_t>(point.y));
  for (UINT i = 0; i < count; ++i) {
    const UINT length = DragQueryFileW(data, i, nullptr, 0);
    if (length < 4 || length > 32767) return;
    std::vector<wchar_t> path(length + 1);
    if (DragQueryFileW(data, i, path.data(), length + 1) != length) return;
    // Do not stat remote shares, device paths or mapped network drives.
    if (path[1] != L':' || path[2] != L'\\') return;
    const wchar_t root[] = {path[0], L':', L'\\', 0};
    const UINT drive = GetDriveTypeW(root);
    if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) return;
    result.emplace_back(Utf8FromUtf16(path.data()));
  }
  channel_.InvokeMethod("dropFiles", std::make_unique<Value>(std::move(result)));
}
