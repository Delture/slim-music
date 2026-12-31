#include "win32_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>
#ifdef IsMaximized
#undef IsMaximized
#endif

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

// DWMWA_WINDOW_CORNER_PREFERENCE / DWMWCP_ROUND：旧 SDK 下按数值安全调用，
// 不支持的 Windows 版本会直接返回失败并被忽略。
constexpr DWORD kDwmwaWindowCornerPreference = 33;
constexpr DWORD kDwmwcpRound = 2;

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

constexpr int kBaseDpi = 96;
constexpr int kMinWindowWidthDip = 720;
constexpr int kMinWindowHeightDip = 500;
constexpr UINT_PTR kChildSubclassId = 1;

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);
using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
using GetSystemMetricsForDpiFn = int(WINAPI*)(int, UINT);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// 按窗口当前 DPI 缩放逻辑像素值。
int ScaleForDpi(int value, UINT dpi) {
  return ::MulDiv(value, static_cast<int>(dpi), kBaseDpi);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

UINT GetWindowDpi(HWND hwnd) {
  if (hwnd != nullptr) {
    HMODULE user32_module = ::GetModuleHandleW(L"user32.dll");
    if (user32_module != nullptr) {
      auto get_dpi_for_window = reinterpret_cast<GetDpiForWindowFn>(
          ::GetProcAddress(user32_module, "GetDpiForWindow"));
      if (get_dpi_for_window != nullptr) {
        const UINT dpi = get_dpi_for_window(hwnd);
        if (dpi != 0) {
          return dpi;
        }
      }
    }
  }
  return static_cast<UINT>(kBaseDpi);
}

int GetSystemMetricForDpi(int metric, UINT dpi) {
  HMODULE user32_module = ::GetModuleHandleW(L"user32.dll");
  if (user32_module != nullptr) {
    auto get_metric_for_dpi = reinterpret_cast<GetSystemMetricsForDpiFn>(
        ::GetProcAddress(user32_module, "GetSystemMetricsForDpi"));
    if (get_metric_for_dpi != nullptr) {
      return get_metric_for_dpi(metric, dpi);
    }
  }
  return ::MulDiv(::GetSystemMetrics(metric), static_cast<int>(dpi), kBaseDpi);
}

int GetHorizontalFrameThickness(UINT dpi) {
  return GetSystemMetricForDpi(SM_CXSIZEFRAME, dpi) +
         GetSystemMetricForDpi(SM_CXPADDEDBORDER, dpi);
}

int GetVerticalFrameThickness(UINT dpi) {
  return GetSystemMetricForDpi(SM_CYSIZEFRAME, dpi) +
         GetSystemMetricForDpi(SM_CXPADDEDBORDER, dpi);
}

void EnableDwmFrame(HWND window) {
  MARGINS margins = {1, 1, 1, 1};
  ::DwmExtendFrameIntoClientArea(window, &margins);
  const DWORD corner_preference = kDwmwcpRound;
  ::DwmSetWindowAttribute(window, kDwmwaWindowCornerPreference,
                          &corner_preference,
                          static_cast<DWORD>(sizeof(corner_preference)));
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      Scale(static_cast<int>(origin.x), scale_factor),
      Scale(static_cast<int>(origin.y), scale_factor),
      Scale(static_cast<int>(size.width), scale_factor),
      Scale(static_cast<int>(size.height), scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  EnableDwmFrame(window);
  ::SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  if (window_handle_ == nullptr) {
    return false;
  }
  return ::ShowWindow(window_handle_, SW_SHOWNORMAL) != FALSE;
}

void Win32Window::ShowAndFocus() {
  if (window_handle_ == nullptr) {
    return;
  }
  if (!::IsWindowVisible(window_handle_)) {
    ::ShowWindow(window_handle_, SW_SHOW);
  }
  if (::IsIconic(window_handle_)) {
    ::ShowWindow(window_handle_, SW_RESTORE);
  }
  ::SetForegroundWindow(window_handle_);
}

void Win32Window::HideToTray() {
  if (window_handle_ != nullptr) {
    ::ShowWindow(window_handle_, SW_HIDE);
  }
}

void Win32Window::ToggleVisibility() {
  if (window_handle_ == nullptr) {
    return;
  }
  if (::IsWindowVisible(window_handle_) && !::IsIconic(window_handle_)) {
    HideToTray();
  } else {
    ShowAndFocus();
  }
}

void Win32Window::Minimize() {
  if (window_handle_ != nullptr) {
    ::ShowWindow(window_handle_, SW_MINIMIZE);
  }
}

void Win32Window::ToggleMaximize() {
  if (window_handle_ == nullptr) {
    return;
  }
  if (::IsZoomed(window_handle_)) {
    ::ShowWindow(window_handle_, SW_RESTORE);
  } else {
    ::ShowWindow(window_handle_, SW_MAXIMIZE);
  }
}

bool Win32Window::IsMaximized() const {
  return window_handle_ != nullptr && ::IsZoomed(window_handle_) != FALSE;
}

void Win32Window::StartDragging() {
  if (window_handle_ == nullptr) {
    return;
  }
  ::ReleaseCapture();
  ::PostMessageW(window_handle_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
}

void Win32Window::Quit() {
  is_quitting_ = true;
  if (window_handle_ != nullptr) {
    ::PostMessageW(window_handle_, WM_CLOSE, 0, 0);
  } else {
    ::PostQuitMessage(0);
  }
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_NCCALCSIZE: {
      if (wparam != 0) {
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        if (params != nullptr) {
          const UINT dpi = GetWindowDpi(hwnd);
          const int frame_x = GetHorizontalFrameThickness(dpi);
          const int frame_y = GetVerticalFrameThickness(dpi);
          if (::IsZoomed(hwnd)) {
            params->rgrc[0].left += static_cast<LONG>(frame_x);
            params->rgrc[0].right -= static_cast<LONG>(frame_x);
            params->rgrc[0].top += static_cast<LONG>(frame_y);
            params->rgrc[0].bottom -= static_cast<LONG>(frame_y);
          } else {
            params->rgrc[0].left += static_cast<LONG>(frame_x);
            params->rgrc[0].right -= static_cast<LONG>(frame_x);
            params->rgrc[0].bottom -= static_cast<LONG>(frame_y);
          }
        }
        return 0;
      }
      break;
    }

    case WM_NCHITTEST: {
      if (!::IsZoomed(hwnd)) {
        RECT window_rect{};
        if (::GetWindowRect(hwnd, &window_rect)) {
          const int x = GET_X_LPARAM(lparam) - static_cast<int>(window_rect.left);
          const int y = GET_Y_LPARAM(lparam) - static_cast<int>(window_rect.top);
          const int width =
              static_cast<int>(window_rect.right - window_rect.left);
          const int height =
              static_cast<int>(window_rect.bottom - window_rect.top);
          const UINT dpi = GetWindowDpi(hwnd);
          const int border_x = GetHorizontalFrameThickness(dpi);
          const int border_y = GetVerticalFrameThickness(dpi);
          const bool on_left = x >= 0 && x < border_x;
          const bool on_right = x >= width - border_x && x < width;
          const bool on_top = y >= 0 && y < border_y;
          const bool on_bottom = y >= height - border_y && y < height;
          if (on_top && on_left) {
            return HTTOPLEFT;
          }
          if (on_top && on_right) {
            return HTTOPRIGHT;
          }
          if (on_top) {
            return HTTOP;
          }
          if (on_left && on_bottom) {
            return HTBOTTOMLEFT;
          }
          if (on_right && on_bottom) {
            return HTBOTTOMRIGHT;
          }
          if (on_left) {
            return HTLEFT;
          }
          if (on_right) {
            return HTRIGHT;
          }
          if (on_bottom) {
            return HTBOTTOM;
          }
        }
      }
      break;
    }

    case WM_GETMINMAXINFO: {
      const LRESULT result = ::DefWindowProcW(hwnd, message, wparam, lparam);
      auto* min_max_info = reinterpret_cast<MINMAXINFO*>(lparam);
      if (min_max_info != nullptr) {
        const UINT dpi = GetWindowDpi(hwnd);
        min_max_info->ptMinTrackSize.x =
            static_cast<LONG>(ScaleForDpi(kMinWindowWidthDip, dpi));
        min_max_info->ptMinTrackSize.y =
            static_cast<LONG>(ScaleForDpi(kMinWindowHeightDip, dpi));
      }
      return result;
    }

    case WM_DESTROY:
      window_handle_ = nullptr;
      OnDestroy();
      Destroy();
      if (quit_on_close_ || is_quitting_) {
        ::PostQuitMessage(0);
      }
      return 0;

    case WM_CLOSE:
      if (!is_quitting_) {
        HideToTray();
        return 0;
      }
      break;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      if (wparam == static_cast<WPARAM>(SIZE_MAXIMIZED) ||
          wparam == static_cast<WPARAM>(SIZE_RESTORED)) {
        const bool maximized_now = ::IsZoomed(hwnd) != FALSE;
        if (maximized_now != is_maximized_) {
          is_maximized_ = maximized_now;
          OnMaximizedChanged(maximized_now);
        }
      }
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

void Win32Window::Destroy() {
  if (window_handle_ != nullptr) {
    HWND handle = window_handle_;
    window_handle_ = nullptr;
    OnDestroy();
    ::DestroyWindow(handle);
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  RemoveChildSubclass();
  child_content_ = content;
  if (content == nullptr) {
    return;
  }
  ::SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
  InstallChildSubclass(content);
}

void Win32Window::InstallChildSubclass(HWND child) {
  if (child == nullptr) {
    return;
  }
  if (::SetWindowSubclass(child, &Win32Window::ChildWndProc, kChildSubclassId,
                          reinterpret_cast<DWORD_PTR>(this)) != FALSE) {
    subclassed_child_ = child;
    child_subclass_installed_ = true;
  }
}

void Win32Window::RemoveChildSubclass() {
  if (child_subclass_installed_ && subclassed_child_ != nullptr) {
    ::RemoveWindowSubclass(subclassed_child_, &Win32Window::ChildWndProc,
                           kChildSubclassId);
  }
  subclassed_child_ = nullptr;
  child_subclass_installed_ = false;
}

void Win32Window::HandleChildDestroyed(HWND child) {
  if (subclassed_child_ == child) {
    subclassed_child_ = nullptr;
    child_subclass_installed_ = false;
  }
}

bool Win32Window::IsPointInTopResizeZone(LPARAM lparam) const {
  if (window_handle_ == nullptr || ::IsZoomed(window_handle_)) {
    return false;
  }
  RECT window_rect{};
  if (!::GetWindowRect(window_handle_, &window_rect)) {
    return false;
  }
  const UINT dpi = GetWindowDpi(window_handle_);
  const int border_y = GetVerticalFrameThickness(dpi);
  const int x = GET_X_LPARAM(lparam) - static_cast<int>(window_rect.left);
  const int y = GET_Y_LPARAM(lparam) - static_cast<int>(window_rect.top);
  const int width = static_cast<int>(window_rect.right - window_rect.left);
  return x >= 0 && x < width && y >= 0 && y < border_y;
}

// static
LRESULT CALLBACK Win32Window::ChildWndProc(HWND hwnd,
                                           UINT message,
                                           WPARAM wparam,
                                           LPARAM lparam,
                                           UINT_PTR subclass_id,
                                           DWORD_PTR ref_data) {
  auto* that = reinterpret_cast<Win32Window*>(ref_data);
  if (message == WM_NCHITTEST) {
    if (that != nullptr && that->IsPointInTopResizeZone(lparam)) {
      return HTTRANSPARENT;
    }
  } else if (message == WM_NCDESTROY) {
    ::RemoveWindowSubclass(hwnd, &Win32Window::ChildWndProc, subclass_id);
    if (that != nullptr) {
      that->HandleChildDestroyed(hwnd);
    }
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}

RECT Win32Window::GetClientArea() {
  RECT frame{};
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::OnMaximizedChanged(bool /*maximized*/) {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode = 0;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
