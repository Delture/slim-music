#include "system_media.h"

#include <limits>
#include <utility>

using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HString;
using Microsoft::WRL::Wrappers::HStringReference;

namespace {

constexpr int64_t kTicksPerMillisecond = 10000;
constexpr int64_t kMaxTimelineMilliseconds =
    (std::numeric_limits<int64_t>::max)() / kTicksPerMillisecond;
constexpr size_t kHttpsPrefixLength = 8;
constexpr char kHttpsPrefix[] = "https://";

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  if (utf8.size() > static_cast<size_t>((std::numeric_limits<int>::max)())) {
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

bool SetHStringFromUtf8(const std::string& utf8, HString* target) {
  if (target == nullptr) {
    return false;
  }
  const std::wstring wide = Utf8ToWide(utf8);
  if (wide.size() >
      static_cast<size_t>((std::numeric_limits<unsigned int>::max)())) {
    return false;
  }
  return SUCCEEDED(
      target->Set(wide.c_str(), static_cast<unsigned int>(wide.size())));
}

bool IsHttpsUri(const std::string& uri) {
  if (uri.size() <= kHttpsPrefixLength) {
    return false;
  }
  for (size_t i = 0; i < kHttpsPrefixLength; ++i) {
    char ch = uri[i];
    if (ch >= 'A' && ch <= 'Z') {
      ch = static_cast<char>(ch - 'A' + 'a');
    }
    if (ch != kHttpsPrefix[i]) {
      return false;
    }
  }
  return true;
}

int64_t ClampTimelineMs(int64_t value) {
  if (value <= 0) {
    return 0;
  }
  if (value > kMaxTimelineMilliseconds) {
    return kMaxTimelineMilliseconds;
  }
  return value;
}

ABI::Windows::Foundation::TimeSpan MakeTimeSpan(int64_t milliseconds) {
  ABI::Windows::Foundation::TimeSpan value{};
  value.Duration = ClampTimelineMs(milliseconds) * kTicksPerMillisecond;
  return value;
}

}  // namespace

SystemMedia::SystemMedia() = default;

SystemMedia::~SystemMedia() {
  Shutdown();
}

bool SystemMedia::Initialize(HWND hwnd) {
  Shutdown();
  if (hwnd == nullptr) {
    return false;
  }

  callback_state_ = std::make_shared<CallbackState>();
  callback_state_->hwnd = hwnd;
  callback_state_->accepting.store(true);

  ComPtr<ISystemMediaTransportControlsInterop> interop;
  const HStringReference class_name(
      RuntimeClass_Windows_Media_SystemMediaTransportControls);
  HRESULT hr =
      ::RoGetActivationFactory(class_name.Get(), IID_PPV_ARGS(&interop));
  if (FAILED(hr) || !interop) {
    Shutdown();
    return false;
  }

  hr = interop->GetForWindow(hwnd, IID_PPV_ARGS(&controls_));
  if (FAILED(hr) || !controls_) {
    Shutdown();
    return false;
  }

  if (FAILED(controls_.As(&controls2_))) {
    controls2_.Reset();
  }

  if (FAILED(controls_->get_DisplayUpdater(&display_updater_))) {
    display_updater_.Reset();
  }

  ComPtr<ABI::Windows::Foundation::IUriRuntimeClassFactory> uri_factory;
  const HStringReference uri_class(RuntimeClass_Windows_Foundation_Uri);
  if (SUCCEEDED(::RoGetActivationFactory(uri_class.Get(),
                                         IID_PPV_ARGS(&uri_factory)))) {
    uri_factory_ = uri_factory;
  }

  ComPtr<ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics>
      stream_statics;
  const HStringReference stream_class(
      RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
  if (SUCCEEDED(::RoGetActivationFactory(stream_class.Get(),
                                         IID_PPV_ARGS(&stream_statics)))) {
    stream_reference_statics_ = stream_statics;
  }

  const std::shared_ptr<CallbackState> state = callback_state_;
  button_pressed_handler_ = Microsoft::WRL::Callback<ButtonPressedHandler>(
      [state](ABI::Windows::Media::ISystemMediaTransportControls*,
              ABI::Windows::Media::
                  ISystemMediaTransportControlsButtonPressedEventArgs* args)
          -> HRESULT {
        if (!state->accepting.load() || args == nullptr) {
          return S_OK;
        }
        ABI::Windows::Media::SystemMediaTransportControlsButton button =
            ABI::Windows::Media::SystemMediaTransportControlsButton_Play;
        if (FAILED(args->get_Button(&button))) {
          return S_OK;
        }
        MediaCommand command = MediaCommand::Toggle;
        bool mapped = true;
        switch (button) {
          case ABI::Windows::Media::SystemMediaTransportControlsButton_Play:
            command = MediaCommand::Play;
            break;
          case ABI::Windows::Media::SystemMediaTransportControlsButton_Pause:
            command = MediaCommand::Pause;
            break;
          case ABI::Windows::Media::SystemMediaTransportControlsButton_Stop:
            command = MediaCommand::Pause;
            break;
          case ABI::Windows::Media::SystemMediaTransportControlsButton_Next:
            command = MediaCommand::Next;
            break;
          case ABI::Windows::Media::SystemMediaTransportControlsButton_Previous:
            command = MediaCommand::Previous;
            break;
          default:
            mapped = false;
            break;
        }
        if (mapped && state->accepting.load()) {
          ::PostMessageW(
              state->hwnd, kSystemMediaCommandMessage,
              static_cast<WPARAM>(static_cast<int>(command)), 0);
        }
        return S_OK;
      });
  if (button_pressed_handler_) {
    EventRegistrationToken button_token{};
    if (SUCCEEDED(controls_->add_ButtonPressed(button_pressed_handler_.Get(),
                                              &button_token))) {
      button_pressed_token_ = button_token;
      button_pressed_registered_ = true;
    }
  }

  if (controls2_) {
    position_requested_handler_ =
        Microsoft::WRL::Callback<PositionRequestedHandler>(
            [state](ABI::Windows::Media::ISystemMediaTransportControls*,
                    ABI::Windows::Media::
                        IPlaybackPositionChangeRequestedEventArgs* args)
                -> HRESULT {
              if (!state->accepting.load() || args == nullptr) {
                return S_OK;
              }
              ABI::Windows::Foundation::TimeSpan requested{};
              if (FAILED(args->get_RequestedPlaybackPosition(&requested))) {
                return S_OK;
              }
              int64_t position_ms = requested.Duration / kTicksPerMillisecond;
              if (position_ms < 0) {
                position_ms = 0;
              }
              const int64_t max_pos =
                  static_cast<int64_t>((std::numeric_limits<LONG_PTR>::max)());
              if (position_ms > max_pos) {
                position_ms = max_pos;
              }
              if (state->accepting.load()) {
                ::PostMessageW(
                    state->hwnd, kSystemMediaCommandMessage,
                    static_cast<WPARAM>(static_cast<int>(MediaCommand::Seek)),
                    static_cast<LPARAM>(static_cast<LONG_PTR>(position_ms)));
              }
              return S_OK;
            });
    if (position_requested_handler_) {
      EventRegistrationToken position_token{};
      if (SUCCEEDED(controls2_->add_PlaybackPositionChangeRequested(
              position_requested_handler_.Get(), &position_token))) {
        position_requested_token_ = position_token;
        position_requested_registered_ = true;
      }
    }
  }

  return true;
}

void SystemMedia::Update(const SystemMediaSnapshot& snapshot) {
  if (!controls_) {
    return;
  }

  controls_->put_IsEnabled(static_cast<boolean>(1));
  controls_->put_IsPlayEnabled(static_cast<boolean>(1));
  controls_->put_IsPauseEnabled(static_cast<boolean>(1));
  controls_->put_IsNextEnabled(static_cast<boolean>(snapshot.can_next ? 1 : 0));
  controls_->put_IsPreviousEnabled(
      static_cast<boolean>(snapshot.can_previous ? 1 : 0));

  ABI::Windows::Media::MediaPlaybackStatus status =
      ABI::Windows::Media::MediaPlaybackStatus_Paused;
  if (snapshot.loading || snapshot.buffering) {
    status = ABI::Windows::Media::MediaPlaybackStatus_Changing;
  } else if (snapshot.playing) {
    status = ABI::Windows::Media::MediaPlaybackStatus_Playing;
  }
  controls_->put_PlaybackStatus(status);

  if (display_updater_) {
    display_updater_->put_Type(ABI::Windows::Media::MediaPlaybackType_Music);

    ComPtr<ABI::Windows::Media::IMusicDisplayProperties> music_properties;
    if (SUCCEEDED(display_updater_->get_MusicProperties(&music_properties)) &&
        music_properties) {
      HString title;
      if (SetHStringFromUtf8(snapshot.title, &title)) {
        music_properties->put_Title(title.Get());
      }
      HString artist;
      if (SetHStringFromUtf8(snapshot.artist, &artist)) {
        music_properties->put_Artist(artist.Get());
      }
      ComPtr<ABI::Windows::Media::IMusicDisplayProperties2> music_properties2;
      if (SUCCEEDED(music_properties.As(&music_properties2)) &&
          music_properties2) {
        HString album;
        if (SetHStringFromUtf8(snapshot.album, &album)) {
          music_properties2->put_AlbumTitle(album.Get());
        }
      }
    }

    UpdateThumbnail(snapshot.artwork_uri);
    display_updater_->Update();
  }

  if (controls2_) {
    ComPtr<IInspectable> inspectable;
    ComPtr<ABI::Windows::Media::ISystemMediaTransportControlsTimelineProperties>
        timeline;
    const HStringReference timeline_class(
        RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties);
    if (SUCCEEDED(::RoActivateInstance(timeline_class.Get(), &inspectable)) &&
        inspectable && SUCCEEDED(inspectable.As(&timeline)) && timeline) {
      const ABI::Windows::Foundation::TimeSpan start_time = MakeTimeSpan(0);
      const ABI::Windows::Foundation::TimeSpan min_seek_time = MakeTimeSpan(0);
      const ABI::Windows::Foundation::TimeSpan end_time =
          MakeTimeSpan(snapshot.duration_ms);
      const ABI::Windows::Foundation::TimeSpan max_seek_time =
          MakeTimeSpan(snapshot.duration_ms);
      const ABI::Windows::Foundation::TimeSpan position_time =
          MakeTimeSpan(snapshot.position_ms);
      timeline->put_StartTime(start_time);
      timeline->put_MinSeekTime(min_seek_time);
      timeline->put_EndTime(end_time);
      timeline->put_MaxSeekTime(max_seek_time);
      timeline->put_Position(position_time);
      controls2_->UpdateTimelineProperties(timeline.Get());
    }
  }
}

void SystemMedia::Clear() {
  current_artwork_uri_.clear();
  if (display_updater_) {
    display_updater_->put_Thumbnail(nullptr);
    display_updater_->ClearAll();
  }
  if (controls_) {
    controls_->put_IsEnabled(static_cast<boolean>(0));
  }
}

void SystemMedia::Shutdown() {
  if (callback_state_) {
    callback_state_->accepting.store(false);
  }
  if (controls_ && button_pressed_registered_) {
    controls_->remove_ButtonPressed(button_pressed_token_);
  }
  if (controls2_ && position_requested_registered_) {
    controls2_->remove_PlaybackPositionChangeRequested(
        position_requested_token_);
  }
  button_pressed_registered_ = false;
  position_requested_registered_ = false;
  button_pressed_token_ = EventRegistrationToken{};
  position_requested_token_ = EventRegistrationToken{};

  Clear();

  position_requested_handler_.Reset();
  button_pressed_handler_.Reset();
  stream_reference_statics_.Reset();
  uri_factory_.Reset();
  display_updater_.Reset();
  controls2_.Reset();
  controls_.Reset();
  callback_state_.reset();
  current_artwork_uri_.clear();
}

void SystemMedia::UpdateThumbnail(const std::string& artwork_uri) {
  if (!display_updater_) {
    return;
  }
  const std::string next_uri =
      IsHttpsUri(artwork_uri) ? artwork_uri : std::string();
  if (next_uri == current_artwork_uri_) {
    return;
  }
  current_artwork_uri_ = next_uri;
  if (next_uri.empty()) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  if (!uri_factory_ || !stream_reference_statics_) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  const std::wstring wide_uri = Utf8ToWide(next_uri);
  if (wide_uri.empty() ||
      wide_uri.size() >
          static_cast<size_t>((std::numeric_limits<unsigned int>::max)())) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  HString uri_string;
  if (FAILED(uri_string.Set(wide_uri.c_str(),
                            static_cast<unsigned int>(wide_uri.size())))) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  ComPtr<ABI::Windows::Foundation::IUriRuntimeClass> uri;
  if (FAILED(uri_factory_->CreateUri(uri_string.Get(), &uri)) || !uri) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  ComPtr<ABI::Windows::Storage::Streams::IRandomAccessStreamReference>
      stream_reference;
  if (FAILED(stream_reference_statics_->CreateFromUri(
          uri.Get(), &stream_reference)) ||
      !stream_reference) {
    display_updater_->put_Thumbnail(nullptr);
    return;
  }
  display_updater_->put_Thumbnail(stream_reference.Get());
}
