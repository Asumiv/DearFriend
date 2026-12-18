import Cocoa
import FlutterMacOS
import UserNotifications

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private static let frameAutosaveName: NSWindow.FrameAutosaveName =
      "DearFriendMainWindow"

  private(set) var minimizeToTrayOnClose: Bool = true
  private var isQuitting: Bool = false
  private var statusItem: NSStatusItem?
  private var trayShowLabel: String = "Show DearFriend"
  private var trayQuitLabel: String = "Quit DearFriend"
  private var trayTooltip: String = "DearFriend"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let defaultSize = NSSize(width: 1160, height: 760)
    self.contentViewController = flutterViewController
    self.minSize = NSSize(width: 780, height: 560)
    self.delegate = self

    // Blend native title bar seamlessly into the app's custom masthead.
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)

    if !self.setFrameUsingName(MainFlutterWindow.frameAutosaveName) {
      self.setContentSize(defaultSize)
      self.center()
    }
    self.setFrameAutosaveName(MainFlutterWindow.frameAutosaveName)

    let windowChannel = FlutterMethodChannel(
      name: "dear_friend/window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    windowChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "startDrag":
        if let event = self.currentEvent {
          self.performDrag(with: event)
        }
        result(nil)
      case "minimize":
        self.miniaturize(nil)
        result(nil)
      case "toggleMaximize":
        self.zoom(nil)
        result(self.isZoomed)
      case "isMaximized":
        result(self.isZoomed)
      case "close":
        self.performClose(nil)
        result(nil)
      case "configureTray":
        if let args = call.arguments as? [String: Any] {
          if let enabled = args["minimizeToTrayOnClose"] as? Bool {
            self.minimizeToTrayOnClose = enabled
          }
          if let show = args["showLabel"] as? String, !show.isEmpty {
            self.trayShowLabel = show
          }
          if let quit = args["quitLabel"] as? String, !quit.isEmpty {
            self.trayQuitLabel = quit
          }
          if let tip = args["tooltip"] as? String, !tip.isEmpty {
            self.trayTooltip = tip
          }
        }
        self.syncStatusItem()
        result(nil)
      case "readClipboardImages":
        result(self.readClipboardImages())
      case "writeClipboardImage":
        if let data = call.arguments as? FlutterStandardTypedData {
          result(self.writeClipboardImage(data.data))
        } else {
          result(false)
        }
      case "showNotification":
        if let args = call.arguments as? [String: Any],
           let title = args["title"] as? String,
           let body = args["body"] as? String,
           !body.isEmpty {
          self.showDesktopNotification(title: title, body: body)
        }
        result(nil)
      case "quit":
        self.prepareForQuit()
        NSApp.terminate(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    self.syncStatusItem()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if !isQuitting && minimizeToTrayOnClose {
      ensureStatusItem()
      orderOut(nil)
      return false
    }
    removeStatusItem()
    return true
  }

  @objc func showFromTray() {
    if isMiniaturized {
      deminiaturize(nil)
    }
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if !minimizeToTrayOnClose {
      removeStatusItem()
    }
  }

  @objc private func quitFromTray() {
    prepareForQuit()
    NSApp.terminate(nil)
  }

  func prepareForQuit() {
    isQuitting = true
    removeStatusItem()
  }

  private func syncStatusItem() {
    if minimizeToTrayOnClose || !isVisible {
      ensureStatusItem()
    } else {
      removeStatusItem()
    }
  }

  private func ensureStatusItem() {
    let item = statusItem ?? NSStatusBar.system.statusItem(
      withLength: NSStatusItem.squareLength
    )
    statusItem = item
    if let button = item.button {
      if let icon = NSImage(named: NSImage.applicationIconName)?.copy() as? NSImage {
        icon.size = NSSize(width: 18, height: 18)
        icon.isTemplate = false
        button.image = icon
      } else {
        button.title = "DF"
      }
      button.toolTip = trayTooltip
    }

    let menu = NSMenu()
    let showItem = NSMenuItem(
      title: trayShowLabel,
      action: #selector(showFromTray),
      keyEquivalent: ""
    )
    showItem.target = self
    menu.addItem(showItem)
    menu.addItem(NSMenuItem.separator())
    let quitItem = NSMenuItem(
      title: trayQuitLabel,
      action: #selector(quitFromTray),
      keyEquivalent: "q"
    )
    quitItem.target = self
    menu.addItem(quitItem)
    item.menu = menu
  }

  func removeStatusItem() {
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  private func showDesktopNotification(title: String, body: String) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      guard granted else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      let request = UNNotificationRequest(
        identifier: UUID().uuidString,
        content: content,
        trigger: nil
      )
      center.add(request, withCompletionHandler: nil)
    }
  }


  private func writeClipboardImage(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= 64 * 1024 * 1024,
          let bitmap = NSBitmapImageRep(data: data),
          bitmap.pixelsWide <= 4096, bitmap.pixelsHigh <= 4096 else {
      return false
    }
    let item = NSPasteboardItem()
    guard item.setData(data, forType: .png) else { return false }
    if let tiff = bitmap.representation(using: .tiff, properties: [:]) {
      _ = item.setData(tiff, forType: .tiff)
    }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    return pasteboard.writeObjects([item])
  }

  private func readClipboardImages() -> [[String: Any]] {
    let pasteboard = NSPasteboard.general
    let maxBytes = 15 * 1024 * 1024
    let maxImages = 4
    let allowedExts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
    var results: [[String: Any]] = []

    // 1. Copied image files from Finder.
    if let urls = pasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] {
      for url in urls where results.count < maxImages {
        let ext = url.pathExtension.lowercased()
        guard allowedExts.contains(ext) else { continue }
        if let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= maxBytes {
          results.append([
            "bytes": FlutterStandardTypedData(bytes: data),
            "fileName": url.lastPathComponent,
          ])
        }
      }
    }

    // 2. Raw PNG on pasteboard.
    if results.isEmpty, let pngData = pasteboard.data(forType: .png),
       !pngData.isEmpty, pngData.count <= maxBytes {
      results.append([
        "bytes": FlutterStandardTypedData(bytes: pngData),
        "fileName": "clipboard.png",
      ])
    }

    // 3. TIFF image on pasteboard (macOS screenshots / Preview) -> convert to PNG.
    if results.isEmpty, let tiffData = pasteboard.data(forType: .tiff),
       let rep = NSBitmapImageRep(data: tiffData),
       let pngData = rep.representation(using: .png, properties: [:]),
       !pngData.isEmpty, pngData.count <= maxBytes {
      results.append([
        "bytes": FlutterStandardTypedData(bytes: pngData),
        "fileName": "screenshot.png",
      ])
    }

    return results
  }
}
