#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <objidl.h>
#include <shellapi.h>

#include <algorithm>
#include <cstring>
#include <fstream>
#include <optional>
#include <string>
#include <variant>
#include <vector>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus
#include <gdiplus.h>

#include "flutter/generated_plugin_registrant.h"
#include "preview_archive.h"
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

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return {};
  }
  const int required = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0,
      nullptr, nullptr);
  if (required <= 0) {
    return {};
  }
  std::string utf8(static_cast<size_t>(required), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      utf8.data(), required, nullptr, nullptr);
  return utf8;
}

bool HasSupportedImageExtension(const std::wstring& path) {
  const auto dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos) {
    return false;
  }
  std::wstring ext = path.substr(dot);
  std::transform(ext.begin(), ext.end(), ext.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(towlower(c)); });
  return ext == L".png" || ext == L".jpg" || ext == L".jpeg" ||
         ext == L".webp" || ext == L".gif" || ext == L".bmp";
}

bool EncodeGdiplusBitmapToPng(Gdiplus::Bitmap* bitmap,
                              std::vector<uint8_t>* out_bytes) {
  if (!bitmap || bitmap->GetLastStatus() != Gdiplus::Ok || !out_bytes) {
    return false;
  }
  // Standard Windows GDI+ PNG encoder CLSID.
  static const CLSID kPngClsid = {
      0x557cf406,
      0x1a04,
      0x11d3,
      {0x9a, 0x73, 0x00, 0x00, 0xf8, 0x1e, 0xf3, 0x2e}};

  IStream* stream = nullptr;
  if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) || !stream) {
    return false;
  }
  const Gdiplus::Status save_status = bitmap->Save(stream, &kPngClsid, nullptr);
  if (save_status != Gdiplus::Ok) {
    stream->Release();
    return false;
  }

  HGLOBAL hglobal = nullptr;
  bool ok = false;
  if (SUCCEEDED(GetHGlobalFromStream(stream, &hglobal)) && hglobal) {
    STATSTG stat{};
    if (SUCCEEDED(stream->Stat(&stat, STATFLAG_NONAME)) &&
        stat.cbSize.QuadPart > 0 &&
        stat.cbSize.QuadPart <= 15 * 1024 * 1024) {
      const size_t size = static_cast<size_t>(stat.cbSize.QuadPart);
      if (const void* ptr = GlobalLock(hglobal)) {
        out_bytes->assign(static_cast<const uint8_t*>(ptr),
                          static_cast<const uint8_t*>(ptr) + size);
        GlobalUnlock(hglobal);
        ok = !out_bytes->empty();
      }
    }
  }
  stream->Release();
  return ok;
}

bool ConvertDibToPng(const uint8_t* dib_data,
                     size_t dib_size,
                     std::vector<uint8_t>* out_bytes) {
  if (!dib_data || dib_size < sizeof(BITMAPINFOHEADER)) {
    return false;
  }
  const auto* bih = reinterpret_cast<const BITMAPINFOHEADER*>(dib_data);
  if (bih->biSize < sizeof(BITMAPINFOHEADER) || bih->biSize > dib_size) {
    return false;
  }

  size_t offset = bih->biSize;
  if (bih->biCompression == BI_BITFIELDS &&
      bih->biSize == sizeof(BITMAPINFOHEADER)) {
    offset += 3 * sizeof(DWORD);
  }
  if (bih->biBitCount <= 8) {
    const DWORD colors =
        bih->biClrUsed != 0 ? bih->biClrUsed : (1u << bih->biBitCount);
    offset += static_cast<size_t>(colors) * sizeof(RGBQUAD);
  }
  if (offset >= dib_size) {
    return false;
  }

  Gdiplus::GdiplusStartupInput startup_input;
  ULONG_PTR gdiplus_token = 0;
  if (Gdiplus::GdiplusStartup(&gdiplus_token, &startup_input, nullptr) !=
      Gdiplus::Ok) {
    return false;
  }

  bool ok = false;
  {
    std::unique_ptr<Gdiplus::Bitmap> bitmap(Gdiplus::Bitmap::FromBITMAPINFO(
        reinterpret_cast<const BITMAPINFO*>(dib_data),
        const_cast<uint8_t*>(dib_data + offset)));
    ok = EncodeGdiplusBitmapToPng(bitmap.get(), out_bytes);
  }
  Gdiplus::GdiplusShutdown(gdiplus_token);
  return ok;
}

bool ConvertImageFileToPng(const std::wstring& path,
                           std::vector<uint8_t>* out_bytes) {
  Gdiplus::GdiplusStartupInput startup_input;
  ULONG_PTR gdiplus_token = 0;
  if (Gdiplus::GdiplusStartup(&gdiplus_token, &startup_input, nullptr) !=
      Gdiplus::Ok) {
    return false;
  }
  bool ok = false;
  {
    std::unique_ptr<Gdiplus::Bitmap> bitmap(
        Gdiplus::Bitmap::FromFile(path.c_str()));
    ok = EncodeGdiplusBitmapToPng(bitmap.get(), out_bytes);
  }
  Gdiplus::GdiplusShutdown(gdiplus_token);
  return ok;
}


HGLOBAL MakeClipboardBuffer(const void* bytes, size_t size) {
  HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE, size);
  if (!handle) return nullptr;
  if (void* destination = GlobalLock(handle)) {
    std::memcpy(destination, bytes, size);
    GlobalUnlock(handle);
    return handle;
  }
  GlobalFree(handle);
  return nullptr;
}

HGLOBAL MakeClipboardDibV5(Gdiplus::Bitmap* bitmap) {
  if (!bitmap || bitmap->GetLastStatus() != Gdiplus::Ok) return nullptr;
  const UINT width = bitmap->GetWidth();
  const UINT height = bitmap->GetHeight();
  if (width == 0 || height == 0 || width > 4096 || height > 4096) {
    return nullptr;
  }

  const size_t row_size = static_cast<size_t>(width) * 4;
  const size_t pixel_size = row_size * height;
  HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT,
                               sizeof(BITMAPV5HEADER) + pixel_size);
  if (!handle) return nullptr;
  auto* memory = static_cast<uint8_t*>(GlobalLock(handle));
  if (!memory) {
    GlobalFree(handle);
    return nullptr;
  }

  auto* header = reinterpret_cast<BITMAPV5HEADER*>(memory);
  header->bV5Size = sizeof(BITMAPV5HEADER);
  header->bV5Width = static_cast<LONG>(width);
  header->bV5Height = -static_cast<LONG>(height);
  header->bV5Planes = 1;
  header->bV5BitCount = 32;
  header->bV5Compression = BI_BITFIELDS;
  header->bV5SizeImage = static_cast<DWORD>(pixel_size);
  header->bV5RedMask = 0x00ff0000;
  header->bV5GreenMask = 0x0000ff00;
  header->bV5BlueMask = 0x000000ff;
  header->bV5AlphaMask = 0xff000000;
  header->bV5CSType = LCS_sRGB;
  header->bV5Intent = LCS_GM_IMAGES;

  Gdiplus::Rect rect(0, 0, static_cast<INT>(width), static_cast<INT>(height));
  Gdiplus::BitmapData locked{};
  bool ok = bitmap->LockBits(&rect, Gdiplus::ImageLockModeRead,
                              PixelFormat32bppARGB, &locked) == Gdiplus::Ok;
  if (ok) {
    auto* pixels = memory + sizeof(BITMAPV5HEADER);
    const auto* start = static_cast<const uint8_t*>(locked.Scan0);
    for (UINT y = 0; y < height; y++) {
      std::memcpy(pixels + y * row_size,
                  start + static_cast<INT>(y) * locked.Stride, row_size);
    }
    bitmap->UnlockBits(&locked);
  }
  GlobalUnlock(handle);
  if (!ok) {
    GlobalFree(handle);
    return nullptr;
  }
  return handle;
}

HGLOBAL MakeDibFromPng(const std::vector<uint8_t>& png) {
  Gdiplus::GdiplusStartupInput input;
  ULONG_PTR token = 0;
  if (Gdiplus::GdiplusStartup(&token, &input, nullptr) != Gdiplus::Ok) {
    return nullptr;
  }
  HGLOBAL dib = nullptr;
  if (HGLOBAL bytes = MakeClipboardBuffer(png.data(), png.size())) {
    IStream* stream = nullptr;
    if (SUCCEEDED(CreateStreamOnHGlobal(bytes, TRUE, &stream)) && stream) {
      {
        std::unique_ptr<Gdiplus::Bitmap> bitmap(
            Gdiplus::Bitmap::FromStream(stream));
        dib = MakeClipboardDibV5(bitmap.get());
      }
      stream->Release();
    } else {
      GlobalFree(bytes);
    }
  }
  Gdiplus::GdiplusShutdown(token);
  return dib;
}

bool WriteClipboardImageNative(HWND hwnd, const std::vector<uint8_t>& png) {
  constexpr uint8_t kPngSignature[] = {0x89, 0x50, 0x4e, 0x47,
                                      0x0d, 0x0a, 0x1a, 0x0a};
  if (png.size() <= sizeof(kPngSignature) || png.size() > 64 * 1024 * 1024 ||
      std::memcmp(png.data(), kPngSignature, sizeof(kPngSignature)) != 0) {
    return false;
  }

  // DIBv5 works with native consumers that don't support the registered PNG
  // format. Prepare both before opening/emptying the user's clipboard.
  HGLOBAL dib = MakeDibFromPng(png);
  if (!dib) return false;
  const UINT png_format = RegisterClipboardFormatW(L"PNG");
  HGLOBAL encoded = png_format != 0
                        ? MakeClipboardBuffer(png.data(), png.size())
                        : nullptr;
  bool written = false;
  if (OpenClipboard(hwnd)) {
    if (EmptyClipboard()) {
      if (SetClipboardData(CF_DIBV5, dib)) {
        dib = nullptr;  // The OS now owns this memory handle.
        written = true;
      }
      if (encoded && SetClipboardData(png_format, encoded)) {
        encoded = nullptr;
        written = true;
      }
    }
    CloseClipboard();
  }
  if (dib) GlobalFree(dib);
  if (encoded) GlobalFree(encoded);
  return written;
}

flutter::EncodableList ReadClipboardImagesNative(HWND hwnd) {
  flutter::EncodableList results;
  constexpr size_t kMaxBytes = 15 * 1024 * 1024;
  constexpr UINT kMaxImages = 4;

  if (!OpenClipboard(hwnd)) {
    return results;
  }

  auto make_entry = [](std::vector<uint8_t> bytes,
                       const std::string& file_name) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("bytes")] =
        flutter::EncodableValue(std::move(bytes));
    map[flutter::EncodableValue("fileName")] =
        flutter::EncodableValue(file_name);
    return flutter::EncodableValue(std::move(map));
  };

  // 1. Copied image files from Windows Explorer (CF_HDROP).
  if (IsClipboardFormatAvailable(CF_HDROP)) {
    if (HANDLE hdrop_handle = GetClipboardData(CF_HDROP)) {
      HDROP hdrop = static_cast<HDROP>(hdrop_handle);
      const UINT count = DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
      for (UINT i = 0; i < count && results.size() < kMaxImages; ++i) {
        const UINT len = DragQueryFileW(hdrop, i, nullptr, 0);
        if (len == 0) continue;
        std::wstring path(len + 1, L'\0');
        DragQueryFileW(hdrop, i, path.data(), len + 1);
        path.resize(len);
        if (!HasSupportedImageExtension(path)) continue;

        const auto slash = path.find_last_of(L"\\/");
        const std::wstring base =
            slash == std::wstring::npos ? path : path.substr(slash + 1);
        const auto dot = base.find_last_of(L'.');
        std::wstring ext = dot == std::wstring::npos ? L"" : base.substr(dot);
        std::transform(
            ext.begin(), ext.end(), ext.begin(),
            [](wchar_t c) { return static_cast<wchar_t>(towlower(c)); });

        if (ext == L".bmp") {
          std::vector<uint8_t> png_bytes;
          if (ConvertImageFileToPng(path, &png_bytes)) {
            results.push_back(make_entry(std::move(png_bytes), "clipboard.png"));
          }
          continue;
        }

        std::ifstream file(path, std::ios::binary | std::ios::ate);
        if (!file.is_open()) continue;
        const std::streamsize size = file.tellg();
        if (size <= 0 || static_cast<size_t>(size) > kMaxBytes) continue;
        file.seekg(0, std::ios::beg);
        std::vector<uint8_t> bytes(static_cast<size_t>(size));
        if (file.read(reinterpret_cast<char*>(bytes.data()), size)) {
          results.push_back(make_entry(std::move(bytes), WideToUtf8(base)));
        }
      }
    }
  }

  // 2. Native PNG clipboard format (browsers, WeChat, Snipaste, Discord, etc.).
  if (results.empty()) {
    const UINT png_formats[] = {
        RegisterClipboardFormatW(L"PNG"),
        RegisterClipboardFormatW(L"image/png"),
    };
    for (UINT fmt : png_formats) {
      if (fmt != 0 && IsClipboardFormatAvailable(fmt)) {
        if (HANDLE hmem = GetClipboardData(fmt)) {
          const SIZE_T size = GlobalSize(hmem);
          if (size > 8 && size <= kMaxBytes) {
            if (const void* ptr = GlobalLock(hmem)) {
              std::vector<uint8_t> bytes(
                  static_cast<const uint8_t*>(ptr),
                  static_cast<const uint8_t*>(ptr) + size);
              GlobalUnlock(hmem);
              results.push_back(make_entry(std::move(bytes), "clipboard.png"));
              break;
            }
          }
        }
      }
    }
  }

  // 3. Standard Win32 DIB / screenshot bitmap (Win+Shift+S, PrintScreen, Paint).
  if (results.empty() && IsClipboardFormatAvailable(CF_DIB)) {
    if (HANDLE hmem = GetClipboardData(CF_DIB)) {
      const SIZE_T size = GlobalSize(hmem);
      if (size >= sizeof(BITMAPINFOHEADER) && size <= 64 * 1024 * 1024) {
        if (const void* ptr = GlobalLock(hmem)) {
          std::vector<uint8_t> png_bytes;
          const bool converted = ConvertDibToPng(
              static_cast<const uint8_t*>(ptr), static_cast<size_t>(size),
              &png_bytes);
          GlobalUnlock(hmem);
          if (converted && !png_bytes.empty()) {
            results.push_back(
                make_entry(std::move(png_bytes), "screenshot.png"));
          }
        }
      }
    }
  }

  CloseClipboard();
  return results;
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
  preview_archive_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dearfriend/preview_recovery",
          &flutter::StandardMethodCodec::GetInstance());
  preview_archive_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "archive") {
          result->NotImplemented();
          return;
        }
        const auto* path = call.arguments()
            ? std::get_if<std::string>(call.arguments()) : nullptr;
        if (!path || path->empty()) {
          result->Error("invalid_argument");
          return;
        }
        const char* error = preview_archive::Archive(Utf8ToWide(*path));
        if (error) result->Error(error);
        else result->Success();
      });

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
        } else if (method == "readClipboardImages") {
          result->Success(
              flutter::EncodableValue(ReadClipboardImagesNative(hwnd)));
        } else if (method == "writeClipboardImage") {
          const auto* bytes = call.arguments()
                                  ? std::get_if<std::vector<uint8_t>>(
                                        call.arguments())
                                  : nullptr;
          result->Success(flutter::EncodableValue(
              bytes && WriteClipboardImageNative(hwnd, *bytes)));
        } else if (method == "showNotification") {
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            std::wstring title = L"DearFriend";
            std::wstring body;
            const auto title_it = args->find(flutter::EncodableValue("title"));
            if (title_it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&title_it->second);
                  s && !s->empty()) {
                title = Utf8ToWide(*s);
              }
            }
            const auto body_it = args->find(flutter::EncodableValue("body"));
            if (body_it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&body_it->second);
                  s && !s->empty()) {
                body = Utf8ToWide(*s);
              }
            }
            if (!body.empty() && (tray_icon_added_ || AddOrUpdateTrayIcon())) {
              NOTIFYICONDATAW nid{};
              nid.cbSize = sizeof(nid);
              nid.hWnd = tray_hwnd_ ? tray_hwnd_ : hwnd;
              nid.uID = kTrayIconId;
              nid.uFlags = NIF_INFO;
              nid.dwInfoFlags = NIIF_INFO;
              wcsncpy_s(nid.szInfoTitle, _countof(nid.szInfoTitle),
                        title.c_str(), _TRUNCATE);
              wcsncpy_s(nid.szInfo, _countof(nid.szInfo), body.c_str(),
                        _TRUNCATE);
              Shell_NotifyIconW(NIM_MODIFY, &nid);
            }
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
  preview_archive_channel_ = nullptr;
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
