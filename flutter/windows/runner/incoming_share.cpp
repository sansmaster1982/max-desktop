#include "incoming_share.h"

#include <sddl.h>
#include <shlobj.h>
#include <wrl/client.h>
#include <string>
#include <vector>
#include "utils.h"

namespace {
using Value = flutter::EncodableValue;
using Microsoft::WRL::ComPtr;
constexpr wchar_t kHost[] = L"MAXIM.Share.1";
constexpr wchar_t kArgument[] = L"--maxim-send";
constexpr ULONG_PTR kFiles = 0x4d585331;
constexpr DWORD kMaxBytes = 65536;

std::wstring Executable() {
  wchar_t path[32768]{};
  const auto count = GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  return count && count < ARRAYSIZE(path) ? path : L"";
}

std::wstring UserSid(HANDLE process) {
  HANDLE token = nullptr;
  if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return {};
  alignas(TOKEN_USER) BYTE buffer[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE]{};
  DWORD size = 0;
  const BOOL ok = GetTokenInformation(token, TokenUser, buffer, sizeof(buffer), &size);
  CloseHandle(token);
  LPWSTR sid = nullptr;
  if (!ok || !ConvertSidToStringSidW(
                 reinterpret_cast<TOKEN_USER*>(buffer)->User.Sid, &sid)) return {};
  std::wstring result(sid);
  LocalFree(sid);
  return result;
}

struct ProfileHost {
  std::wstring user;
  std::wstring executable;
  HWND same_build = nullptr;
  HWND other_build = nullptr;
};

// Only edit our own Explorer shortcut and only after an explicit setting change.
bool Shortcut(const bool* enable, bool* enabled) {
  PWSTR directory = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_SendTo, 0, nullptr, &directory))) return false;
  const auto path = std::wstring(directory) + L"\\MAXIM.lnk";
  CoTaskMemFree(directory);
  const auto exe = Executable();
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  if (exe.empty() ||
      FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&link))) ||
      FAILED(link.As(&file))) return false;
  *enabled = false;
  const auto attributes = GetFileAttributesW(path.c_str());
  if (attributes != INVALID_FILE_ATTRIBUTES) {
    wchar_t args[128]{}, target[MAX_PATH]{};
    if ((attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
        FAILED(file->Load(path.c_str(), STGM_READ)) ||
        FAILED(link->GetArguments(args, ARRAYSIZE(args))) ||
        wcscmp(args, kArgument) != 0 ||
        FAILED(link->GetPath(target, ARRAYSIZE(target), nullptr, SLGP_RAWPATH))) return false;
    *enabled = _wcsicmp(target, exe.c_str()) == 0;
    if (enable && !*enable && *enabled) {
      if (!DeleteFileW(path.c_str())) return false;
      *enabled = false;
    }
  } else if (GetLastError() != ERROR_FILE_NOT_FOUND) {
    return false;
  }
  if (enable && *enable && !*enabled) {
    if (FAILED(link->SetPath(exe.c_str())) ||
        FAILED(link->SetArguments(kArgument)) ||
        FAILED(link->SetWorkingDirectory(exe.substr(0, exe.find_last_of(L'\\')).c_str())) ||
        FAILED(file->Save(path.c_str(), TRUE))) return false;
    *enabled = true;
  }
  return true;
}

bool Decode(const wchar_t* command, flutter::EncodableList* files) {
  int argc = 0;
  auto argv = CommandLineToArgvW(command, &argc);
  if (!argv) return false;
  const bool share = argc > 1 && wcscmp(argv[1], kArgument) == 0;
  if (share && argc <= 12) {
    for (int i = 2; i < argc; ++i) {
      if (!LocalFile(argv[i])) {
        files->clear();
        break;
      }
      files->emplace_back(flutter::EncodableMap{
          {Value("path"), Value(Utf8FromUtf16(argv[i]))}});
    }
  }
  LocalFree(argv);
  return share;
}
}  // namespace

bool IncomingShare::RelayToRunning() {
  const auto args = GetCommandLineArguments();
  // The Dart entry point opens the same profile regardless of launch arguments.
  const bool share = !args.empty() && args.front() == "--maxim-send";
  ProfileHost host{UserSid(GetCurrentProcess()), Executable()};
  if (host.user.empty()) {
    MessageBoxW(nullptr, L"Не удалось определить профиль Windows.", L"MAXIM", MB_ICONERROR);
    return true;
  }
  // All installations use one profile. Reserve it before starting Flutter,
  // including the interval before the first window can accept Explorer shares.
  const auto name = L"Local\\MAXIM.Profile." + host.user;
  HANDLE guard = CreateMutexW(nullptr, FALSE, name.c_str());
  const bool first = guard && GetLastError() != ERROR_ALREADY_EXISTS;
  // Older builds publish a window property but do not create the mutex.
  EnumWindows([](HWND candidate, LPARAM param) -> BOOL {
    if (!GetPropW(candidate, kHost)) return TRUE;
    auto& search = *reinterpret_cast<ProfileHost*>(param);
    DWORD pid = 0;
    GetWindowThreadProcessId(candidate, &pid);
    const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return TRUE;
    wchar_t other[32768]{};
    DWORD size = ARRAYSIZE(other);
    const bool same_user = UserSid(process) == search.user;
    const bool match = same_user && !search.executable.empty() &&
                       QueryFullProcessImageNameW(process, 0, other, &size) &&
                       _wcsicmp(other, search.executable.c_str()) == 0;
    CloseHandle(process);
    if (!same_user) return TRUE;
    if (!match) {
      search.other_build = candidate;
      return TRUE;
    }
    search.same_build = candidate;
    return FALSE;
  }, reinterpret_cast<LPARAM>(&host));
  // The primary process keeps its handle until Windows closes it on exit.
  if (first && !host.same_build && !host.other_build) return false;
  if (guard) CloseHandle(guard);
  const HWND found = host.same_build;
  if (!found) {
    // Never send file paths or the command line to another installation.
    MessageBoxW(nullptr, host.other_build
        ? L"Открыта другая версия MAXIM. Закройте её и повторите попытку."
        : L"Профиль MAXIM занят или недоступен. Повторите попытку через несколько секунд.",
        L"MAXIM", MB_ICONINFORMATION);
    return true;
  }
  // Keep one live set of security preferences for this installation.
  // Reopening the shortcut must go through the existing lock screen.
  if (!share) {
    if (IsIconic(found)) ShowWindowAsync(found, SW_RESTORE);
    SetForegroundWindow(found);
    return true;
  }
  auto command = GetCommandLineW();
  COPYDATASTRUCT packet{kFiles, static_cast<DWORD>((wcslen(command) + 1) * sizeof(wchar_t)), command};
  DWORD_PTR result = 0;
  SendMessageTimeoutW(found, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&packet),
                      SMTO_ABORTIFHUNG, 3000, &result);
  if (result) {
    if (IsIconic(found)) ShowWindow(found, SW_RESTORE);
    SetForegroundWindow(found);
  } else {
    MessageBeep(MB_ICONWARNING);
  }
  // A second instance must not open the active profile when the first hangs.
  return true;
}

IncomingShare::IncomingShare(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window), channel_(messenger, "maxim/incoming_share",
                                &flutter::StandardMethodCodec::GetInstance()) {
  flutter::EncodableList files;
  if (Decode(GetCommandLineW(), &files)) {
    if (files.empty()) failed_ = true;
    else pending_.push_back(std::move(files));
  }
  channel_.SetMethodCallHandler([this](const flutter::MethodCall<Value>& call,
                          std::unique_ptr<flutter::MethodResult<Value>> response) {
    if (call.method_name() == "takePending") {
      if (!pending_.empty()) {
        auto batch = std::move(pending_.front());
        pending_.pop_front();
        response->Success(Value(std::move(batch)));
      } else if (failed_) {
        failed_ = false;
        response->Error("invalid_files");
      } else {
        response->Success(Value(flutter::EncodableList{}));
      }
    } else if (call.method_name() == "sendTo") {
      bool enabled = false;
      const auto* args = call.arguments();
      if (Shortcut(args ? std::get_if<bool>(args) : nullptr, &enabled)) {
        response->Success(Value(enabled));
      } else {
        response->Error("shortcut");
      }
    } else {
      response->NotImplemented();
    }
  });
  SetPropW(window_, kHost, reinterpret_cast<HANDLE>(static_cast<INT_PTR>(1)));
}

IncomingShare::~IncomingShare() {
  RemovePropW(window_, kHost);
  channel_.SetMethodCallHandler(nullptr);
}

bool IncomingShare::Receive(const COPYDATASTRUCT* packet) {
  if (!packet || packet->dwData != kFiles || !packet->lpData ||
      packet->cbData < 2 || packet->cbData > kMaxBytes ||
      packet->cbData % sizeof(wchar_t)) return false;
  const auto command = static_cast<const wchar_t*>(packet->lpData);
  if (command[packet->cbData / sizeof(wchar_t) - 1]) return false;
  flutter::EncodableList files;
  if (!Decode(command, &files)) return false;
  if (files.empty() || pending_.size() >= 4) failed_ = true;
  else pending_.push_back(std::move(files));
  channel_.InvokeMethod("pending", nullptr);
  return true;
}
