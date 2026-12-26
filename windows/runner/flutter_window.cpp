#include "flutter_window.h"

#include <shellapi.h>
#include <string>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
using Value = flutter::EncodableValue;
constexpr UINT kAlertClick = WM_APP + 0x351;
constexpr UINT kAlertId = 0x4d41;

template <typename T>
const T* AlertOption(const flutter::EncodableMap* map, const char* key) {
  if (!map) return nullptr;
  const auto it = map->find(Value(std::string(key)));
  return it == map->end() ? nullptr : std::get_if<T>(&it->second);
}

void ClearBalloon(HWND window) {
  KillTimer(window, kAlertId);
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = kAlertId;
  Shell_NotifyIconW(NIM_DELETE, &icon);
}

// The icon exists only while a system notification is pending. Do not
// register a permanent tray app, steal focus or queue stale notifications.
bool ShowBalloon(HWND window, const std::string& body, bool sound) {
  if (body.empty() || body.size() > 512) return false;
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = kAlertId;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  icon.uCallbackMessage = kAlertClick;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"MAXIM");
  wcscpy_s(icon.szInfoTitle, L"MAXIM");
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, body.c_str(), -1,
                           icon.szInfo, ARRAYSIZE(icon.szInfo))) return false;
  if (!Shell_NotifyIconW(NIM_MODIFY, &icon) &&
      !Shell_NotifyIconW(NIM_ADD, &icon)) return false;
  icon.uFlags = NIF_INFO | NIF_REALTIME;
  icon.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  if (!sound) icon.dwInfoFlags |= NIIF_NOSOUND;
  if (!SetTimer(window, kAlertId, 20000, nullptr) ||
      !Shell_NotifyIconW(NIM_MODIFY, &icon)) {
    ClearBalloon(window);
    return false;
  }
  return true;
}

void SignalMessage(HWND window, const Value* arguments) {
  const auto* options = arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
  const bool* flash = AlertOption<bool>(options, "flash");
  if (!options || (flash && *flash)) {
    FLASHWINFO info{sizeof(FLASHWINFO), window, FLASHW_TRAY, 3, 0};
    FlashWindowEx(&info);
  }
  if (!options) return;
  QUERY_USER_NOTIFICATION_STATE state{};
  if (FAILED(SHQueryUserNotificationState(&state)) ||
      state != QUNS_ACCEPTS_NOTIFICATIONS) return;
  const bool* play = AlertOption<bool>(options, "sound");
  const bool sound = play && *play;
  const auto* body = AlertOption<std::string>(options, "body");
  if (body && ShowBalloon(window, *body, sound)) return;
  // No banner requested or no shell icon available. Respect the user's
  // system sound scheme rather than shipping an audio file.
  if (sound) MessageBeep(MB_ICONASTERISK);
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  attachments_ = std::make_unique<MaximAttachments>(
      flutter_controller_->engine()->messenger(), GetHandle());
  incoming_ = std::make_unique<IncomingShare>(
      flutter_controller_->engine()->messenger(), GetHandle());
  outgoing_ = std::make_unique<OutgoingShare>(
      flutter_controller_->engine()->messenger(), GetHandle());
  alerts_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "maxim/local_alerts",
      &flutter::StandardMethodCodec::GetInstance());
  alerts_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        const HWND window = GetHandle();
        const bool show = call.method_name() == "show";
        if (!show && call.method_name() != "clear") {
          result->NotImplemented();
          return;
        }
        // Recheck focus on the UI thread, including modal file dialogs.
        const HWND active = GetForegroundWindow();
        if (window && !show) {
          ClearBalloon(window);
          FLASHWINFO info{sizeof(FLASHWINFO), window, FLASHW_STOP, 0, 0};
          FlashWindowEx(&info);
        } else if (window && (IsIconic(window) ||
                              (active && GetAncestor(active, GA_ROOTOWNER) != window))) {
          SignalMessage(window, call.arguments());
        }
        result->Success();
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (GetHandle()) ClearBalloon(GetHandle());
  if (alerts_) alerts_->SetMethodCallHandler(nullptr);
  alerts_.reset();
  attachments_.reset();
  incoming_.reset();
  outgoing_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_DESTROY || (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE)) {
    ClearBalloon(hwnd);
  }
  if (message == WM_TIMER && wparam == kAlertId) {
    ClearBalloon(hwnd);
    return 0;
  }
  if (message == kAlertClick && wparam == kAlertId) {
    if (lparam == NIN_BALLOONUSERCLICK || lparam == WM_LBUTTONUP) {
      ClearBalloon(hwnd);
      if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
      SetForegroundWindow(hwnd);
    }
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_COPYDATA:
      return incoming_ && incoming_->Receive(reinterpret_cast<const COPYDATASTRUCT*>(lparam));
    case WM_DROPFILES: {
      const auto data = reinterpret_cast<HDROP>(wparam);
      if (attachments_) attachments_->Drop(data);
      DragFinish(data);
      return 0;
    }
    case WM_GETMINMAXINFO: {
      auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
      const int dpi = static_cast<int>(::GetDpiForWindow(hwnd));
      limits->ptMinTrackSize.x = MulDiv(900, dpi, 96);
      limits->ptMinTrackSize.y = MulDiv(570, dpi, 96);
      return 0;
    }
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
