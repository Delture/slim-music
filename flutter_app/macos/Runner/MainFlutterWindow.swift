import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private(set) var desktopIntegration: DesktopIntegration?
  private var onMaximizedChange: ((Bool) -> Void)?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    configureWindow()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()

    let integration = DesktopIntegration(window: self, flutterViewController: flutterViewController)
    self.desktopIntegration = integration
    self.onMaximizedChange = { [weak integration] maximized in
      integration?.handleWindowMaximized(maximized)
    }
    integration.start()
  }

  private func configureWindow() {
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    minSize = NSSize(width: 720, height: 500)

    var initialFrame = frame
    initialFrame.size = NSSize(width: 1120, height: 740)
    setFrame(initialFrame, display: false)
    center()
    delegate = self
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if (NSApp.delegate as? AppDelegate)?.isQuitting == true {
      return true
    }
    sender.orderOut(nil)
    return false
  }

  func windowDidResize(_ notification: Notification) {
    notifyMaximizedIfNeeded()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    notifyMaximizedIfNeeded()
  }

  private func notifyMaximizedIfNeeded() {
    guard !isMiniaturized else { return }
    onMaximizedChange?(isZoomed)
  }
}
