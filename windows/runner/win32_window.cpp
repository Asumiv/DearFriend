#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cstdint>
#include <optional>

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

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

#ifndef DWMWCP_ROUND
#define DWMWCP_ROUND 2
#endif

void ExtendFrameIntoClientArea(HWND hwnd) {
  const MARGINS margins = {0, 0, 1, 0};
  DwmExtendFrameIntoClientArea(hwnd, &margins);
  const DWORD corner_pref = DWMWCP_ROUND;
  DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner_pref,
                        sizeof(corner_pref));
}

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

constexpr const wchar_t kWindowPlacementRegKey[] =
    L"Software\\com.dearfriend\\DearFriend\\Window";
constexpr const wchar_t kRegValueLeft[] = L"Left";
constexpr const wchar_t kRegValueTop[] = L"Top";
constexpr const wchar_t kRegValueWidth[] = L"Width";
constexpr const wchar_t kRegValueHeight[] = L"Height";
constexpr const wchar_t kRegValueMaximized[] = L"Maximized";

constexpr int kMinWindowLogicalWidth = 640;
constexpr int kMinWindowLogicalHeight = 500;
constexpr int kTitleBarLogicalHeight = 52;
constexpr int kMinVisibleTitleBarLogicalWidth = 120;
constexpr LONG kMaxReasonableCoord = 32768;
constexpr LONG kMaxReasonableSize = 16384;

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

struct PersistedWindowPlacement {
  LONG left = 0;
  LONG top = 0;
  LONG width = 0;
  LONG height = 0;
  bool maximized = false;
};

bool ReadRegInt32(HKEY key, const wchar_t* value_name, LONG* out_value) {
  DWORD raw = 0;
  DWORD size = sizeof(raw);
  const LSTATUS status = RegGetValueW(key, nullptr, value_name,
                                      RRF_RT_REG_DWORD, nullptr, &raw, &size);
  if (status != ERROR_SUCCESS || size != sizeof(raw)) {
    return false;
  }
  *out_value = static_cast<LONG>(static_cast<int32_t>(raw));
  return true;
}

void WriteRegInt32(HKEY key, const wchar_t* value_name, LONG value) {
  const DWORD raw = static_cast<DWORD>(static_cast<int32_t>(value));
  RegSetValueExW(key, value_name, 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&raw), sizeof(raw));
}

std::optional<PersistedWindowPlacement> LoadSavedWindowPlacement() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kWindowPlacementRegKey, 0, KEY_READ,
                    &key) != ERROR_SUCCESS) {
    return std::nullopt;
  }

  PersistedWindowPlacement placement;
  LONG maximized_raw = 0;
  const bool ok = ReadRegInt32(key, kRegValueLeft, &placement.left) &&
                  ReadRegInt32(key, kRegValueTop, &placement.top) &&
                  ReadRegInt32(key, kRegValueWidth, &placement.width) &&
                  ReadRegInt32(key, kRegValueHeight, &placement.height);
  if (ok && ReadRegInt32(key, kRegValueMaximized, &maximized_raw)) {
    placement.maximized = maximized_raw != 0;
  }
  RegCloseKey(key);

  if (!ok || placement.width <= 0 || placement.height <= 0 ||
      placement.width > kMaxReasonableSize ||
      placement.height > kMaxReasonableSize ||
      placement.left < -kMaxReasonableCoord ||
      placement.left > kMaxReasonableCoord ||
      placement.top < -kMaxReasonableCoord ||
      placement.top > kMaxReasonableCoord) {
    return std::nullopt;
  }
  return placement;
}

void PersistWindowPlacement(const PersistedWindowPlacement& placement) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowPlacementRegKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }

  WriteRegInt32(key, kRegValueLeft, placement.left);
  WriteRegInt32(key, kRegValueTop, placement.top);
  WriteRegInt32(key, kRegValueWidth, placement.width);
  WriteRegInt32(key, kRegValueHeight, placement.height);
  WriteRegInt32(key, kRegValueMaximized, placement.maximized ? 1 : 0);
  RegCloseKey(key);
}

RECT ClampWindowRectToMonitor(const PersistedWindowPlacement& saved) {
  RECT saved_rect = {saved.left, saved.top, saved.left + saved.width,
                     saved.top + saved.height};
  HMONITOR monitor = MonitorFromRect(&saved_rect, MONITOR_DEFAULTTONEAREST);

  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(monitor_info);
  if (!GetMonitorInfoW(monitor, &monitor_info)) {
    return saved_rect;
  }

  const RECT& work = monitor_info.rcWork;
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double scale = dpi / 96.0;
  const int frame_x = GetSystemMetricsForDpi(SM_CXFRAME, dpi) +
                      GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
  const int frame_y = GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
                      GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);

  const LONG work_width = work.right - work.left;
  const LONG work_height = work.bottom - work.top;
  const LONG max_width = work_width + static_cast<LONG>(2 * frame_x);
  const LONG max_height = work_height + static_cast<LONG>(frame_y);
  const LONG min_width =
      std::min(static_cast<LONG>(Scale(kMinWindowLogicalWidth, scale)),
               max_width);
  const LONG min_height =
      std::min(static_cast<LONG>(Scale(kMinWindowLogicalHeight, scale)),
               max_height);

  const LONG width = std::clamp(saved.width, min_width, max_width);
  const LONG height = std::clamp(saved.height, min_height, max_height);
  LONG left = saved.left;
  LONG top = saved.top;

  // Keep the exact saved position as long as a draggable portion of the top
  // masthead remains inside the nearest monitor's work area. Only nudge the
  // window back on-screen if displays or resolutions changed.
  const LONG vis_left = left + frame_x;
  const LONG vis_right = left + width - frame_x;
  const LONG overlap_left = std::max(vis_left, work.left);
  const LONG overlap_right = std::min(vis_right, work.right);
  const LONG visible_title_width = overlap_right - overlap_left;
  const LONG min_visible_width = std::min(
      static_cast<LONG>(Scale(kMinVisibleTitleBarLogicalWidth, scale)),
      std::max<LONG>(1, vis_right - vis_left));
  const LONG min_visible_height =
      static_cast<LONG>(Scale(kTitleBarLogicalHeight, scale));

  const bool title_bar_reachable =
      visible_title_width >= min_visible_width &&
      top >= work.top &&
      top <= work.bottom - min_visible_height;

  if (!title_bar_reachable) {
    const LONG min_left = work.left - frame_x;
    const LONG max_left = work.right + frame_x - width;
    left = std::clamp(left, min_left, std::max(min_left, max_left));

    const LONG min_top = work.top;
    const LONG max_top = work.bottom + frame_y - height;
    top = std::clamp(top, min_top, std::max(min_top, max_top));
  }

  return RECT{left, top, left + width, top + height};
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
  has_shown_ = false;
  in_size_move_ = false;
  has_valid_normal_rect_ = false;
  restore_maximized_on_show_ = false;
  placement_saved_on_close_ = false;
  has_last_saved_placement_ = false;

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  int create_x = 0;
  int create_y = 0;
  int create_width = 0;
  int create_height = 0;

  if (const auto saved = LoadSavedWindowPlacement()) {
    const RECT clamped = ClampWindowRectToMonitor(*saved);
    create_x = static_cast<int>(clamped.left);
    create_y = static_cast<int>(clamped.top);
    create_width = static_cast<int>(clamped.right - clamped.left);
    create_height = static_cast<int>(clamped.bottom - clamped.top);
    last_normal_rect_ = clamped;
    has_valid_normal_rect_ = true;
    restore_maximized_on_show_ = saved->maximized;
    last_saved_placement_ = {saved->left, saved->top, saved->width,
                             saved->height, saved->maximized};
    has_last_saved_placement_ = true;
  } else {
    const POINT target_point = {static_cast<LONG>(origin.x),
                                static_cast<LONG>(origin.y)};
    HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    double scale_factor = dpi / 96.0;
    create_x = Scale(origin.x, scale_factor);
    create_y = Scale(origin.y, scale_factor);
    create_width = Scale(size.width, scale_factor);
    create_height = Scale(size.height, scale_factor);
  }

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      create_x, create_y, create_width, create_height,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  ExtendFrameIntoClientArea(window);

  // Trigger WM_NCCALCSIZE immediately so the native title bar is hidden from
  // the very first frame while preserving native shadow, rounded corners, and
  // resize borders.
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                   SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  const int show_cmd =
      restore_maximized_on_show_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
  restore_maximized_on_show_ = false;
  const bool shown = ShowWindow(window_handle_, show_cmd) != 0;
  has_shown_ = true;
  if (window_handle_ && !IsIconic(window_handle_) && !IsZoomed(window_handle_)) {
    UpdateLastNormalRect(window_handle_);
  }
  return shown;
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
      if (wparam == TRUE) {
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        const HMONITOR monitor =
            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
        const int frame_x = GetSystemMetricsForDpi(SM_CXFRAME, dpi) +
                            GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
        const int frame_y = GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
                            GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);

        // Keep native left/right/bottom resize borders and trim top title bar.
        params->rgrc[0].left += frame_x;
        params->rgrc[0].right -= frame_x;
        params->rgrc[0].bottom -= frame_y;
        if (IsZoomed(hwnd)) {
          params->rgrc[0].top += frame_y;
        }
        return 0;
      }
      break;
    }

    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const HMONITOR monitor =
          MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
      const double scale = dpi / 96.0;
      info->ptMinTrackSize.x = Scale(kMinWindowLogicalWidth, scale);
      info->ptMinTrackSize.y = Scale(kMinWindowLogicalHeight, scale);
      return 0;
    }

    case WM_DWMCOMPOSITIONCHANGED:
      ExtendFrameIntoClientArea(hwnd);
      return 0;

    case WM_ENTERSIZEMOVE:
      in_size_move_ = true;
      break;

    case WM_EXITSIZEMOVE:
      in_size_move_ = false;
      UpdateLastNormalRect(hwnd);
      SaveWindowPlacement(hwnd);
      break;

    case WM_MOVE:
      if (has_shown_ && !in_size_move_) {
        UpdateLastNormalRect(hwnd);
      }
      break;

    case WM_CLOSE:
      SaveWindowPlacement(hwnd);
      placement_saved_on_close_ = true;
      break;

    case WM_DESTROY:
      if (!placement_saved_on_close_) {
        SaveWindowPlacement(hwnd);
        placement_saved_on_close_ = true;
      }
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      if (has_shown_) {
        if (wparam == SIZE_RESTORED && !in_size_move_) {
          UpdateLastNormalRect(hwnd);
        }
        if (!in_size_move_ &&
            (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED)) {
          SaveWindowPlacement(hwnd);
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

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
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
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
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

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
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

void Win32Window::UpdateLastNormalRect(HWND hwnd) {
  if (!hwnd || IsIconic(hwnd) || IsZoomed(hwnd)) {
    return;
  }
  RECT rect{};
  if (GetWindowRect(hwnd, &rect) &&
      rect.right > rect.left && rect.bottom > rect.top) {
    last_normal_rect_ = rect;
    has_valid_normal_rect_ = true;
  }
}

void Win32Window::SaveWindowPlacement(HWND hwnd) {
  if (!hwnd || !has_shown_ || !IsWindowVisible(hwnd)) {
    return;
  }
  if (!IsIconic(hwnd) && !IsZoomed(hwnd)) {
    UpdateLastNormalRect(hwnd);
  }
  if (!has_valid_normal_rect_) {
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(wp);
    if (GetWindowPlacement(hwnd, &wp) &&
        wp.rcNormalPosition.right > wp.rcNormalPosition.left &&
        wp.rcNormalPosition.bottom > wp.rcNormalPosition.top) {
      RECT rect = wp.rcNormalPosition;
      HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      MONITORINFO mi{};
      mi.cbSize = sizeof(mi);
      if (GetMonitorInfoW(monitor, &mi)) {
        const LONG dx = mi.rcWork.left - mi.rcMonitor.left;
        const LONG dy = mi.rcWork.top - mi.rcMonitor.top;
        OffsetRect(&rect, dx, dy);
      }
      last_normal_rect_ = rect;
      has_valid_normal_rect_ = true;
    } else {
      return;
    }
  }

  bool maximized = IsZoomed(hwnd) != 0;
  if (IsIconic(hwnd)) {
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(wp);
    if (GetWindowPlacement(hwnd, &wp)) {
      maximized = (wp.flags & WPF_RESTORETOMAXIMIZED) != 0;
    }
  }

  const LONG width = last_normal_rect_.right - last_normal_rect_.left;
  const LONG height = last_normal_rect_.bottom - last_normal_rect_.top;
  if (width <= 0 || height <= 0) {
    return;
  }

  const SavedWindowPlacement placement = {
      last_normal_rect_.left, last_normal_rect_.top, width, height, maximized};

  if (has_last_saved_placement_ &&
      last_saved_placement_.left == placement.left &&
      last_saved_placement_.top == placement.top &&
      last_saved_placement_.width == placement.width &&
      last_saved_placement_.height == placement.height &&
      last_saved_placement_.maximized == placement.maximized) {
    return;
  }

  PersistWindowPlacement({placement.left, placement.top, placement.width,
                          placement.height, placement.maximized});
  last_saved_placement_ = placement;
  has_last_saved_placement_ = true;
}
