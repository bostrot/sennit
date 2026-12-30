import AuthenticationServices
import BackgroundTasks
import ContactsUI
import Flutter
import Intents
import MetricKit
import Network
import Photos
import UIKit
import flutter_local_notifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Reply and Mark read under a notification run without opening Sennit, in
    // an engine flutter_local_notifications starts for them. That engine needs
    // the plugins the headless Matrix stack uses; without this callback the
    // plugin starts it with none and the action dies before reaching Dart.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    // Before any plugin registers: see `NotificationRouter.swift`.
    WeftNotificationRouter.install()
    WeftNotificationCategories.install()
    // Crash and hang reports iOS collects for us, delivered about once a day
    // and kept on the device for "Send debug log". Nothing is sent.
    WeftDiagnostics.subscribe()
    // Before the Flutter engine: a call the notification extension hands
    // over wakes the app through PushKit, and the registry has to exist by
    // the time that push is delivered.
    WeftCallManager.shared.registerForVoipPushes()
    // Before the Flutter engine too: with Sennit as the default carrier
    // messaging app, an incoming text can launch the app in the background,
    // and TelephonyMessagingKit discards what nobody picks up in time.
    WeftSms.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Every plugin that wants to hear from the app passes here, which is the
  /// only place the notification plugins' own instances can be had.
  override func add(_ delegate: any FlutterApplicationLifeCycleDelegate) {
    super.add(delegate)
    WeftNotificationRouter.shared.attach(delegate)
  }

  /// APNs answered `registerForRemoteNotifications`: the token Sennit's
  /// gateway addresses this device by. Not passed on to `super`, which would
  /// hand it to firebase_messaging's iOS half — a Firebase app this build
  /// never configures, because iOS pushes go to APNs directly.
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    WeftApns.received(token: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("weft: APNs registration failed: \(error.localizedDescription)")
    WeftApns.failed()
  }

  /// SiriKit messaging, handled in-app. See `SiriIntents.swift`.
  override func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
    switch intent {
    case is INSendMessageIntent, is INSearchForMessagesIntent, is INSetMessageAttributeIntent:
      return WeftMessagesIntentHandler.shared
    default:
      return nil
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // The Share Extension's drain. Registered here rather than lazily because a
    // share staged before this launch is drained *on* this launch, and Dart asks
    // for it in the first post-frame callback.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftShareChannel") {
      WeftShareChannel.register(with: registrar)
    }
    // CallKit and PushKit. Registered on the launch path rather than when the
    // first call happens, and the reason is PushKit: the VoIP registry has to
    // exist before a push can be delivered to it, and the push that matters most
    // is the one that arrives while Weft is not running. Registering lazily would
    // mean the first incoming call after every launch is the one that is missed.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftCallManager") {
      WeftCallManager.register(with: registrar)
    }
    // The companion surfaces' container. Registered on the launch path like the
    // two above, and for a smaller version of the same reason: the first thing
    // the app does once the session is ready is write a snapshot, and a channel
    // registered lazily would answer that first write with
    // `MissingPluginException` — which the Dart side reads as "this platform
    // has no surfaces" and would not retry until the inbox next changed.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSnapshotChannel") {
      WeftSnapshotChannel.register(with: registrar)
    }
    // The watch. Registered here for a stronger version of the reason above and
    // one of its own: this one *activates the `WCSession`*, and a reply dictated
    // on a wrist can be what launches this process — so a session activated
    // lazily is a reply delivered to nobody. It also pushes whatever the
    // container already holds the moment the session comes up, which is what
    // stops a watch app opened before Weft from showing a sign-in prompt to
    // someone who is signed in.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftWatchChannel") {
      WeftWatchChannel.register(with: registrar)
    }
    // Long jobs the user started — a backup, a restore, uploads. Lazily would
    // do, but every other channel is here and this one costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftBackgroundWork") {
      WeftBackgroundWork.register(with: registrar)
    }
    // Siri. On the launch path because an intent is often what launched it.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSiriChannel") {
      WeftSiriChannel.register(with: registrar)
    }
    // Reading the text on a picture, for the AI features when the model
    // cannot see. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "WeftTextRecognition")
    {
      WeftTextRecognitionChannel.register(with: registrar)
    }
    // Making photos and videos smaller before they are sent. Costs nothing
    // until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftMediaShrink") {
      WeftMediaShrinkChannel.register(with: registrar)
    }
    // Apple Reminders for the to-do list. Asks nothing until its switch is on.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftReminders") {
      WeftRemindersChannel.register(with: registrar)
    }
    // What the notification service extension reads: the account, the room
    // directory and the room keys.
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "WeftNotificationShareChannel")
    {
      WeftNotificationShareChannel.register(with: registrar)
    }
    // The APNs token for Sennit's push gateway. On the launch path so a
    // token iOS reissues is passed on even before Dart asks for it.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftApns") {
      WeftApns.register(with: registrar)
    }
    // Sign-in in the person's own browser. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftBrowserAuth") {
      WeftBrowserAuth.register(with: registrar)
    }
    // The screen shield. On the launch path because Dart applies it with the
    // first frame, and a recording already running must cover that frame.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftPrivacy") {
      WeftPrivacy.register(with: registrar)
    }
    // The app icon picker. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftAppIcon") {
      WeftAppIcon.register(with: registrar)
    }
    // Saving a person to the address book. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSaveContact") {
      WeftSaveContact.register(with: registrar)
    }
    // Saving a received file to Files. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSaveFile") {
      WeftSaveFile.register(with: registrar)
    }
    // Keeping photos taken in Sennit. Asks for nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftPhotoLibrary") {
      WeftPhotoLibrary.register(with: registrar)
    }
    // Whether the network is metered, for "Prefetch media". Starts watching
    // the path now so the first question has an answer.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftNetwork") {
      WeftNetwork.register(with: registrar)
    }
    // "Send debug log": the device and the build. Costs nothing until used.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftDiagnostics") {
      WeftDiagnostics.register(with: registrar)
    }
    // The chat of a tapped push or text. On the launch path because a tap is
    // often what launched it.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftTaps") {
      WeftTaps.register(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSmsLinks") {
      WeftSmsLinks.register(with: registrar)
    }
    // The buttons on a push. On the launch path because a press is often what
    // launched it.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftPushActions") {
      WeftPushActions.shared.register(messenger: registrar.messenger())
    }
    // SMS, MMS and RCS on iOS 26 and later. Registered on every iOS so Dart
    // gets an answer ("not supported") instead of a missing plugin.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WeftSms") {
      WeftSms.register(with: registrar)
    }
  }
}

/// `com.bostrot.weft/diagnostics`, and MetricKit's crash reports.
///
/// MetricKit hands the app the crashes and hangs of earlier runs, at most
/// once a day. Each is summed up in a few lines (type, signal, reason, the
/// build and OS it happened on, and the first part of the call stack, which
/// holds addresses and library names only) and appended to
/// `Application Support/logs/apple-diagnostics.log`, which "Send debug log"
/// reads and scrubs. The file keeps its last 64 KB. Nothing leaves the phone
/// unless the user shares the log.
final class WeftDiagnostics: NSObject, MXMetricManagerSubscriber {
  private static let shared = WeftDiagnostics()
  private static let maxBytes = 64 * 1024
  private static let maxStackBytes = 4 * 1024

  static func subscribe() {
    MXMetricManager.shared.add(shared)
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/diagnostics", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "facts" else {
        result(FlutterMethodNotImplemented)
        return
      }
      var system = utsname()
      uname(&system)
      let model = withUnsafeBytes(of: &system.machine) { raw in
        String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
      }
      let device = UIDevice.current
      result([
        "model": model,
        "os": "\(device.systemName) \(device.systemVersion)",
        "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
        "exits": [String](),
      ])
    }
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    var text = ""
    let format = ISO8601DateFormatter()
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        let meta = crash.metaData
        var line = "\(format.string(from: payload.timeStampEnd)) CRASH"
        if let type = crash.exceptionType { line += " · exception type \(type)" }
        if let code = crash.exceptionCode { line += " · code \(code)" }
        if let signal = crash.signal { line += " · signal \(signal)" }
        if let reason = crash.terminationReason { line += " · \(reason.prefix(300))" }
        line += " · app \(meta.applicationBuildVersion) · \(meta.osVersion)"
        text += line + "\n"
        let stack = String(decoding: crash.callStackTree.jsonRepresentation(), as: UTF8.self)
        text += "  stack: \(stack.prefix(Self.maxStackBytes))\n"
      }
      for hang in payload.hangDiagnostics ?? [] {
        let seconds = hang.hangDuration.converted(to: .seconds).value
        text += "\(format.string(from: payload.timeStampEnd)) HANG \(String(format: "%.1f", seconds)) s"
          + " · app \(hang.metaData.applicationBuildVersion) · \(hang.metaData.osVersion)\n"
      }
    }
    guard !text.isEmpty else { return }
    Self.append(text)
  }

  private static func append(_ text: String) {
    do {
      let support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let folder = support.appendingPathComponent("logs", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent("apple-diagnostics.log")
      var data = (try? Data(contentsOf: file)) ?? Data()
      data.append(Data(text.utf8))
      if data.count > maxBytes { data = data.suffix(maxBytes) }
      try data.write(to: file, options: .atomic)
    } catch {
      NSLog("weft: diagnostics not kept: \(error.localizedDescription)")
    }
  }
}

/// `com.bostrot.weft/app_icon`: the iOS end of the app icon picker.
///
/// Each alternate is an `AppIcon-<Name>` set in Assets.xcassets, listed in
/// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`; nil is the primary icon.
/// iOS remembers the choice itself, so `current` asks it rather than a
/// setting of Sennit's own. iOS shows its own "You have changed the icon"
/// alert after a change; an app cannot suppress it.
enum WeftAppIcon {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/app_icon", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "current":
        result(wireName(UIApplication.shared.alternateIconName))
      case "set":
        guard UIApplication.shared.supportsAlternateIcons,
          let name = (call.arguments as? [String: Any])?["name"] as? String
        else {
          result(false)
          return
        }
        let icon = name == "default" ? nil : "AppIcon-\(name.prefix(1).uppercased())\(name.dropFirst())"
        guard icon != UIApplication.shared.alternateIconName else {
          result(true)
          return
        }
        UIApplication.shared.setAlternateIconName(icon) { error in
          DispatchQueue.main.async {
            if let error {
              result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
            } else {
              result(true)
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// "AppIcon-Dark" to "dark"; the primary icon is "default".
  private static func wireName(_ icon: String?) -> String {
    guard let icon, icon.hasPrefix("AppIcon-") else { return "default" }
    return icon.dropFirst("AppIcon-".count).lowercased()
  }
}

/// `com.bostrot.weft/save_contact`: a person's details into the address book.
///
/// Both ways are the system contact card, which writes to the address book
/// itself, so Sennit asks for no contacts access: `createNew` opens the card
/// for a new contact, filled in; `addToExisting` opens the card iOS shows for
/// an unknown sender, whose "Add to Existing Contact" lets the person pick the
/// contact to add the details to. Nothing is saved until they confirm there.
enum WeftSaveContact {
  /// Dismisses the card when it is done; held here because the controller
  /// keeps only a weak reference to it.
  private static let delegate = Delegate()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/save_contact", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      let draft = call.arguments as? [String: Any] ?? [:]
      let controller: CNContactViewController
      switch call.method {
      case "createNew":
        controller = CNContactViewController(forNewContact: contact(from: draft))
      case "addToExisting":
        controller = CNContactViewController(forUnknownContact: contact(from: draft))
        controller.contactStore = CNContactStore()
        controller.allowsActions = false
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .cancel, target: delegate, action: #selector(Delegate.close))
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      guard let presenter = topViewController() else {
        result(false)
        return
      }
      controller.delegate = delegate
      let navigation = UINavigationController(rootViewController: controller)
      delegate.navigation = navigation
      presenter.present(navigation, animated: true)
      result(true)
    }
  }

  private static func contact(from draft: [String: Any]) -> CNMutableContact {
    let contact = CNMutableContact()
    let name = (draft["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
    if let parts = PersonNameComponentsFormatter().personNameComponents(from: name),
      parts.givenName != nil || parts.familyName != nil
    {
      contact.givenName = parts.givenName ?? ""
      contact.middleName = parts.middleName ?? ""
      contact.familyName = parts.familyName ?? ""
    } else {
      contact.givenName = name
    }
    contact.phoneNumbers = (draft["phones"] as? [String] ?? []).map {
      CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
    }
    contact.emailAddresses = (draft["emails"] as? [String] ?? []).map {
      CNLabeledValue(label: CNLabelOther, value: $0 as NSString)
    }
    contact.socialProfiles = (draft["profiles"] as? [[String: Any]] ?? []).compactMap {
      guard let username = $0["username"] as? String else { return nil }
      let profile = CNSocialProfile(
        urlString: nil, username: username, userIdentifier: nil,
        service: $0["service"] as? String)
      return CNLabeledValue(label: nil, value: profile)
    }
    return contact
  }

  private static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }

  private final class Delegate: NSObject, CNContactViewControllerDelegate {
    weak var navigation: UINavigationController?

    func contactViewController(
      _ viewController: CNContactViewController, didCompleteWith contact: CNContact?
    ) {
      close()
    }

    @objc func close() {
      navigation?.dismiss(animated: true)
    }
  }
}

/// `com.bostrot.weft/save_file`: a received file out to Files.
///
/// `export` opens the system's "Save to Files" sheet on a copy of the file at
/// `path`, named as it should be saved, and answers the name it was saved
/// under, or nil when the person cancelled. `file_selector` has no save
/// dialog on iOS, which is why Save goes through here.
enum WeftSaveFile {
  /// Held here because the picker keeps only a weak reference to it.
  private static var pending: Delegate?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/save_file", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "export" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any] ?? [:]
      guard let path = arguments["path"] as? String else {
        result(FlutterError(code: "bad_arguments", message: nil, details: nil))
        return
      }
      guard let presenter = topViewController() else {
        result(FlutterError(code: "no_presenter", message: nil, details: nil))
        return
      }
      // A second Save before the first sheet closed: the first one's answer
      // is that nothing was saved.
      pending?.finish(nil)
      let picker = UIDocumentPickerViewController(
        forExporting: [URL(fileURLWithPath: path)], asCopy: true)
      let delegate = Delegate { answer in
        pending = nil
        result(answer)
      }
      pending = delegate
      picker.delegate = delegate
      presenter.present(picker, animated: true)
    }
  }

  private static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }

  private final class Delegate: NSObject, UIDocumentPickerDelegate {
    private var done: ((String?) -> Void)?

    init(done: @escaping (String?) -> Void) {
      self.done = done
    }

    func finish(_ answer: String?) {
      done?(answer)
      done = nil
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      finish(urls.first?.lastPathComponent)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finish(nil)
    }
  }
}

/// `com.bostrot.weft/photo_library`: photos taken in Sennit into Photos.
///
/// Add-only access throughout: it cannot read the library, and the system
/// asks a smaller question for it. The file goes in as the photo's resource,
/// so its bytes and metadata stay as the camera wrote them.
enum WeftPhotoLibrary {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/photo_library", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "isSupported":
        result(true)
      case "requestAccess":
        requestAccess { result($0) }
      case "addPhoto":
        let arguments = call.arguments as? [String: Any] ?? [:]
        guard let path = arguments["path"] as? String,
          let name = arguments["name"] as? String
        else {
          result(FlutterError(code: "bad_arguments", message: nil, details: nil))
          return
        }
        requestAccess { allowed in
          guard allowed else {
            result(FlutterError(code: "not_allowed", message: nil, details: nil))
            return
          }
          add(URL(fileURLWithPath: path), name: name) { code in
            result(code.map { FlutterError(code: $0, message: nil, details: nil) })
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Shows the system's question the first time and only answers after that.
  private static func requestAccess(_ done: @escaping (Bool) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      DispatchQueue.main.async { done(status == .authorized || status == .limited) }
    }
  }

  /// Answers nil once the photo is in, or an error code.
  private static func add(_ file: URL, name: String, done: @escaping (String?) -> Void) {
    PHPhotoLibrary.shared().performChanges {
      let options = PHAssetResourceCreationOptions()
      options.originalFilename = name
      PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
    } completionHandler: { added, error in
      let code = added ? nil : self.code(for: error)
      DispatchQueue.main.async { done(code) }
    }
  }

  private static func code(for error: Error?) -> String {
    if let error = error as? PHPhotosError {
      switch error.code {
      case .accessUserDenied, .accessRestricted: return "not_allowed"
      case .notEnoughSpace: return "no_space"
      default: break
      }
    }
    if let error = error as? CocoaError, error.code == .fileWriteOutOfSpace { return "no_space" }
    return "write_failed"
  }
}

/// `com.bostrot.weft/network`: whether the current network costs the user
/// per byte — cellular, a hotspot (`isExpensive`) or Low Data Mode
/// (`isConstrained`) — for the "Prefetch media" setting.
enum WeftNetwork {
  private static let monitor = NWPathMonitor()
  private static var started = false

  static func register(with registrar: FlutterPluginRegistrar) {
    if !started {
      started = true
      monitor.start(queue: DispatchQueue(label: "com.bostrot.weft.network"))
    }
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/network", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "isMetered":
        let path = monitor.currentPath
        result(path.status != .satisfied || path.isExpensive || path.isConstrained)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

/// `com.bostrot.weft/privacy`: the iOS end of the screen shield.
///
/// iOS gives an app no way to keep itself out of a screen recording, a
/// mirrored display or a screenshot — only to know that the screen is being
/// captured. So `setScreenShield` starts or stops watching, and answers
/// whether capture is running now; `captureChanged` tells Dart when that
/// changes, and Dart covers the app for as long as it lasts.
enum WeftPrivacy {
  private static var channel: FlutterMethodChannel?
  private static var observer: NSObjectProtocol?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/privacy", binaryMessenger: registrar.messenger())
    self.channel = channel
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "setScreenShield":
        let on = (call.arguments as? [String: Any])?["on"] as? Bool ?? false
        watch(on)
        result(on && isCaptured)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static var isCaptured: Bool {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.screen }
      .contains { $0.isCaptured }
  }

  private static func watch(_ on: Bool) {
    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    guard on else { return }
    observer = NotificationCenter.default.addObserver(
      forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main
    ) { _ in
      channel?.invokeMethod("captureChanged", arguments: isCaptured)
    }
  }
}

/// `com.bostrot.weft/apns`: the iOS end of `ApnsPushTransport`.
///
/// `token` registers with APNs and answers with the hex token, or nil when
/// iOS has not answered within ten seconds; a token that arrives or changes
/// later is sent as `tokenChanged`. `environment` reads `aps-environment`
/// from the embedded profile, so a development build registers under the
/// gateway's sandbox app id. An App Store install has no embedded profile
/// and is production.
enum WeftApns {
  private static var channel: FlutterMethodChannel?
  private static var token: String?
  private static var waiting: [FlutterResult] = []

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/apns", binaryMessenger: registrar.messenger())
    self.channel = channel
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "environment":
        result(environment())
      case "token":
        if let token {
          result(token)
          return
        }
        waiting.append(result)
        UIApplication.shared.registerForRemoteNotifications()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { answer(nil) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func received(token data: Data) {
    let hex = data.map { String(format: "%02x", $0) }.joined()
    let changed = hex != token
    token = hex
    answer(hex)
    if changed { channel?.invokeMethod("tokenChanged", arguments: hex) }
  }

  static func failed() { answer(nil) }

  private static func answer(_ value: String?) {
    let pending = waiting
    waiting = []
    pending.forEach { $0(value) }
  }

  private static func environment() -> String {
    guard
      let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: url),
      let text = String(data: data, encoding: .isoLatin1),
      let key = text.range(of: "<key>aps-environment</key>"),
      let open = text.range(of: "<string>", range: key.upperBound..<text.endIndex),
      let close = text.range(of: "</string>", range: open.upperBound..<text.endIndex)
    else { return "production" }
    return String(text[open.upperBound..<close.lowerBound])
  }
}

/// `com.bostrot.weft/background_work`: the iOS end of `IosBackgroundWorkHost`.
///
/// `begin` asks for the background time iOS grants a task in progress, so a
/// backup or an upload started just before the user switched away finishes
/// instead of freezing mid-file; `end` hands it back. When iOS runs out of
/// patience first, the expiration handler ends the task itself — an assertion
/// held past its expiry gets the whole app killed.
///
/// From iOS 26 it asks for a continued processing task as well. That one goes
/// on for as long as it gets further, and the system shows it, with a button
/// to stop it. Where it is refused (a full queue, the simulator) the half
/// minute above is what is left.
enum WeftBackgroundWork {
  private static var task: UIBackgroundTaskIdentifier = .invalid
  private static var channel: FlutterMethodChannel?
  private static var current: (title: String, detail: String, percent: Int?)?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/background_work", binaryMessenger: registrar.messenger())
    self.channel = channel
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "begin", "update":
        current = (
          args?["title"] as? String ?? "Sennit",
          args?["detail"] as? String ?? "",
          args?["percent"] as? Int
        )
        if call.method == "begin" { begin() }
        #if compiler(>=6.2)
          if #available(iOS 26.0, *) {
            if call.method == "begin" { WeftContinuedWork.shared.begin(current!) }
            WeftContinuedWork.shared.update(current!)
          }
        #endif
        result(nil)
      case "end":
        current = nil
        #if compiler(>=6.2)
          if #available(iOS 26.0, *) { WeftContinuedWork.shared.end() }
        #endif
        end()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func begin() {
    guard task == .invalid else { return }
    task = UIApplication.shared.beginBackgroundTask(withName: "sennit.long-task") {
      end()
      #if compiler(>=6.2)
        if #available(iOS 26.0, *), WeftContinuedWork.shared.isRunning { return }
      #endif
      expired()
    }
  }

  private static func end() {
    guard task != .invalid else { return }
    UIApplication.shared.endBackgroundTask(task)
    task = .invalid
  }

  /// Nothing keeps the app running any more: Dart says so, and asks again
  /// when the app is back.
  static func expired() {
    guard current != nil else { return }
    current = nil
    channel?.invokeMethod("expired", arguments: nil)
  }
}

#if compiler(>=6.2)
  /// One continued processing task for whatever runs.
  @available(iOS 26.0, *)
  final class WeftContinuedWork {
    static let shared = WeftContinuedWork()

    private var running: BGContinuedProcessingTask?
    private var submitted: String?
    private var latest: (title: String, detail: String, percent: Int?)?

    var isRunning: Bool { running != nil }

    func begin(_ status: (title: String, detail: String, percent: Int?)) {
      guard submitted == nil, let bundle = Bundle.main.bundleIdentifier else { return }
      latest = status
      let identifier = "\(bundle).longtask.\(UUID().uuidString)"
      let known = BGTaskScheduler.shared.register(
        forTaskWithIdentifier: identifier, using: .main
      ) { [weak self] task in
        guard let task = task as? BGContinuedProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        self?.started(task, identifier: identifier)
      }
      guard known else { return }
      let request = BGContinuedProcessingTaskRequest(
        identifier: identifier, title: status.title, subtitle: status.detail)
      // Now or not at all: a turn that comes once the task is over helps
      // nobody.
      request.strategy = .fail
      do {
        try BGTaskScheduler.shared.submit(request)
        submitted = identifier
      } catch {
        NSLog("weft: no continued processing: \((error as NSError).code)")
      }
    }

    private func started(_ task: BGContinuedProcessingTask, identifier: String) {
      // Over before it began.
      guard submitted == identifier, let latest else {
        task.setTaskCompleted(success: true)
        return
      }
      running = task
      task.progress.totalUnitCount = 100
      task.expirationHandler = { [weak self] in
        DispatchQueue.main.async {
          guard let self, self.running === task else { return }
          self.running = nil
          self.submitted = nil
          task.setTaskCompleted(success: false)
          WeftBackgroundWork.expired()
        }
      }
      update(latest)
    }

    func update(_ status: (title: String, detail: String, percent: Int?)) {
      latest = status
      guard let running else { return }
      running.progress.completedUnitCount = Int64(status.percent ?? 0)
      running.updateTitle(status.title, subtitle: status.detail)
    }

    func end() {
      latest = nil
      submitted = nil
      running?.setTaskCompleted(success: true)
      running = nil
    }
  }
#endif

/// `com.bostrot.weft/browser_auth`: a web sign-in in Safari's own sheet, and
/// the address it finishes on. The iOS end of `BrowserAuth.kt`.
///
/// `ASWebAuthenticationSession` watches for the callback scheme itself and
/// hands the address to this session alone — the official Mattermost app's
/// `mmauth://` registration is never consulted. It shares Safari's cookies,
/// so a company SSO the person is already signed in to does not ask again.
final class WeftBrowserAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  private static let shared = WeftBrowserAuth()

  private var session: ASWebAuthenticationSession?
  private var pending: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/browser_auth", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "authenticate":
        let args = call.arguments as? [String: Any]
        guard let raw = args?["url"] as? String, let url = URL(string: raw),
          let scheme = args?["callbackScheme"] as? String
        else {
          result(FlutterError(code: "bad_args", message: "url and callbackScheme are required", details: nil))
          return
        }
        shared.authenticate(url: url, scheme: scheme, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func authenticate(url: URL, scheme: String, result: @escaping FlutterResult) {
    // A second tap while the first sheet is up abandons the first.
    session?.cancel()
    finish(nil)
    pending = result
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
      [weak self] callback, error in
      DispatchQueue.main.async {
        guard let self else { return }
        self.session = nil
        if let callback {
          self.finish(callback.absoluteString)
        } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
          self.finish(nil)
        } else {
          let pending = self.pending
          self.pending = nil
          pending?(FlutterError(code: "failed", message: error?.localizedDescription, details: nil))
        }
      }
    }
    session.presentationContextProvider = self
    self.session = session
    if !session.start() {
      self.session = nil
      let pending = self.pending
      self.pending = nil
      pending?(FlutterError(code: "no_browser", message: "The sign-in sheet could not open", details: nil))
    }
  }

  private func finish(_ url: String?) {
    let pending = self.pending
    self.pending = nil
    pending?(url)
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first { $0.isKeyWindow } ?? ASPresentationAnchor()
  }
}
