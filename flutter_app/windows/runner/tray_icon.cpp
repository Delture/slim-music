#include "tray_icon.h"

#include <utility>

#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuShow = 1;
constexpr UINT kTrayMenuPlayPause = 2;
constexpr UINT kTrayMenuPrevious = 3;
constexpr UINT kTrayMenuNext = 4;
constexpr UINT kTrayMenuQuit = 5;

constexpr wchar_t kTrayTooltip[] = L"SlimMusic";
constexpr wchar_t kPersonalizeKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr wchar_t kSystemUsesLightTheme[] = L"SystemUsesLightTheme";
constexpr wchar_t kTaskbarCreatedMessageName[] = L"TaskbarCreated";

}  // namespace

TrayIcon::TrayIcon() = default;

TrayIcon::~TrayIcon() {
  Destroy();
}

bool TrayIcon::Create(HWND owner,
                      std::function<void()> on_toggle_window,
                      std::function<void()> on_show_window,
                      std::function<void(MediaCommand)> on_media_command,
                      std::function<void()> on_quit) {
  Destroy();
  if (owner == nullptr) {
    return false;
  }
  owner_ = owner;
  on_toggle_window_ = std::move(on_toggle_window);
  on_show_window_ = std::move(on_show_window);
  on_media_command_ = std::move(on_media_command);
  on_quit_ = std::move(on_quit);
  taskbar_created_message_ =
      ::RegisterWindowMessageW(kTaskbarCreatedMessageName);
  return AddIcon();
}

void TrayIcon::Destroy() {
  if (added_ && owner_ != nullptr) {
    NOTIFYICONDATAW data{};
    data.cbSize = static_cast<DWORD>(sizeof(data));
    data.hWnd = owner_;
    data.uID = kTrayIconId;
    ::Shell_NotifyIconW(NIM_DELETE, &data);
    added_ = false;
  }
  if (icon_ != nullptr) {
    ::DestroyIcon(icon_);
    icon_ = nullptr;
  }
  owner_ = nullptr;
  taskbar_created_message_ = 0;
  uses_light_taskbar_ = false;
  on_toggle_window_ = nullptr;
  on_show_window_ = nullptr;
  on_media_command_ = nullptr;
  on_quit_ = nullptr;
}

bool TrayIcon::AddIcon() {
  if (owner_ == nullptr) {
    return false;
  }
  const bool light_taskbar = UsesLightTaskbarTheme();
  HICON new_icon = LoadThemedIcon(light_taskbar);
  if (new_icon == nullptr) {
    return false;
  }

  NOTIFYICONDATAW data{};
  data.cbSize = static_cast<DWORD>(sizeof(data));
  data.hWnd = owner_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = new_icon;
  ::lstrcpynW(data.szTip, kTrayTooltip,
              static_cast<int>(ARRAYSIZE(data.szTip)));

  if (!::Shell_NotifyIconW(NIM_ADD, &data)) {
    ::DestroyIcon(new_icon);
    return false;
  }

  if (icon_ != nullptr) {
    ::DestroyIcon(icon_);
  }
  icon_ = new_icon;
  uses_light_taskbar_ = light_taskbar;
  added_ = true;
  return true;
}

bool TrayIcon::UsesLightTaskbarTheme() const {
  DWORD value = 0;
  DWORD value_size = static_cast<DWORD>(sizeof(value));
  const LSTATUS result = ::RegGetValueW(
      HKEY_CURRENT_USER, kPersonalizeKey, kSystemUsesLightTheme,
      RRF_RT_REG_DWORD, nullptr, &value, &value_size);
  return result == ERROR_SUCCESS && value != 0;
}

HICON TrayIcon::LoadThemedIcon(bool light_taskbar) const {
  const int resource_id = light_taskbar ? IDI_TRAY_DARK : IDI_TRAY_LIGHT;
  const int width = ::GetSystemMetrics(SM_CXSMICON);
  const int height = ::GetSystemMetrics(SM_CYSMICON);
  return reinterpret_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(resource_id), IMAGE_ICON,
      width, height, LR_DEFAULTCOLOR));
}

void TrayIcon::HandleMessage(WPARAM wparam, LPARAM lparam) {
  if (owner_ == nullptr) {
    return;
  }
  if (lparam == static_cast<LPARAM>(WM_LBUTTONUP)) {
    if (on_toggle_window_) {
      on_toggle_window_();
    }
  } else if (lparam == static_cast<LPARAM>(WM_RBUTTONUP)) {
    ShowContextMenu();
  }
}

void TrayIcon::HandleSettingChange() {
  if (owner_ == nullptr) {
    return;
  }
  const bool light_taskbar = UsesLightTaskbarTheme();
  if (!added_) {
    AddIcon();
    return;
  }
  HICON new_icon = LoadThemedIcon(light_taskbar);
  if (new_icon == nullptr) {
    return;
  }

  NOTIFYICONDATAW data{};
  data.cbSize = static_cast<DWORD>(sizeof(data));
  data.hWnd = owner_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON;
  data.hIcon = new_icon;
  if (!::Shell_NotifyIconW(NIM_MODIFY, &data)) {
    ::DestroyIcon(new_icon);
    return;
  }

  if (icon_ != nullptr) {
    ::DestroyIcon(icon_);
  }
  icon_ = new_icon;
  uses_light_taskbar_ = light_taskbar;
}

void TrayIcon::HandleTaskbarCreated() {
  if (owner_ == nullptr) {
    return;
  }
  added_ = false;
  AddIcon();
}

bool TrayIcon::IsTaskbarCreatedMessage(UINT message) const {
  return taskbar_created_message_ != 0 && message == taskbar_created_message_;
}

void TrayIcon::ShowContextMenu() {
  if (owner_ == nullptr) {
    return;
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING, kTrayMenuShow,
                L"\u663e\u793a\u7a97\u53e3");
  ::AppendMenuW(menu, MF_STRING, kTrayMenuPlayPause,
                L"\u64ad\u653e / \u6682\u505c");
  ::AppendMenuW(menu, MF_STRING, kTrayMenuPrevious,
                L"\u4e0a\u4e00\u9996");
  ::AppendMenuW(menu, MF_STRING, kTrayMenuNext,
                L"\u4e0b\u4e00\u9996");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayMenuQuit,
                L"\u9000\u51fa SlimMusic");

  POINT cursor{};
  ::GetCursorPos(&cursor);
  ::SetForegroundWindow(owner_);
  const UINT command = static_cast<UINT>(::TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD, static_cast<int>(cursor.x),
      static_cast<int>(cursor.y), 0, owner_, nullptr));
  ::PostMessageW(owner_, WM_NULL, 0, 0);
  ::DestroyMenu(menu);

  switch (command) {
    case kTrayMenuShow:
      if (on_show_window_) {
        on_show_window_();
      }
      break;
    case kTrayMenuPlayPause:
      if (on_media_command_) {
        on_media_command_(MediaCommand::Toggle);
      }
      break;
    case kTrayMenuPrevious:
      if (on_media_command_) {
        on_media_command_(MediaCommand::Previous);
      }
      break;
    case kTrayMenuNext:
      if (on_media_command_) {
        on_media_command_(MediaCommand::Next);
      }
      break;
    case kTrayMenuQuit:
      if (on_quit_) {
        on_quit_();
      }
      break;
    default:
      break;
  }
}
