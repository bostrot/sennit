import Cocoa
import FlutterMacOS
import desktop_multi_window
import file_selector_macos
import pdfium_flutter
import video_player_avfoundation
import window_manager

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // A media window — a photo, video or PDF opened beside the chat — is a
    // second engine, and gets only the plugins its viewer uses. Not
    // `RegisterGeneratedPlugins`: notifications, push and the rest would each
    // claim a process-wide delegate a second time, from a window that has no
    // use for any of them.
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      VideoPlayerPlugin.register(with: controller.registrar(forPlugin: "VideoPlayerPlugin"))
      FileSelectorPlugin.register(with: controller.registrar(forPlugin: "FileSelectorPlugin"))
      PDFiumFlutterPlugin.register(with: controller.registrar(forPlugin: "PDFiumFlutterPlugin"))
      WindowManagerPlugin.register(with: controller.registrar(forPlugin: "WindowManagerPlugin"))
    }

    // The companion surfaces' container, on the same `com.bostrot.weft/snapshot`
    // channel iOS and Android answer. macOS has WidgetKit — a Weft widget in
    // Notification Center reads exactly the payload an iPhone's does — and the
    // channel code is literally the same file, a member of both `Runner`
    // targets. Until the macOS App Group is provisioned as
    // `<TeamID>.group.com.bostrot.weft` the container resolves to nil and every
    // write is answered as refused, which the writer treats as "try again",
    // not as an error. See docs/decisions/adr-002-ios-signing-handoff.md.
    //
    // No `if let` here, unlike `AppDelegate.swift` on iOS: macOS declares
    // `registrarForPlugin:` as `nonnull` and iOS as `nullable`, so the same
    // spelling is a compile error on one of the two platforms whichever one you
    // pick.
    WeftSnapshotChannel.register(
      with: flutterViewController.registrar(forPlugin: "WeftSnapshotChannel"))

    // Reading a picture off the pasteboard, which Flutter's own clipboard API
    // cannot do — it takes a format and accepts only `text/plain`. On a
    // desktop, pasting a screenshot into a chat is the ordinary way to send
    // one.
    WeftClipboardChannel.register(
      with: flutterViewController.registrar(forPlugin: "WeftClipboardChannel"))

    // Reading the text on a picture, for the AI features when the model
    // cannot see.
    WeftTextRecognitionChannel.register(
      with: flutterViewController.registrar(forPlugin: "WeftTextRecognition"))
    // Making photos and videos smaller before they are sent.
    WeftMediaShrinkChannel.register(
      with: flutterViewController.registrar(forPlugin: "WeftMediaShrink"))

    // Apple Reminders for the to-do list. Asks nothing until its switch is on.
    WeftRemindersChannel.register(
      with: flutterViewController.registrar(forPlugin: "WeftReminders"))

    // The screen shield: whether this window may be captured at all.
    registerPrivacyChannel(
      with: flutterViewController.registrar(forPlugin: "WeftPrivacy"))

    // The app icon picker: the Dock icon, put back on every launch.
    registerAppIconChannel(
      with: flutterViewController.registrar(forPlugin: "WeftAppIcon"))

    configureWindowChrome(around: flutterViewController)

    super.awakeFromNib()
  }

  /// Takes the media windows with it. They were opened to sit beside the
  /// chat, and with them still open the app would not quit on this window's
  /// close the way it does without them.
  override func close() {
    for window in NSApp.windows
    where window !== self && window.contentViewController is FlutterViewController {
      window.close()
    }
    super.close()
  }

  /// `com.bostrot.weft/privacy`: the macOS end of the screen shield.
  ///
  /// `.none` leaves the window out of screenshots, screen recordings, screen
  /// sharing and whatever else captures through the window server — the
  /// screen-reading assistants included. Every window, the media windows
  /// opened beside a chat as well, which is why each one is caught again as
  /// it comes on screen. Newer capture through ScreenCaptureKit may not
  /// honour it on every macOS release; it is the only switch a Mac app has.
  private func registerPrivacyChannel(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/privacy", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "setScreenShield":
        let on = (call.arguments as? [String: Any])?["on"] as? Bool ?? false
        self?.shieldWindows(on)
        result(false)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private var shieldObserver: NSObjectProtocol?

  /// `com.bostrot.weft/app_icon`: the macOS end of the app icon picker.
  ///
  /// A Mac app can change only its Dock icon, and only while it runs:
  /// Finder, Launchpad and the Dock of a closed Sennit keep the bundle's icon.
  /// So the choice is kept here and applied again on every launch, from the
  /// same picture the picker shows (`assets/brand/app_icons`).
  private func registerAppIconChannel(with registrar: FlutterPluginRegistrar) {
    let key = "weft.appIcon"
    let defaults = UserDefaults.standard
    let apply = { (name: String) in
      NSApp.applicationIconImage = name == "default" ? nil : MainFlutterWindow.appIconImage(name)
    }
    apply(defaults.string(forKey: key) ?? "default")
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/app_icon", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "current":
        result(defaults.string(forKey: key) ?? "default")
      case "set":
        guard let name = (call.arguments as? [String: Any])?["name"] as? String,
          name == "default" || MainFlutterWindow.appIconImage(name) != nil
        else {
          result(false)
          return
        }
        defaults.set(name, forKey: key)
        apply(name)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// The picker's picture of icon [name], out of the Flutter assets in
  /// App.framework.
  private static func appIconImage(_ name: String) -> NSImage? {
    guard
      let frameworks = Bundle.main.privateFrameworksURL,
      let app = Bundle(url: frameworks.appendingPathComponent("App.framework")),
      let resources = app.resourceURL
    else { return nil }
    let file = resources.appendingPathComponent(
      "flutter_assets/assets/brand/app_icons/\(name).png")
    return NSImage(contentsOf: file)
  }

  private func shieldWindows(_ on: Bool) {
    for window in NSApp.windows {
      window.sharingType = on ? .none : .readOnly
    }
    if let observer = shieldObserver {
      NotificationCenter.default.removeObserver(observer)
      shieldObserver = nil
    }
    guard on else { return }
    // A window coming on screen changes its occlusion state, so this is the
    // first moment a media window opened later can be told.
    shieldObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
    ) { note in
      (note.object as? NSWindow)?.sharingType = .none
    }
  }

  /// Turns the stock Flutter window into a Mac window.
  ///
  /// Three things, and the app looks wrong without any one of them:
  ///
  ///  * **Full-size content.** The title bar stops being a bar and becomes the
  ///    top of the window, so the sidebar runs to the very top and the traffic
  ///    lights float over it. Sennit's toolbar reserves
  ///    `MacMetrics.trafficLightInset` for them.
  ///  * **Vibrancy behind everything.** An `NSVisualEffectView` under a
  ///    transparent Flutter view is the only way to get the real material —
  ///    the desktop, blurred and saturated by the compositor. A `BackdropFilter`
  ///    in Dart can only blur what Flutter itself has drawn, so a sidebar built
  ///    that way is glass over a wall. Sennit's sidebar is deliberately drawn
  ///    with a translucent tint and no opaque fill, which is what lets this
  ///    show through; every other pane paints itself opaque.
  ///  * **Drag by the background.** With no title bar there is nothing left to
  ///    drag the window by, and the sidebar's empty space is what a Mac user
  ///    reaches for.
  private func configureWindowChrome(around controller: FlutterViewController) {
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    // Tahoe draws no line under the toolbar; the app's own scroll-edge effect
    // is what marks the boundary, and only once something has scrolled under it.
    titlebarSeparatorStyle = .none
    isMovableByWindowBackground = true

    // Below this the three panes stop being usable rather than merely cramped:
    // 180 of sidebar, 240 of list and 300 of thread is the narrowest the layout
    // is designed for, and the height is two toolbars plus a readable list.
    minSize = NSSize(width: 720, height: 480)
    setFrameAutosaveName("BraidMainWindow")

    guard let contentView = contentView else { return }

    let vibrancy = NSVisualEffectView(frame: contentView.bounds)
    vibrancy.autoresizingMask = [.width, .height]
    // `.sidebar` rather than `.windowBackground`: it is the material the system
    // gives a source list, and it is what makes the wallpaper's colour reach
    // the window instead of a flat grey.
    vibrancy.material = .sidebar
    vibrancy.blendingMode = .behindWindow
    // Dims with the window, as every native sidebar does — a background app
    // whose sidebar still glows reads as a window that has not noticed it lost
    // focus.
    vibrancy.state = .followsWindowActiveState

    contentView.addSubview(vibrancy, positioned: .below, relativeTo: nil)

    // Without this the Flutter view paints an opaque background over the
    // material and none of the above is visible.
    controller.backgroundColor = .clear
  }
}
