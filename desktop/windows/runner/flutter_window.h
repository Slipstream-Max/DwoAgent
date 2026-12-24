#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <vector>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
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

 private:
  // Flutter view WM_NCHITTEST: return HTTRANSPARENT inside drag regions so
  // the host window can answer HTCAPTION.
  static LRESULT CALLBACK ChildWndProc(HWND window, UINT const message,
                                       WPARAM const wparam,
                                       LPARAM const lparam,
                                       UINT_PTR subclass_id,
                                       DWORD_PTR ref_data);

  bool IsDragRegionPoint(HWND window, LPARAM lparam) const;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Titlebar drag regions reported by Dart (physical px, client-relative).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      drag_channel_;
  std::vector<RECT> drag_rects_;

  // Native file-or-folder picker (Windows only).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      path_picker_channel_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      startup_channel_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      glass_channel_;

  void PickPaths(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  HWND flutter_view_ = nullptr;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
