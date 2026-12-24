#include "flutter_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <windowsx.h>
#include <wrl/client.h>
#include <wrl/implements.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr UINT kPickFolderButtonId = 1000;

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) {
    return std::wstring();
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size);
  return result;
}

std::string WideToUtf8(const std::wstring& value) {
  if (value.empty()) {
    return std::string();
  }
  const int size = WideCharToMultiByte(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0,
      nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string result(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size,
                      nullptr, nullptr);
  return result;
}

const std::string* StringArg(const flutter::EncodableMap& args,
                             const char* key) {
  const auto found = args.find(flutter::EncodableValue(std::string(key)));
  if (found == args.end()) {
    return nullptr;
  }
  return std::get_if<std::string>(&found->second);
}

const bool* BoolArg(const flutter::EncodableMap& args, const char* key) {
  const auto found = args.find(flutter::EncodableValue(std::string(key)));
  if (found == args.end()) {
    return nullptr;
  }
  return std::get_if<bool>(&found->second);
}

enum WindowCompositionAttrib : DWORD {
  kWcaAccentPolicy = 19,
};

struct WindowCompositionAttribData {
  WindowCompositionAttrib attrib;
  PVOID data;
  SIZE_T size;
};

enum AccentState : DWORD {
  kAccentDisabled = 0,
  kAccentEnableBlurBehind = 3,
  kAccentEnableAcrylicBlurBehind = 4,
};

struct AccentPolicy {
  AccentState state;
  DWORD flags;
  DWORD gradient_color;
  DWORD animation_id;
};

using SetWindowCompositionAttributeFn =
    BOOL(WINAPI*)(HWND, WindowCompositionAttribData*);
using RtlGetVersionFn = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);

DWORD WindowsBuildNumber() {
  HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  if (ntdll == nullptr) {
    return 0;
  }
  auto rtl_get_version = reinterpret_cast<RtlGetVersionFn>(
      ::GetProcAddress(ntdll, "RtlGetVersion"));
  if (rtl_get_version == nullptr) {
    return 0;
  }
  RTL_OSVERSIONINFOW info = {};
  info.dwOSVersionInfoSize = sizeof(info);
  if (rtl_get_version(&info) != 0) {
    return 0;
  }
  return info.dwBuildNumber;
}

bool ApplyWindowGlass(HWND window, bool dark) {
  if (window == nullptr) {
    return false;
  }
  SetWindowCompositionAttributeFn set_wca = nullptr;
  if (HMODULE user32 = ::GetModuleHandleW(L"user32.dll")) {
    set_wca = reinterpret_cast<SetWindowCompositionAttributeFn>(
        ::GetProcAddress(user32, "SetWindowCompositionAttribute"));
  }
  if (set_wca != nullptr) {
    AccentPolicy disable = {kAccentDisabled, 2, 0, 0};
    WindowCompositionAttribData data = {kWcaAccentPolicy, &disable,
                                        sizeof(disable)};
    set_wca(window, &data);
  }

  constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
  constexpr DWORD kDwmwaCaptionColor = 35;
  constexpr DWORD kDwmwaSystemBackdropType = 38;
  constexpr COLORREF kDwmColorNone = 0xFFFFFFFE;
  constexpr INT kDwmsbtTransientWindow = 3;  // Acrylic

  const DWORD build = WindowsBuildNumber();
  bool applied = false;
  if (build >= 22523) {
    MARGINS margins = {-1, -1, -1, -1};
    ::DwmExtendFrameIntoClientArea(window, &margins);
    BOOL dark_bool = dark ? TRUE : FALSE;
    ::DwmSetWindowAttribute(window, kDwmwaUseImmersiveDarkMode, &dark_bool,
                            sizeof(dark_bool));
    COLORREF color_none = kDwmColorNone;
    ::DwmSetWindowAttribute(window, kDwmwaCaptionColor, &color_none,
                            sizeof(color_none));
    INT backdrop = kDwmsbtTransientWindow;
    applied = SUCCEEDED(::DwmSetWindowAttribute(
        window, kDwmwaSystemBackdropType, &backdrop, sizeof(backdrop)));
  }

  if (!applied) {
    if (set_wca == nullptr) {
      return false;
    }
    // Win11 21H2 uses Acrylic via WCA; Win10 falls back to cheaper BlurBehind.
    const AccentState state = build >= 22000 ? kAccentEnableAcrylicBlurBehind
                                             : kAccentEnableBlurBehind;
    AccentPolicy accent = {state, 2, 0, 0};
    WindowCompositionAttribData data = {kWcaAccentPolicy, &accent,
                                        sizeof(accent)};
    if (!set_wca(window, &data)) {
      return false;
    }
    if (build >= 22000) {
      BOOL dark_bool = dark ? TRUE : FALSE;
      ::DwmSetWindowAttribute(window, kDwmwaUseImmersiveDarkMode, &dark_bool,
                              sizeof(dark_bool));
    }
  }

  // Strip WS_SYSMENU so DWM non-client min/max/close buttons do not reappear
  // over Flutter's custom titlebar controls.
  const LONG_PTR style = ::GetWindowLongPtr(window, GWL_STYLE);
  ::SetWindowLongPtr(window, GWL_STYLE,
                     style & ~static_cast<LONG_PTR>(WS_SYSMENU));
  return true;
}

std::wstring DisplayPath(IShellItem* item) {
  if (item == nullptr) {
    return std::wstring();
  }
  PWSTR path = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) ||
      path == nullptr) {
    return std::wstring();
  }
  std::wstring result(path);
  CoTaskMemFree(path);
  return result;
}

// The modern file dialog has no "files and folders" mode. A custom push button
// lets the user pick the folder they are currently browsing, while the normal
// Open button keeps multi-file selection.
class PickFolderEvents
    : public Microsoft::WRL::RuntimeClass<
          Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
          IFileDialogEvents,
          IFileDialogControlEvents> {
 public:
  PickFolderEvents(IFileDialog* dialog, UINT button_id)
      : dialog_(dialog), button_id_(button_id) {}

  IFACEMETHODIMP OnFileOk(IFileDialog* /*dialog*/) override { return S_OK; }

  IFACEMETHODIMP OnFolderChanging(IFileDialog* /*dialog*/,
                                  IShellItem* /*folder*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnFolderChange(IFileDialog* /*dialog*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnSelectionChange(IFileDialog* /*dialog*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnShareViolation(
      IFileDialog* /*dialog*/, IShellItem* /*item*/,
      FDE_SHAREVIOLATION_RESPONSE* response) override {
    if (response != nullptr) {
      *response = FDESVR_DEFAULT;
    }
    return S_OK;
  }

  IFACEMETHODIMP OnTypeChange(IFileDialog* /*dialog*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnOverwrite(IFileDialog* /*dialog*/, IShellItem* /*item*/,
                             FDE_OVERWRITE_RESPONSE* response) override {
    if (response != nullptr) {
      *response = FDEOR_DEFAULT;
    }
    return S_OK;
  }

  IFACEMETHODIMP OnItemSelected(IFileDialogCustomize* /*customize*/,
                                DWORD /*control_id*/,
                                DWORD /*item_id*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnButtonClicked(IFileDialogCustomize* /*customize*/,
                                 DWORD button_id) override {
    if (button_id != button_id_) {
      return S_OK;
    }

    // A single selected folder wins; otherwise fall back to the folder being
    // browsed, which is what the button label says.
    std::wstring path;
    Microsoft::WRL::ComPtr<IFileOpenDialog> open_dialog;
    if (SUCCEEDED(dialog_.As(&open_dialog)) && open_dialog) {
      Microsoft::WRL::ComPtr<IShellItemArray> selected;
      DWORD count = 0;
      if (SUCCEEDED(open_dialog->GetSelectedItems(&selected)) && selected &&
          SUCCEEDED(selected->GetCount(&count)) && count == 1) {
        Microsoft::WRL::ComPtr<IShellItem> item;
        SFGAOF attributes = 0;
        if (SUCCEEDED(selected->GetItemAt(0, &item)) && item &&
            SUCCEEDED(item->GetAttributes(SFGAO_FOLDER, &attributes)) &&
            (attributes & SFGAO_FOLDER) != 0) {
          path = DisplayPath(item.Get());
        }
      }
    }
    if (path.empty()) {
      Microsoft::WRL::ComPtr<IShellItem> folder;
      if (SUCCEEDED(dialog_->GetFolder(&folder)) && folder) {
        path = DisplayPath(folder.Get());
      }
    }
    if (path.empty()) {
      return S_OK;
    }
    folder_path_ = path;
    dialog_->Close(S_OK);
    return S_OK;
  }

  IFACEMETHODIMP OnCheckButtonToggled(IFileDialogCustomize* /*customize*/,
                                      DWORD /*button_id*/,
                                      BOOL /*checked*/) override {
    return S_OK;
  }

  IFACEMETHODIMP OnControlActivating(IFileDialogCustomize* /*customize*/,
                                     DWORD /*button_id*/) override {
    return S_OK;
  }

  const std::wstring& folder_path() const { return folder_path_; }

 private:
  Microsoft::WRL::ComPtr<IFileDialog> dialog_;
  UINT button_id_;
  std::wstring folder_path_;
};

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  // Also follow OnDestroy if the message loop ended without WM_DESTROY.
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Native titlebar dragging: Dart reports the empty rectangles, the Flutter
  // view yields hits to the host window, and the host answers HTCAPTION.
  flutter_view_ = flutter_controller_->view()->GetNativeWindow();
  SetWindowSubclass(flutter_view_, ChildWndProc, 0xD0A1,
                    reinterpret_cast<DWORD_PTR>(this));
  drag_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dwo/window_drag",
          &flutter::StandardMethodCodec::GetInstance());
  drag_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "setDragRects") {
          result->NotImplemented();
          return;
        }

        drag_rects_.clear();
        const auto* args =
            std::get_if<flutter::EncodableList>(call.arguments());
        if (args != nullptr) {
          for (size_t i = 0; i + 3 < args->size(); i += 4) {
            const auto* left = std::get_if<double>(&(*args)[i]);
            const auto* top = std::get_if<double>(&(*args)[i + 1]);
            const auto* right = std::get_if<double>(&(*args)[i + 2]);
            const auto* bottom = std::get_if<double>(&(*args)[i + 3]);
            if (left == nullptr || top == nullptr || right == nullptr ||
                bottom == nullptr) {
              continue;
            }
            drag_rects_.push_back(RECT{static_cast<LONG>(*left),
                                       static_cast<LONG>(*top),
                                       static_cast<LONG>(*right),
                                       static_cast<LONG>(*bottom)});
          }
        }
        result->Success();
      });

  path_picker_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dwo/path_picker",
          &flutter::StandardMethodCodec::GetInstance());
  path_picker_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "pickPaths") {
          result->NotImplemented();
          return;
        }
        PickPaths(call, std::move(result));
      });

  startup_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dwo/window_startup",
          &flutter::StandardMethodCodec::GetInstance());
  startup_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const HWND window = GetHandle();
        if (call.method_name() == "prepare") {
          const BOOL disabled = TRUE;
          DwmSetWindowAttribute(window, DWMWA_TRANSITIONS_FORCEDISABLED,
                                &disabled, sizeof(disabled));
          // Cloaked windows still compose, without exposing acrylic setup.
          const BOOL cloaked = TRUE;
          const HRESULT status = DwmSetWindowAttribute(
              window, DWMWA_CLOAK, &cloaked, sizeof(cloaked));
          if (FAILED(status)) {
            result->Error("startup_cloak_failed", "Could not prepare window");
            return;
          }
          result->Success();
        } else if (call.method_name() == "reveal") {
          DwmFlush();
          const BOOL cloaked = FALSE;
          const HRESULT status = DwmSetWindowAttribute(
              window, DWMWA_CLOAK, &cloaked, sizeof(cloaked));
          if (FAILED(status)) {
            result->Error("startup_reveal_failed", "Could not reveal window");
            return;
          }
          SetForegroundWindow(window);
          DwmFlush();
          const BOOL disabled = FALSE;
          DwmSetWindowAttribute(window, DWMWA_TRANSITIONS_FORCEDISABLED,
                                &disabled, sizeof(disabled));
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  glass_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.dwoagent.desktop/window_glass",
          &flutter::StandardMethodCodec::GetInstance());
  glass_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "apply") {
          result->NotImplemented();
          return;
        }
        bool dark = false;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          if (const bool* value = BoolArg(*args, "dark")) {
            dark = *value;
          }
        }
        result->Success(
            flutter::EncodableValue(ApplyWindowGlass(GetHandle(), dark)));
      });

  // Dart reveals the window after its themed frame and acrylic are ready.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_view_ != nullptr) {
    RemoveWindowSubclass(flutter_view_, ChildWndProc, 0xD0A1);
    flutter_view_ = nullptr;
  }
  drag_channel_.reset();
  path_picker_channel_.reset();
  startup_channel_.reset();
  glass_channel_.reset();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::PickPaths(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  Microsoft::WRL::ComPtr<IFileOpenDialog> dialog;
  const HRESULT created = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                            CLSCTX_INPROC_SERVER,
                                            IID_PPV_ARGS(&dialog));
  if (FAILED(created) || !dialog) {
    result->Error("picker_unavailable", "Could not create the file dialog");
    return;
  }

  std::wstring title = L"Add files or a folder";
  std::wstring folder_label = L"Select folder";
  bool allow_folders = true;
  if (const auto* args =
          std::get_if<flutter::EncodableMap>(call.arguments())) {
    if (const std::string* value = StringArg(*args, "title")) {
      title = Utf8ToWide(*value);
    }
    if (const std::string* value = StringArg(*args, "folderButton")) {
      folder_label = Utf8ToWide(*value);
    }
    if (const bool* value = BoolArg(*args, "folders")) {
      allow_folders = *value;
    }
  }

  FILEOPENDIALOGOPTIONS options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    options |= FOS_FORCEFILESYSTEM | FOS_ALLOWMULTISELECT | FOS_PATHMUSTEXIST;
    dialog->SetOptions(options);
  }
  dialog->SetTitle(title.c_str());

  Microsoft::WRL::ComPtr<IFileDialogCustomize> customize;
  Microsoft::WRL::ComPtr<PickFolderEvents> events;
  DWORD cookie = 0;
  if (allow_folders) {
    events = Microsoft::WRL::Make<PickFolderEvents>(dialog.Get(),
                                                    kPickFolderButtonId);
  }
  if (allow_folders && SUCCEEDED(dialog.As(&customize)) && customize) {
    if (SUCCEEDED(customize->AddPushButton(kPickFolderButtonId,
                                           folder_label.c_str()))) {
      if (!events || FAILED(dialog->Advise(events.Get(), &cookie))) {
        events.Reset();
        cookie = 0;
      }
    }
  }

  const HRESULT shown = dialog->Show(GetHandle());
  const std::wstring folder_path =
      events ? events->folder_path() : std::wstring();
  if (cookie != 0) {
    dialog->Unadvise(cookie);
  }
  events.Reset();

  if (FAILED(shown)) {
    result->Success(flutter::EncodableValue());
    return;
  }

  flutter::EncodableList paths;
  if (!folder_path.empty()) {
    paths.emplace_back(WideToUtf8(folder_path));
  } else {
    Microsoft::WRL::ComPtr<IShellItemArray> items;
    if (SUCCEEDED(dialog->GetResults(&items)) && items) {
      DWORD count = 0;
      if (SUCCEEDED(items->GetCount(&count))) {
        for (DWORD index = 0; index < count; ++index) {
          Microsoft::WRL::ComPtr<IShellItem> item;
          if (FAILED(items->GetItemAt(index, &item)) || !item) {
            continue;
          }
          const std::wstring path = DisplayPath(item.Get());
          if (!path.empty()) {
            paths.emplace_back(WideToUtf8(path));
          }
        }
      }
    }
  }
  result->Success(flutter::EncodableValue(paths));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_NCHITTEST && IsDragRegionPoint(hwnd, lparam)) {
    return HTCAPTION;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    auto* frame = message == WM_NCCALCSIZE && wparam
                      ? reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)
                      : nullptr;
    const RECT outer = frame ? frame->rgrc[0] : RECT{};
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      // With a hidden title bar, window_manager can leave less room at the
      // top than DWM actually paints. Keep the full Flutter inset visible.
      // Fullscreen has no side frame, maximized windows use the work area.
      if (frame && frame->rgrc[0].left > outer.left && !IsZoomed(hwnd) &&
          !IsIconic(hwnd)) {
        constexpr DWORD kVisibleFrameBorderThickness = 37;
        UINT border = 0;
        if (SUCCEEDED(DwmGetWindowAttribute(hwnd, kVisibleFrameBorderThickness,
                                            &border, sizeof(border)))) {
          RECT& client = frame->rgrc[0];
          const LONG top = outer.top + static_cast<LONG>(border);
          if (client.top < top && top < client.bottom) {
            client.top = top;
          }
        }
      }
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

LRESULT CALLBACK FlutterWindow::ChildWndProc(HWND window,
                                             UINT const message,
                                             WPARAM const wparam,
                                             LPARAM const lparam,
                                             UINT_PTR subclass_id,
                                             DWORD_PTR ref_data) {
  auto* that = reinterpret_cast<FlutterWindow*>(ref_data);
  if (message == WM_NCHITTEST && that != nullptr &&
      that->IsDragRegionPoint(window, lparam)) {
    // Let the host window take the hit and run the native drag loop.
    return HTTRANSPARENT;
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

bool FlutterWindow::IsDragRegionPoint(HWND window, LPARAM lparam) const {
  if (drag_rects_.empty()) {
    return false;
  }
  POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  if (!ScreenToClient(window, &point)) {
    return false;
  }
  for (const auto& rect : drag_rects_) {
    if (PtInRect(&rect, point)) {
      return true;
    }
  }
  return false;
}
