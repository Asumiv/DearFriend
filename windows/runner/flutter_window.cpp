#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuShowId = 1001;
constexpr UINT kTrayMenuQuitId = 1002;

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  const int required = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (required <= 0) {
    return {};
  }
  std::wstring wide(static_cast<size_t>(required), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), required);
  return wide;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

// static
void FlutterWindow::ActivateExistingInstance() {
  const UINT show_msg =
      RegisterWindowMessageW(kShowExistingInstanceMessageName);

  auto find_existing_window = []() -> HWND {
    HWND found = nullptr;
    EnumWindows(
        [](HWND hwnd, LPARAM lparam) -> BOOL {
          if (GetPropW(hwnd, kSingleInstanceWindowProp) != nullptr) {
            *reinterpret_cast<HWND*>(lparam) = hwnd;
            return FALSE;
          }
          return TRUE;
        },
        reinterpret_cast<LPARAM>(&found));
    if (!found) {
      found = FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"DearFriend");
    }
    return found;
  };

  // Retry briefly in case the primary instance acquired the mutex milliseconds
  // ago and is still creating its top-level window.
  HWND existing_hwnd = nullptr;
  for (int attempt = 0; attempt < 15; ++attempt) {
    existing_hwnd = find_existing_window();
    if (existing_hwnd) {
      break;
    }
    Sleep(50);
  }

  if (!existing_hwnd) {
    return;
  }

  DWORD existing_pid = 0;
  GetWindowThreadProcessId(existing_hwnd, &existing_pid);
  if (existing_pid != 0) {
    AllowSetForegroundWindow(existing_pid);
  }

  if (show_msg != 0) {
    PostMessageW(existing_hwnd, show_msg, 0, 0);
  } else {
    ShowWindow(existing_hwnd, IsIconic(existing_hwnd) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(existing_hwnd);
  }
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
  SetupWindowChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  taskbar_created_msg_ = RegisterWindowMessageW(L"TaskbarCreated");
  show_existing_instance_msg_ =
      RegisterWindowMessageW(kShowExistingInstanceMessageName);
  if (HWND hwnd = GetHandle()) {
    SetPropW(hwnd, kSingleInstanceWindowProp, reinterpret_cast<HANDLE>(1));
    if (show_existing_instance_msg_ != 0) {
      ChangeWindowMessageFilterEx(hwnd, show_existing_instance_msg_,
                                  MSGFLT_ALLOW, nullptr);
    }
  }
  if (minimize_to_tray_on_close_) {
    AddOrUpdateTrayIcon();
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupWindowChannel() {
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dear_friend/window",
          &flutter::StandardMethodCodec::GetInstance());

  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HWND hwnd = GetHandle();
        if (!hwnd) {
          result->Success();
          return;
        }
        const std::string& method = call.method_name();
        if (method == "startDrag") {
          ReleaseCapture();
          SendMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
          result->Success();
        } else if (method == "minimize") {
          ShowWindow(hwnd, SW_MINIMIZE);
          result->Success();
        } else if (method == "toggleMaximize") {
          ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
          result->Success(flutter::EncodableValue(IsZoomed(hwnd) != 0));
        } else if (method == "isMaximized") {
          result->Success(flutter::EncodableValue(IsZoomed(hwnd) != 0));
        } else if (method == "close") {
          PostMessage(hwnd, WM_CLOSE, 0, 0);
          result->Success();
        } else if (method == "configureTray") {
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto find_bool = [args](const char* key) -> std::optional<bool> {
              const auto it = args->find(flutter::EncodableValue(key));
              if (it != args->end()) {
                if (const auto* value = std::get_if<bool>(&it->second)) {
                  return *value;
                }
              }
              return std::nullopt;
            };
            auto find_string =
                [args](const char* key) -> std::optional<std::string> {
              const auto it = args->find(flutter::EncodableValue(key));
              if (it != args->end()) {
                if (const auto* value = std::get_if<std::string>(&it->second)) {
                  return *value;
                }
              }
              return std::nullopt;
            };

            if (const auto enabled = find_bool("minimizeToTrayOnClose")) {
              minimize_to_tray_on_close_ = *enabled;
            }
            if (const auto show_label = find_string("showLabel");
                show_label && !show_label->empty()) {
              tray_show_label_ = Utf8ToWide(*show_label);
            }
            if (const auto quit_label = find_string("quitLabel");
                quit_label && !quit_label->empty()) {
              tray_quit_label_ = Utf8ToWide(*quit_label);
            }
            if (const auto tooltip = find_string("tooltip");
                tooltip && !tooltip->empty()) {
              tray_tooltip_ = Utf8ToWide(*tooltip);
            }
          }

          if (minimize_to_tray_on_close_ || hidden_to_tray_) {
            AddOrUpdateTrayIcon();
          } else {
            RemoveTrayIcon();
          }
          result->Success();
        } else if (method == "quit") {
          QuitApplication();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

HICON FlutterWindow::EnsureTrayIconLoaded() {
  if (tray_icon_) {
    return tray_icon_;
  }
  HINSTANCE instance = GetModuleHandleW(nullptr);
  const int icon_w = GetSystemMetrics(SM_CXSMICON);
  const int icon_h = GetSystemMetrics(SM_CYSMICON);
  tray_icon_ = static_cast<HICON>(LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON, icon_w, icon_h,
      LR_DEFAULTCOLOR));
  if (tray_icon_) {
    owns_tray_icon_ = true;
    return tray_icon_;
  }
  tray_icon_ = LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
  owns_tray_icon_ = false;
  return tray_icon_;
}

bool FlutterWindow::AddOrUpdateTrayIcon() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = EnsureTrayIconLoaded();
  wcsncpy_s(nid.szTip, _countof(nid.szTip), tray_tooltip_.c_str(), _TRUNCATE);

  if (!tray_icon_added_) {
    if (!Shell_NotifyIconW(NIM_ADD, &nid)) {
      return false;
    }
    tray_icon_added_ = true;
    tray_hwnd_ = hwnd;
    return true;
  }

  if (!Shell_NotifyIconW(NIM_MODIFY, &nid)) {
    if (!Shell_NotifyIconW(NIM_ADD, &nid)) {
      tray_icon_added_ = false;
      tray_hwnd_ = nullptr;
      return false;
    }
  }
  tray_hwnd_ = hwnd;
  return true;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_icon_added_) {
    return;
  }
  HWND hwnd = tray_hwnd_ ? tray_hwnd_ : GetHandle();
  if (hwnd) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = hwnd;
    nid.uID = kTrayIconId;
    Shell_NotifyIconW(NIM_DELETE, &nid);
  }
  tray_icon_added_ = false;
  tray_hwnd_ = nullptr;
}

bool FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  if (!AddOrUpdateTrayIcon()) {
    return false;
  }

  bool maximized = IsZoomed(hwnd) != 0;
  if (IsIconic(hwnd)) {
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(wp);
    if (GetWindowPlacement(hwnd, &wp)) {
      maximized = (wp.flags & WPF_RESTORETOMAXIMIZED) != 0;
    }
  }
  restore_maximized_from_tray_ = maximized;

  SaveWindowPlacement(hwnd);
  hidden_to_tray_ = true;
  ShowWindow(hwnd, SW_HIDE);
  return true;
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  const bool was_hidden = hidden_to_tray_;
  hidden_to_tray_ = false;

  if (was_hidden) {
    const int show_cmd = restore_maximized_from_tray_
                             ? SW_SHOWMAXIMIZED
                             : (IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
    ShowWindow(hwnd, show_cmd);
    if (flutter_controller_) {
      flutter_controller_->ForceRedraw();
    }
  } else if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else if (!IsWindowVisible(hwnd)) {
    ShowWindow(hwnd, SW_SHOW);
  }

  SetForegroundWindow(hwnd);
  BringWindowToTop(hwnd);

  if (!minimize_to_tray_on_close_) {
    RemoveTrayIcon();
  }
}

void FlutterWindow::ShowTrayContextMenu(HWND hwnd) {
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  AppendMenuW(menu, MF_STRING, kTrayMenuShowId, tray_show_label_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayMenuQuitId, tray_quit_label_.c_str());
  SetMenuDefaultItem(menu, kTrayMenuShowId, FALSE);

  POINT cursor_pos{};
  GetCursorPos(&cursor_pos);

  // Per Win32 guidelines, bring the owner window to the foreground before
  // TrackPopupMenuEx so clicking outside dismisses the menu reliably.
  SetForegroundWindow(hwnd);
  const UINT selected = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, cursor_pos.x,
      cursor_pos.y, hwnd, nullptr));
  PostMessage(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);

  if (selected == kTrayMenuShowId) {
    RestoreFromTray();
  } else if (selected == kTrayMenuQuitId) {
    QuitApplication();
  }
}

void FlutterWindow::QuitApplication() {
  allow_close_ = true;
  RemoveTrayIcon();
  if (HWND hwnd = GetHandle()) {
    PostMessage(hwnd, WM_CLOSE, 0, 0);
  }
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  if (tray_icon_ && owns_tray_icon_) {
    DestroyIcon(tray_icon_);
  }
  tray_icon_ = nullptr;
  owns_tray_icon_ = false;
  window_channel_ = nullptr;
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

  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    tray_icon_added_ = false;
    if (minimize_to_tray_on_close_ || hidden_to_tray_) {
      AddOrUpdateTrayIcon();
    }
    return 0;
  }

  if (show_existing_instance_msg_ != 0 &&
      message == show_existing_instance_msg_) {
    RestoreFromTray();
    return 0;
  }

  switch (message) {
    case kTrayCallbackMessage: {
      const UINT tray_event = LOWORD(lparam);
      if (tray_event == WM_LBUTTONUP || tray_event == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
        return 0;
      }
      if (tray_event == WM_RBUTTONUP || tray_event == WM_CONTEXTMENU) {
        ShowTrayContextMenu(hwnd);
        return 0;
      }
      break;
    }
    case WM_CLOSE:
      if (!allow_close_ && minimize_to_tray_on_close_) {
        if (HideToTray()) {
          return 0;
        }
      }
      RemoveTrayIcon();
      break;
    case WM_ENDSESSION:
      if (wparam != 0) {
        allow_close_ = true;
        RemoveTrayIcon();
      }
      break;
    case WM_DESTROY:
      RemovePropW(hwnd, kSingleInstanceWindowProp);
      RemoveTrayIcon();
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_SIZE: {
      const bool maximized = IsZoomed(hwnd) != 0;
      if (maximized != last_maximized_) {
        last_maximized_ = maximized;
        if (window_channel_) {
          window_channel_->InvokeMethod(
              "onWindowStateChanged",
              std::make_unique<flutter::EncodableValue>(maximized));
        }
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
