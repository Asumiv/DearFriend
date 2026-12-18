#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  static constexpr wchar_t kSingleInstanceMutexName[] =
      L"Local\\DearFriend_SingleInstance_7E8C3A42-9F1B-4D6A-A8E5-2C3D4E5F6A7B";
  static constexpr wchar_t kSingleInstanceWindowProp[] =
      L"DearFriend_SingleInstanceWindow_7E8C3A42-9F1B-4D6A-A8E5-2C3D4E5F6A7B";
  static constexpr wchar_t kShowExistingInstanceMessageName[] =
      L"DearFriend_ShowExistingInstance_7E8C3A42-9F1B-4D6A-A8E5-2C3D4E5F6A7B";

  // Finds an already-running DearFriend window (even if hidden in the tray)
  // and requests it to restore and come to the foreground.
  static void ActivateExistingInstance();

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
  void SetupWindowChannel();
  HICON EnsureTrayIconLoaded();
  bool AddOrUpdateTrayIcon();
  void RemoveTrayIcon();
  bool HideToTray();
  void RestoreFromTray();
  void ShowTrayContextMenu(HWND hwnd);
  void QuitApplication();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Custom desktop window control channel (drag, min/max/close, tray).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      preview_archive_channel_;
  bool last_maximized_ = false;

  // System tray state (default: minimize to tray on close).
  bool minimize_to_tray_on_close_ = true;
  bool allow_close_ = false;
  bool tray_icon_added_ = false;
  bool hidden_to_tray_ = false;
  bool restore_maximized_from_tray_ = false;
  UINT taskbar_created_msg_ = 0;
  UINT show_existing_instance_msg_ = 0;
  HWND tray_hwnd_ = nullptr;
  HICON tray_icon_ = nullptr;
  bool owns_tray_icon_ = false;
  std::wstring tray_tooltip_ = L"DearFriend";
  std::wstring tray_show_label_ = L"Show DearFriend";
  std::wstring tray_quit_label_ = L"Quit DearFriend";
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
