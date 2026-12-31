#include "flutter_window.h"

#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {
  activate_message_ =
      ::RegisterWindowMessageW(L"dev.slimmusic.app.activate");
}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      static_cast<int>(frame.right - frame.left),
      static_cast<int>(frame.bottom - frame.top), project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  system_media_.Initialize(GetHandle());
  desktop_bridge_ = std::make_unique<DesktopBridge>(
      flutter_controller_->engine()->messenger(), this, &system_media_);
  tray_icon_.Create(
      GetHandle(),
      [this]() { ToggleVisibility(); },
      [this]() { ShowAndFocus(); },
      [this](MediaCommand command) {
        if (desktop_bridge_) {
          desktop_bridge_->SendMediaCommand(command);
        }
      },
      [this]() { Quit(); });

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (destroyed_) {
    Win32Window::OnDestroy();
    return;
  }
  destroyed_ = true;

  if (desktop_bridge_) {
    desktop_bridge_->Close();
  }
  tray_icon_.Destroy();
  system_media_.Shutdown();
  RemoveChildSubclass();
  if (desktop_bridge_) {
    desktop_bridge_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_.reset();
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::OnMaximizedChanged(bool maximized) {
  if (desktop_bridge_) {
    desktop_bridge_->NotifyWindowMaximized(maximized);
  }
}

void FlutterWindow::HandleSystemMediaCommand(WPARAM wparam, LPARAM lparam) {
  if (!desktop_bridge_) {
    return;
  }
  const MediaCommand command =
      static_cast<MediaCommand>(static_cast<int>(wparam));
  if (command == MediaCommand::Seek) {
    const int64_t position_ms =
        static_cast<int64_t>(static_cast<LONG_PTR>(lparam));
    desktop_bridge_->SendMediaCommand(command, position_ms);
  } else {
    desktop_bridge_->SendMediaCommand(command);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (activate_message_ != 0 && message == activate_message_) {
    ShowAndFocus();
    return 0;
  }
  if (tray_icon_.IsTaskbarCreatedMessage(message)) {
    tray_icon_.HandleTaskbarCreated();
    return 0;
  }
  if (message == kTrayCallbackMessage) {
    tray_icon_.HandleMessage(wparam, lparam);
    return 0;
  }
  if (message == kSystemMediaCommandMessage) {
    HandleSystemMediaCommand(wparam, lparam);
    return 0;
  }
  if (message == WM_SETTINGCHANGE) {
    tray_icon_.HandleSettingChange();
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
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine() != nullptr) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    default:
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
