#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  const HRESULT com_status = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  int exit_code = EXIT_FAILURE;
  {
    // Destroy Flutter and its plugins while the COM apartment is still alive.
    FlutterWindow window(project);
    Win32Window::Point origin(10, 10);
    // Match DwoMetrics.windowOuterSize before Flutter draws the first frame.
    Win32Window::Size size(1200, 760);
    if (window.Create(L"DwoAgent", origin, size)) {
      window.SetQuitOnClose(true);

      ::MSG msg;
      BOOL message_status;
      while ((message_status = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
        ::TranslateMessage(&msg);
        ::DispatchMessage(&msg);
      }
      if (message_status == 0) {
        exit_code = static_cast<int>(msg.wParam);
      }
    }
  }

  if (SUCCEEDED(com_status)) {
    ::CoUninitialize();
  }
  return exit_code;
}
