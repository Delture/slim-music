#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <shellapi.h>
#include <windows.h>

#include <functional>

#include "system_media.h"

// 托盘图标回调消息（lParam 为 WM_LBUTTONUP / WM_RBUTTONUP）。
constexpr UINT kTrayCallbackMessage = WM_APP + 0x52;

// Windows 系统托盘图标与原生右键菜单。
class TrayIcon {
 public:
  TrayIcon();
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  bool Create(HWND owner,
              std::function<void()> on_toggle_window,
              std::function<void()> on_show_window,
              std::function<void(MediaCommand)> on_media_command,
              std::function<void()> on_quit);
  void Destroy();
  void HandleMessage(WPARAM wparam, LPARAM lparam);
  void HandleSettingChange();
  void HandleTaskbarCreated();
  bool IsTaskbarCreatedMessage(UINT message) const;

 private:
  bool AddIcon();
  bool UsesLightTaskbarTheme() const;
  HICON LoadThemedIcon(bool light_taskbar) const;
  void ShowContextMenu();

  HWND owner_ = nullptr;
  HICON icon_ = nullptr;
  bool added_ = false;
  bool uses_light_taskbar_ = false;
  UINT taskbar_created_message_ = 0;
  std::function<void()> on_toggle_window_;
  std::function<void()> on_show_window_;
  std::function<void(MediaCommand)> on_media_command_;
  std::function<void()> on_quit_;
};

#endif  // RUNNER_TRAY_ICON_H_
