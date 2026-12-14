import Cocoa
import Darwin
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private static let activateInstanceNotification = Notification.Name(
    "com.dearfriend.DearFriend.activateExistingInstance"
  )

  private var instanceLockFd: Int32 = -1
  private var activationObserver: NSObjectProtocol?

  private var appMainWindow: MainFlutterWindow? {
    if let win = self.mainFlutterWindow as? MainFlutterWindow {
      return win
    }
    return NSApp.windows.compactMap { $0 as? MainFlutterWindow }.first
  }

  override func applicationWillFinishLaunching(_ notification: Notification) {
    if !acquireSingleInstanceLock() {
      activateExistingInstance()
      appMainWindow?.prepareForQuit()
      NSApp.terminate(nil)
      return
    }

    if let bundleId = Bundle.main.bundleIdentifier {
      activationObserver = DistributedNotificationCenter.default().addObserver(
        forName: AppDelegate.activateInstanceNotification,
        object: bundleId,
        queue: .main
      ) { [weak self] _ in
        self?.appMainWindow?.showFromTray()
      }
    }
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
    if let observer = activationObserver {
      DistributedNotificationCenter.default().removeObserver(observer)
      activationObserver = nil
    }
    appMainWindow?.removeStatusItem()
    releaseSingleInstanceLock()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  private func acquireSingleInstanceLock() -> Bool {
    guard let cachesDir = FileManager.default.urls(
      for: .cachesDirectory,
      in: .userDomainMask
    ).first else {
      return !hasOtherRunningInstance()
    }
    try? FileManager.default.createDirectory(
      at: cachesDir,
      withIntermediateDirectories: true
    )
    let lockPath = cachesDir.appendingPathComponent("dearfriend.instance.lock").path
    let fd = open(lockPath, O_CREAT | O_RDWR, CInt(0o600))
    if fd < 0 {
      return !hasOtherRunningInstance()
    }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      close(fd)
      return false
    }
    instanceLockFd = fd
    return true
  }

  private func releaseSingleInstanceLock() {
    if instanceLockFd >= 0 {
      flock(instanceLockFd, LOCK_UN)
      close(instanceLockFd)
      instanceLockFd = -1
    }
  }

  private func hasOtherRunningInstance() -> Bool {
    guard let bundleId = Bundle.main.bundleIdentifier else {
      return false
    }
    let currentPid = ProcessInfo.processInfo.processIdentifier
    return NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
      .contains { !$0.isTerminated && $0.processIdentifier != currentPid }
  }

  private func activateExistingInstance() {
    guard let bundleId = Bundle.main.bundleIdentifier else {
      return
    }
    DistributedNotificationCenter.default().postNotificationName(
      AppDelegate.activateInstanceNotification,
      object: bundleId,
      userInfo: nil,
      deliverImmediately: true
    )
    let currentPid = ProcessInfo.processInfo.processIdentifier
    if let existing = NSRunningApplication.runningApplications(
      withBundleIdentifier: bundleId
    ).first(where: { !$0.isTerminated && $0.processIdentifier != currentPid }) {
      existing.activate(options: [.activateIgnoringOtherApps])
    }
  }
}
