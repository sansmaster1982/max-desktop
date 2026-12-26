#include "outgoing_share.h"

#include <shlobj.h>
#include <wrl/wrappers/corewrappers.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.System.Threading.h>

#include "utils.h"

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Paths = std::vector<std::wstring>;
using namespace winrt::Windows::ApplicationModel::DataTransfer;
using namespace winrt::Windows::Storage;

template <typename T>
const T* Field(const Map* map, const char* key) {
  if (!map) return nullptr;
  const auto it = map->find(Value(key));
  return it == map->end() ? nullptr : std::get_if<T>(&it->second);
}

std::wstring StringField(const Map* map, const char* key) {
  const auto* text = Field<std::string>(map, key);
  if (!text || text->size() > 32767 || text->find('\0') != std::string::npos) return {};
  return std::wstring(winrt::to_hstring(*text));
}

bool CanOpen(const std::wstring& path) {
  static constexpr const wchar_t* extensions[] = {
      L".pdf", L".txt", L".docx", L".xlsx", L".pptx", L".odt", L".ods", L".odp",
      L".csv", L".rtf", L".jpg", L".jpeg", L".png", L".gif", L".webp", L".bmp",
      L".mp3", L".wav", L".ogg", L".opus", L".m4a", L".flac", L".aac", L".mp4",
      L".mov", L".mkv", L".webm", L".avi"};
  const auto dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos) return false;
  for (const auto* extension : extensions) {
    if (_wcsicmp(path.c_str() + dot, extension) == 0) return true;
  }
  return false;
}

bool FileAction(HWND window, const std::wstring& path, bool open) {
  if (path.find_first_of(L"\"<>|*?\r\n") != std::wstring::npos ||
      path.find(L"\\maxim-private-") != std::wstring::npos || !LocalFile(path)) return false;
  if (!open) {
    // Give Explorer the exact item, without interpolating a file name into a command line.
    PIDLIST_ABSOLUTE item = nullptr;
    if (FAILED(SHParseDisplayName(path.c_str(), nullptr, &item, 0, nullptr))) return false;
    const auto result = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
    CoTaskMemFree(item);
    return SUCCEEDED(result);
  }
  if (!CanOpen(path)) return false;
  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
  info.hwnd = window;
  info.lpVerb = L"open";
  info.lpFile = path.c_str();
  info.nShow = SW_SHOWNORMAL;
  return ShellExecuteExW(&info) != FALSE;
}

// Match path_provider_windows and OutgoingFiles. Only hand off the staged
// copies, never the chat download or a private player's decrypted cache.
Paths StagedFiles(const Map* args) {
  const auto* files = Field<flutter::EncodableList>(args, "files");
  wchar_t temp[MAX_PATH]{};
  const auto length = GetTempPathW(ARRAYSIZE(temp), temp);
  if (!length || length >= ARRAYSIZE(temp) || !files || files->empty() || files->size() > 32) return {};
  const auto root = std::wstring(temp) + L"maxim-share\\";
  std::wstring batch;
  Paths paths;
  uint64_t remaining = 1024ull * 1024 * 1024;
  for (const auto& file : *files) {
    const auto* item = std::get_if<Map>(&file);
    const auto path = StringField(item, "path");
    const auto name = StringField(item, "name");
    if (name.empty() || name.find_first_of(L"\\/:\"<>|*?\r\n") != std::wstring::npos ||
        name.back() == L'.' || name.back() == L' ' || !Field<std::string>(item, "mimeType") ||
        path.compare(0, root.size(), root) != 0) return {};
    if (batch.empty()) {
      const auto id = path.substr(root.size(), 36);
      if (id.size() != 36 || id.find_first_not_of(L"0123456789abcdef-") != std::wstring::npos)
        return {};
      batch = root + id + L"\\";
    }
    if (path != batch + std::to_wstring(paths.size()) + L"\\" + name || !LocalFile(path)) return {};
    WIN32_FILE_ATTRIBUTE_DATA data{};
    if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &data) ||
        data.nFileSizeHigh || !data.nFileSizeLow || data.nFileSizeLow > remaining) return {};
    remaining -= data.nFileSizeLow;
    paths.push_back(path);
  }
  return paths;
}

void SupplyFiles(const DataRequest& request, Paths paths) {
  // StorageFile lookup is asynchronous. Never block the Flutter STA on .get().
  const auto deferral = request.GetDeferral();
  try {
    winrt::Windows::System::Threading::ThreadPool::RunAsync(
        [request, deferral, paths = std::move(paths)](const auto&) {
          try {
            std::vector<IStorageItem> items;
            for (const auto& path : paths) {
              if (!LocalFile(path)) throw winrt::hresult_invalid_argument();
              items.push_back(StorageFile::GetFileFromPathAsync(path).get());
            }
            const auto package = request.Data();
            package.Properties().Title(L"MAXIM");
            package.SetStorageItems(items, true);
          } catch (...) {
            // Leave the request empty on failure to prevent a partial transfer.
          }
          deferral.Complete();
        });
  } catch (...) {
    deferral.Complete();
  }
}
}  // namespace

struct OutgoingShare::Request {
  Microsoft::WRL::Wrappers::RoInitializeWrapper runtime{RO_INIT_SINGLETHREADED};
  DataTransferManager manager{nullptr};
  winrt::event_token token{};

  bool Show(HWND window, Paths paths) {
    if (FAILED(runtime) || paths.empty()) return false;
    const auto interop = winrt::get_activation_factory<DataTransferManager, IDataTransferManagerInterop>();
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<DataTransferManager>(), winrt::put_abi(manager)));
    token = manager.DataRequested(
        [paths = std::move(paths), start = GetTickCount64()](
            const DataTransferManager&, const DataRequestedEventArgs& args) mutable {
          // A later OS share action must never replay an earlier selection.
          if (paths.empty() || GetTickCount64() - start > 30000) return;
          SupplyFiles(args.Request(), std::exchange(paths, {}));
        });
    return SUCCEEDED(interop->ShowShareUIForWindow(window));
  }

  ~Request() {
    if (manager) manager.DataRequested(token);
  }
};

OutgoingShare::OutgoingShare(flutter::BinaryMessenger* messenger, HWND window)
    : channel_(messenger, "maxim/attachment_actions", &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this, window](const flutter::MethodCall<Value>& call,
      std::unique_ptr<flutter::MethodResult<Value>> result) {
    const auto& method = call.method_name();
    const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    bool opened = false;
    try {
      if (method == "openFile" || method == "revealFile") {
        opened = FileAction(window, StringField(args, "path"), method == "openFile");
      } else if (method == "shareFiles") {
        request_.reset();
        auto request = std::make_unique<Request>();
        opened = request->Show(window, StagedFiles(args));
        if (opened) request_ = std::move(request);
      } else {
        result->NotImplemented();
        return;
      }
    } catch (...) {
      // WinRT can be unavailable on a particular Windows installation.
    }
    result->Success(Value(opened));
  });
}

OutgoingShare::~OutgoingShare() {
  channel_.SetMethodCallHandler(nullptr);
}
