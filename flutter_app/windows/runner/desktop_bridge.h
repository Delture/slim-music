#ifndef RUNNER_DESKTOP_BRIDGE_H_
#define RUNNER_DESKTOP_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>

#include <cstdint>
#include <memory>
#include <ostream>
#include <string>

namespace flutter {
// 兼容 Flutter Windows 客户端封装头文件在错误分支中直接流式输出
// std::unique_ptr<EncodableValue> 导致的模板实例化编译失败。
inline std::ostream& operator<<(std::ostream& stream,
                                const std::unique_ptr<EncodableValue>&) {
  return stream;
}
}  // namespace flutter

#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include "system_media.h"

class Win32Window;

// 桌面端 MethodChannel / EventChannel 桥接：
// dev.slimmusic.app/desktop 与 dev.slimmusic.app/desktop/events。
class DesktopBridge {
 public:
  DesktopBridge(flutter::BinaryMessenger* messenger,
                Win32Window* window,
                SystemMedia* system_media);
  ~DesktopBridge();

  DesktopBridge(const DesktopBridge&) = delete;
  DesktopBridge& operator=(const DesktopBridge&) = delete;

  void Close();
  void SendMediaCommand(MediaCommand command, int64_t position_ms = -1);
  void NotifyWindowMaximized(bool maximized);

 private:
  struct EventState {
    std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> sink;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void EmitEvent(flutter::EncodableMap event);

  Win32Window* window_ = nullptr;
  SystemMedia* system_media_ = nullptr;
  bool closed_ = false;
  std::shared_ptr<EventState> events_;
  flutter::MethodChannel<flutter::EncodableValue> method_channel_;
  flutter::EventChannel<flutter::EncodableValue> event_channel_;
};

#endif  // RUNNER_DESKTOP_BRIDGE_H_
