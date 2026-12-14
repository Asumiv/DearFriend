import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var appMainWindow: MainFlutterWindow? {
    if let win = self.mainFlutterWindow as? MainFlutterWindow {
      return win
    }
    return NSApp.windows.compactMap { $0 as? MainFlutterWindow }.first
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !(appMainWindow?.minimizeToTrayOnClose ?? false)
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      appMainWindow?.showFromTray()
    }
    return true
  }

  override func applicationShouldTerminate(
    _ sender: NSApplication
  ) -> NSApplication.TerminateReply {
    appMainWindow?.prepareForQuit()
    return .terminateNow
  }

  override func applicationWillTerminate(_ notification: Notification) {
    appMainWindow?.removeStatusItem()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
