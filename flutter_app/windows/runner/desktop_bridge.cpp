#include "desktop_bridge.h"

#include <shellapi.h>
#include <shobjidl.h>

#include <cstring>
#include <limits>
#include <utility>

#include "utils.h"
#include "win32_window.h"

namespace {

constexpr size_t kMaxExternalUrlLength = 4096;
constexpr size_t kHttpSchemeLength = 7;
constexpr size_t kHttpsSchemeLength = 8;

char ToLowerAscii(char ch) {
  if (ch >= 'A' && ch <= 'Z') {
    return static_cast<char>(ch - 'A' + 'a');
  }
  return ch;
}

bool StartsWithIgnoreCase(const std::string& value, const char* prefix) {
  const size_t prefix_length = std::strlen(prefix);
  if (value.size() < prefix_length) {
    return false;
  }
  for (size_t i = 0; i < prefix_length; ++i) {
    if (ToLowerAscii(value[i]) != ToLowerAscii(prefix[i])) {
      return false;
    }
  }
  return true;
}

bool IsValidPort(const std::string& port) {
  if (port.empty() || port.size() > static_cast<size_t>(5)) {
    return false;
  }
  unsigned int value = 0;
  for (char ch : port) {
    if (ch < '0' || ch > '9') {
      return false;
    }
    value = value * 10u + static_cast<unsigned int>(ch - '0');
  }
  return value <= 65535u;
}

bool IsValidExternalUrl(const std::string& url) {
  if (url.empty() || url.size() > kMaxExternalUrlLength) {
    return false;
  }
  for (char ch : url) {
    const unsigned char byte = static_cast<unsigned char>(ch);
    if (byte <= 0x20 || byte == 0x7F) {
      return false;
    }
  }

  size_t scheme_length = 0;
  if (url.size() > kHttpsSchemeLength &&
      StartsWithIgnoreCase(url, "https://")) {
    scheme_length = kHttpsSchemeLength;
  } else if (url.size() > kHttpSchemeLength &&
             StartsWithIgnoreCase(url, "http://")) {
    scheme_length = kHttpSchemeLength;
  } else {
    return false;
  }

  size_t authority_end = url.find_first_of("/?#", scheme_length);
  if (authority_end == std::string::npos) {
    authority_end = url.size();
  }
  if (authority_end <= scheme_length) {
    return false;
  }
  std::string authority =
      url.substr(scheme_length, authority_end - scheme_length);

  const size_t at_pos = authority.rfind('@');
  if (at_pos != std::string::npos) {
    if (at_pos + 1 >= authority.size()) {
      return false;
    }
    authority = authority.substr(at_pos + 1);
  }
  if (authority.empty() || authority.find('\\') != std::string::npos) {
    return false;
  }

  if (authority[0] == '[') {
    const size_t close_pos = authority.find(']');
    if (close_pos == std::string::npos || close_pos <= 1) {
      return false;
    }
    const std::string ipv6_host = authority.substr(1, close_pos - 1);
    for (char ch : ipv6_host) {
      const bool allowed = (ch >= '0' && ch <= '9') ||
                           (ch >= 'a' && ch <= 'f') ||
                           (ch >= 'A' && ch <= 'F') || ch == ':' ||
                           ch == '.' || ch == '%';
      if (!allowed) {
        return false;
      }
    }
    if (close_pos + 1 < authority.size()) {
      if (authority[close_pos + 1] != ':') {
        return false;
      }
      return IsValidPort(authority.substr(close_pos + 2));
    }
    return true;
  }

  const size_t colon_pos = authority.rfind(':');
  std::string host = authority;
  if (colon_pos != std::string::npos) {
    if (authority.find(':') != colon_pos) {
      return false;
    }
    if (!IsValidPort(authority.substr(colon_pos + 1))) {
      return false;
    }
    host = authority.substr(0, colon_pos);
  }
  if (host.empty() || host.front() == '.' || host.back() == '.') {
    return false;
  }

  bool has_label_char = false;
  for (char ch : host) {
    const unsigned char byte = static_cast<unsigned char>(ch);
    if (byte >= 0x80) {
      has_label_char = true;
      continue;
    }
    if (ch == '.') {
      if (!has_label_char) {
        return false;
      }
      has_label_char = false;
      continue;
    }
    const bool allowed = (ch >= 'a' && ch <= 'z') ||
                         (ch >= 'A' && ch <= 'Z') ||
                         (ch >= '0' && ch <= '9') || ch == '-' || ch == '_';
    if (!allowed) {
      return false;
    }
    has_label_char = true;
  }
  return has_label_char;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty() ||
      utf8.size() > static_cast<size_t>((std::numeric_limits<int>::max)())) {
    return std::wstring();
  }
  const int input_length = static_cast<int>(utf8.size());
  UINT flags = MB_ERR_INVALID_CHARS;
  int needed = ::MultiByteToWideChar(CP_UTF8, flags, utf8.data(), input_length,
                                     nullptr, 0);
  if (needed <= 0) {
    flags = 0;
    needed = ::MultiByteToWideChar(CP_UTF8, flags, utf8.data(), input_length,
                                   nullptr, 0);
  }
  if (needed <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  const int written = ::MultiByteToWideChar(
      CP_UTF8, flags, utf8.data(), input_length, &wide[0], needed);
  if (written <= 0) {
    return std::wstring();
  }
  wide.resize(static_cast<size_t>(written));
  return wide;
}

bool OpenExternalUrl(const std::string& url) {
  if (!IsValidExternalUrl(url)) {
    return false;
  }
  const std::wstring wide_url = Utf8ToWide(url);
  if (wide_url.empty()) {
    return false;
  }
  const HINSTANCE result = ::ShellExecuteW(
      nullptr, L"open", wide_url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
}

HRESULT PickFolder(HWND owner, std::wstring* out_path, bool* cancelled) {
  if (out_path == nullptr || cancelled == nullptr) {
    return E_POINTER;
  }
  *cancelled = false;
  Microsoft::WRL::ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = ::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) {
    return hr;
  }
  DWORD options = 0;
  hr = dialog->GetOptions(&options);
  if (FAILED(hr)) {
    return hr;
  }
  hr = dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                          FOS_PATHMUSTEXIST);
  if (FAILED(hr)) {
    return hr;
  }
  hr = dialog->Show(owner);
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    *cancelled = true;
    return S_OK;
  }
  if (FAILED(hr)) {
    return hr;
  }
  Microsoft::WRL::ComPtr<IShellItem> item;
  hr = dialog->GetResult(&item);
  if (FAILED(hr)) {
    return hr;
  }
  PWSTR path = nullptr;
  hr = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
  if (FAILED(hr)) {
    return hr;
  }
  if (path == nullptr) {
    return E_FAIL;
  }
  *out_path = path;
  ::CoTaskMemFree(path);
  return S_OK;
}

const flutter::EncodableMap* GetArgumentsMap(
    const flutter::EncodableValue* arguments) {
  if (arguments == nullptr ||
      !std::holds_alternative<flutter::EncodableMap>(*arguments)) {
    return nullptr;
  }
  return &std::get<flutter::EncodableMap>(*arguments);
}

std::string ReadString(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end() || !std::holds_alternative<std::string>(it->second)) {
    return std::string();
  }
  return std::get<std::string>(it->second);
}

bool ReadBool(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return false;
  }
  if (const auto* bool_value = std::get_if<bool>(&it->second)) {
    return *bool_value;
  }
  if (const auto* i32_value = std::get_if<int32_t>(&it->second)) {
    return *i32_value != 0;
  }
  if (const auto* i64_value = std::get_if<int64_t>(&it->second)) {
    return *i64_value != 0;
  }
  return false;
}

int64_t ReadInt64(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return 0;
  }
  if (const auto* i32_value = std::get_if<int32_t>(&it->second)) {
    return static_cast<int64_t>(*i32_value);
  }
  if (const auto* i64_value = std::get_if<int64_t>(&it->second)) {
    return *i64_value;
  }
  if (const auto* double_value = std::get_if<double>(&it->second)) {
    return static_cast<int64_t>(*double_value);
  }
  return 0;
}

bool ParseSnapshot(const flutter::EncodableValue* arguments,
                   SystemMediaSnapshot* snapshot) {
  if (snapshot == nullptr) {
    return false;
  }
  const flutter::EncodableMap* map = GetArgumentsMap(arguments);
  if (map == nullptr) {
    return false;
  }
  snapshot->id = ReadString(*map, "id");
  snapshot->title = ReadString(*map, "title");
  snapshot->artist = ReadString(*map, "artist");
  snapshot->album = ReadString(*map, "album");
  snapshot->duration_ms = ReadInt64(*map, "durationMs");
  snapshot->artwork_uri = ReadString(*map, "artworkUri");
  snapshot->position_ms = ReadInt64(*map, "positionMs");
  snapshot->playing = ReadBool(*map, "playing");
  snapshot->loading = ReadBool(*map, "loading");
  snapshot->buffering = ReadBool(*map, "buffering");
  snapshot->can_next = ReadBool(*map, "canNext");
  snapshot->can_previous = ReadBool(*map, "canPrevious");
  snapshot->intent_epoch = ReadInt64(*map, "intentEpoch");
  return true;
}

std::string ReadUrlArgument(const flutter::EncodableValue* arguments) {
  if (arguments == nullptr) {
    return std::string();
  }
  if (const auto* direct = std::get_if<std::string>(arguments)) {
    return *direct;
  }
  const flutter::EncodableMap* map = GetArgumentsMap(arguments);
  if (map == nullptr) {
    return std::string();
  }
  std::string value = ReadString(*map, "url");
  if (value.empty()) {
    value = ReadString(*map, "uri");
  }
  return value;
}

std::string GetAppVersion() {
#ifdef FLUTTER_VERSION
  std::string version = FLUTTER_VERSION;
#else
  std::string version = "0.0.0";
#endif
  const size_t begin = version.find_first_not_of(" \t\r\n");
  if (begin == std::string::npos) {
    return std::string();
  }
  const size_t end = version.find_last_not_of(" \t\r\n");
  return version.substr(begin, end - begin + 1);
}

}  // namespace

DesktopBridge::DesktopBridge(flutter::BinaryMessenger* messenger,
                             Win32Window* window,
                             SystemMedia* system_media)
    : window_(window),
      system_media_(system_media),
      closed_(false),
      events_(std::make_shared<EventState>()),
      method_channel_(messenger, "dev.slimmusic.app/desktop",
                      &flutter::StandardMethodCodec::GetInstance()),
      event_channel_(messenger, "dev.slimmusic.app/desktop/events",
                     &flutter::StandardMethodCodec::GetInstance()) {
  method_channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  const std::shared_ptr<EventState> state = events_;
  event_channel_.SetStreamHandler(
      std::make_unique<
          flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
          [state](const flutter::EncodableValue*,
                  std::unique_ptr<
                      flutter::EventSink<flutter::EncodableValue>>&& events)
              -> std::unique_ptr<
                  flutter::StreamHandlerError<flutter::EncodableValue>> {
            state->sink = std::move(events);
            return nullptr;
          },
          [state](const flutter::EncodableValue*)
              -> std::unique_ptr<
                  flutter::StreamHandlerError<flutter::EncodableValue>> {
            state->sink.reset();
            return nullptr;
          }));
}

DesktopBridge::~DesktopBridge() {
  Close();
}

void DesktopBridge::Close() {
  if (closed_) {
    return;
  }
  closed_ = true;
  if (events_) {
    events_->sink.reset();
  }
  method_channel_.SetMethodCallHandler(nullptr);
  event_channel_.SetStreamHandler(nullptr);
}

void DesktopBridge::SendMediaCommand(MediaCommand command,
                                     int64_t position_ms) {
  if (closed_) {
    return;
  }
  const char* command_name = "toggle";
  switch (command) {
    case MediaCommand::Play:
      command_name = "play";
      break;
    case MediaCommand::Pause:
      command_name = "pause";
      break;
    case MediaCommand::Toggle:
      command_name = "toggle";
      break;
    case MediaCommand::Next:
      command_name = "next";
      break;
    case MediaCommand::Previous:
      command_name = "previous";
      break;
    case MediaCommand::Seek:
      command_name = "seek";
      break;
  }
  flutter::EncodableMap event;
  event[flutter::EncodableValue("type")] =
      flutter::EncodableValue("mediaCommand");
  event[flutter::EncodableValue("command")] =
      flutter::EncodableValue(command_name);
  if (command == MediaCommand::Seek) {
    event[flutter::EncodableValue("positionMs")] =
        flutter::EncodableValue(position_ms >= 0 ? position_ms
                                                 : static_cast<int64_t>(0));
  }
  EmitEvent(std::move(event));
}

void DesktopBridge::NotifyWindowMaximized(bool maximized) {
  if (closed_) {
    return;
  }
  flutter::EncodableMap event;
  event[flutter::EncodableValue("type")] =
      flutter::EncodableValue("windowMaximized");
  event[flutter::EncodableValue("value")] =
      flutter::EncodableValue(maximized);
  EmitEvent(std::move(event));
}

void DesktopBridge::EmitEvent(flutter::EncodableMap event) {
  if (closed_ || !events_ || !events_->sink) {
    return;
  }
  const flutter::EncodableValue payload(std::move(event));
  events_->sink->Success(payload);
}

void DesktopBridge::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (closed_) {
    result->Error("UNAVAILABLE", "桌面集成不可用");
    return;
  }
  const std::string& method = call.method_name();

  if (method == "getAppVersion") {
    const std::string version = GetAppVersion();
    if (version.empty()) {
      result->Error("APP_VERSION_UNAVAILABLE", "无法读取应用版本号");
      return;
    }
    result->Success(flutter::EncodableValue(version));
    return;
  }

  if (method == "pickFolder") {
    std::wstring folder_path;
    bool cancelled = false;
    HWND owner = window_ != nullptr ? window_->GetHandle() : nullptr;
    const HRESULT hr = PickFolder(owner, &folder_path, &cancelled);
    if (FAILED(hr)) {
      result->Error("FOLDER_PICK_FAILED", "打开文件夹选择器失败");
      return;
    }
    if (cancelled) {
      result->Success(flutter::EncodableValue());
      return;
    }
    const std::string utf8_path = Utf8FromUtf16(folder_path.c_str());
    if (utf8_path.empty()) {
      result->Error("FOLDER_PICK_FAILED", "无法读取所选文件夹路径");
      return;
    }
    result->Success(flutter::EncodableValue(utf8_path));
    return;
  }

  if (method == "openExternalUrl") {
    const std::string url = ReadUrlArgument(call.arguments());
    const bool opened = OpenExternalUrl(url);
    result->Success(flutter::EncodableValue(opened));
    return;
  }

  if (method == "updateSystemMedia") {
    SystemMediaSnapshot snapshot;
    if (!ParseSnapshot(call.arguments(), &snapshot)) {
      result->Error("INVALID_ARGUMENTS", "系统媒体快照参数无效");
      return;
    }
    if (system_media_ != nullptr) {
      system_media_->Update(snapshot);
    }
    result->Success();
    return;
  }

  if (method == "clearSystemMedia") {
    if (system_media_ != nullptr) {
      system_media_->Clear();
    }
    result->Success();
    return;
  }

  if (method == "startDragging") {
    if (window_ != nullptr) {
      window_->StartDragging();
    }
    result->Success();
    return;
  }

  if (method == "minimize") {
    if (window_ != nullptr) {
      window_->Minimize();
    }
    result->Success();
    return;
  }

  if (method == "toggleMaximize") {
    if (window_ != nullptr) {
      window_->ToggleMaximize();
    }
    result->Success();
    return;
  }

  if (method == "isMaximized") {
    const bool maximized = window_ != nullptr && window_->IsMaximized();
    result->Success(flutter::EncodableValue(maximized));
    return;
  }

  if (method == "hideToTray") {
    if (window_ != nullptr) {
      window_->HideToTray();
    }
    result->Success();
    return;
  }

  if (method == "showWindow") {
    if (window_ != nullptr) {
      window_->ShowAndFocus();
    }
    result->Success();
    return;
  }

  if (method == "quitApp") {
    result->Success();
    if (window_ != nullptr) {
      window_->Quit();
    }
    return;
  }

  result->NotImplemented();
}
