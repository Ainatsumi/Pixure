#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {
void ActivateWindow(HWND window) {
  if (IsIconic(window)) {
    ShowWindow(window, SW_RESTORE);
  }
  if (!SetForegroundWindow(window)) {
    FLASHWINFO attention = {sizeof(FLASHWINFO), window,
                            FLASHW_TRAY | FLASHW_TIMERNOFG, 0, 0};
    FlashWindowEx(&attention);
  }
}

void PickFolder(HWND owner, const wchar_t* title,
                flutter::MethodResult<flutter::EncodableValue>& result) {
  Microsoft::WRL::ComPtr<IFileOpenDialog> picker;
  HRESULT status = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                    CLSCTX_INPROC_SERVER,
                                    IID_PPV_ARGS(picker.GetAddressOf()));
  FILEOPENDIALOGOPTIONS flags = {};
  if (SUCCEEDED(status)) {
    status = picker->GetOptions(&flags);
  }
  if (SUCCEEDED(status)) {
    status = picker->SetOptions(flags | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                                FOS_PATHMUSTEXIST | FOS_NOCHANGEDIR);
  }
  if (SUCCEEDED(status)) {
    picker->SetTitle(title);
    status = picker->Show(owner);
  }
  if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    result.Success();
    return;
  }
  Microsoft::WRL::ComPtr<IShellItem> folder;
  if (SUCCEEDED(status)) {
    status = picker->GetResult(folder.GetAddressOf());
  }
  PWSTR path = nullptr;
  if (SUCCEEDED(status)) {
    status = folder->GetDisplayName(SIGDN_FILESYSPATH, &path);
  }
  const std::string chosen = Utf8FromUtf16(path);
  CoTaskMemFree(path);
  if (FAILED(status) || chosen.empty()) {
    result.Error("folder_picker", "Unable to select a filesystem folder.");
    return;
  }
  result.Success(flutter::EncodableValue(chosen));
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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
  desktop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "pixure/desktop",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "pickFolder") {
          PickFolder(GetHandle(),
                     L"\u9009\u62e9\u56fe\u7247\u6587\u4ef6\u5939", *result);
        } else if (call.method_name() == "pickDownloadFolder") {
          PickFolder(GetHandle(),
                     L"\u9009\u62e9\u4fdd\u5b58\u6587\u4ef6\u5939", *result);
        } else if (call.method_name() == "activate") {
          ActivateWindow(GetHandle());
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (desktop_channel_) {
    desktop_channel_->SetMethodCallHandler(nullptr);
    desktop_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
