#ifndef RUNNER_SYSTEM_MEDIA_H_
#define RUNNER_SYSTEM_MEDIA_H_

#include <windows.h>

#pragma warning(push, 0)
#include <SystemMediaTransportControlsInterop.h>
#include <roapi.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>
#pragma warning(pop)

#include <atomic>
#include <cstdint>
#include <memory>
#include <string>

// 发送给 Dart EventChannel 的媒体控制命令。
enum class MediaCommand : int {
  Play = 0,
  Pause = 1,
  Toggle = 2,
  Next = 3,
  Previous = 4,
  Seek = 5,
};

// SystemMedia 回调向主窗口投递的 WM_APP 消息；wParam 为 MediaCommand，
// Seek 命令的 lParam 为毫秒位置。
constexpr UINT kSystemMediaCommandMessage = WM_APP + 0x51;

// 与 Dart SystemMediaSnapshot.toMap() 字段一致的媒体快照。
struct SystemMediaSnapshot {
  std::string id;
  std::string title;
  std::string artist;
  std::string album;
  int64_t duration_ms = 0;
  std::string artwork_uri;
  int64_t position_ms = 0;
  bool playing = false;
  bool loading = false;
  bool buffering = false;
  bool can_next = false;
  bool can_previous = false;
  int64_t intent_epoch = 0;
};

// 基于 WRL + WinRT ABI COM 的 Windows 系统媒体控制（SMTC）封装。
class SystemMedia {
 public:
  SystemMedia();
  ~SystemMedia();

  SystemMedia(const SystemMedia&) = delete;
  SystemMedia& operator=(const SystemMedia&) = delete;

  bool Initialize(HWND hwnd);
  void Update(const SystemMediaSnapshot& snapshot);
  void Clear();
  void Shutdown();

 private:
  struct CallbackState {
    HWND hwnd = nullptr;
    std::atomic<bool> accepting{true};
  };

  using ButtonPressedHandler = ABI::Windows::Foundation::ITypedEventHandler<
      ABI::Windows::Media::SystemMediaTransportControls*,
      ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs*>;
  using PositionRequestedHandler = ABI::Windows::Foundation::ITypedEventHandler<
      ABI::Windows::Media::SystemMediaTransportControls*,
      ABI::Windows::Media::PlaybackPositionChangeRequestedEventArgs*>;

  void UpdateThumbnail(const std::string& artwork_uri);

  std::shared_ptr<CallbackState> callback_state_;
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls> controls_;
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls2> controls2_;
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater>
      display_updater_;
  Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IUriRuntimeClassFactory> uri_factory_;
  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics>
      stream_reference_statics_;
  Microsoft::WRL::ComPtr<ButtonPressedHandler> button_pressed_handler_;
  Microsoft::WRL::ComPtr<PositionRequestedHandler> position_requested_handler_;
  EventRegistrationToken button_pressed_token_{};
  EventRegistrationToken position_requested_token_{};
  bool button_pressed_registered_ = false;
  bool position_requested_registered_ = false;
  std::string current_artwork_uri_;
};

#endif  // RUNNER_SYSTEM_MEDIA_H_
