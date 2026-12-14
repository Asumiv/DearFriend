import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private static let frameAutosaveName: NSWindow.FrameAutosaveName =
      "DearFriendMainWindow"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let defaultSize = NSSize(width: 1160, height: 760)
    self.contentViewController = flutterViewController
    self.minSize = NSSize(width: 780, height: 560)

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
        self.close()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
