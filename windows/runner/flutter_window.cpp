#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <optional>
#include <variant>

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

void PickPath(HWND owner, const wchar_t* title, bool directory,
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
    status = picker->SetOptions(flags | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                                FOS_NOCHANGEDIR | (directory ? FOS_PICKFOLDERS :
                                FOS_FILEMUSTEXIST | FOS_STRICTFILETYPES));
  }
  if (SUCCEEDED(status) && !directory) {
    const COMDLG_FILTERSPEC zip[] = {{L"Pixure ZIP (*.zip)", L"*.zip"}};
    status = picker->SetFileTypes(1, zip);
  }
  if (SUCCEEDED(status)) {
    picker->SetTitle(title);
    status = picker->Show(owner);
  }
  if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    result.Success();
    return;
  }
  Microsoft::WRL::ComPtr<IShellItem> item;
  if (SUCCEEDED(status)) {
    status = picker->GetResult(item.GetAddressOf());
  }
  PWSTR path = nullptr;
  if (SUCCEEDED(status)) {
    status = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
  }
  const std::string chosen = Utf8FromUtf16(path);
  CoTaskMemFree(path);
  if (FAILED(status) || chosen.empty()) {
    result.Error(directory ? "folder_picker" : "zip_picker", "Unable to choose a filesystem path.");
    return;
  }
  result.Success(flutter::EncodableValue(chosen));
}

bool OpenPixureRelease(HWND owner, const std::string& tag) {
  if (tag.size() < 6 || tag.size() > 68 || tag[0] != 'v' ||
      tag[1] < '0' || tag[1] > '9' || tag.back() == '.' ||
      tag.find("..") != std::string::npos ||
      !std::all_of(tag.begin(), tag.end(), [](unsigned char ch) {
        return (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') ||
               ch == '.' || ch == '-';
      })) {
    return false;
  }
  const std::wstring url = L"https://github.com/Ainatsumi/Pixure/releases/tag/" +
                           std::wstring(tag.begin(), tag.end());
  return reinterpret_cast<INT_PTR>(
             ShellExecuteW(owner, L"open", url.c_str(), nullptr, nullptr,
                           SW_SHOWNORMAL)) > 32;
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
          PickPath(GetHandle(),
                   L"\u9009\u62e9\u56fe\u7247\u6587\u4ef6\u5939", true, *result);
        } else if (call.method_name() == "pickDownloadFolder") {
          PickPath(GetHandle(),
                   L"\u9009\u62e9\u4fdd\u5b58\u6587\u4ef6\u5939", true, *result);
        } else if (call.method_name() == "pickUpdateZip") {
          PickPath(GetHandle(), L"\u9009\u62e9 Pixure ZIP", false, *result);
        } else if (call.method_name() == "pixureVersion") {
          result->Success(flutter::EncodableValue(std::string(FLUTTER_VERSION)));
        } else if (call.method_name() == "openPixureRelease") {
          const auto* args = call.arguments();
          const auto* tag = args ? std::get_if<std::string>(args) : nullptr;
          result->Success(
              flutter::EncodableValue(tag && OpenPixureRelease(GetHandle(), *tag)));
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
