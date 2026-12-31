#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <memory>

#include "desktop_bridge.h"
#include "system_media.h"
#include "tray_icon.h"
#include "win32_window.h"

// 承载 Flutter 视图并集成桌面桥接、托盘与系统媒体控制的主窗口。
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;
  void OnMaximizedChanged(bool maximized) override;

 private:
  void HandleSystemMediaCommand(WPARAM wparam, LPARAM lparam);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  SystemMedia system_media_;
  std::unique_ptr<DesktopBridge> desktop_bridge_;
  TrayIcon tray_icon_;
  UINT activate_message_ = 0;
  bool destroyed_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
