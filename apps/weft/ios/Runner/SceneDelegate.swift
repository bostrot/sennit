import Flutter
import UIKit

/// The phone's window. Built here rather than from `Main.storyboard`, so the
/// Flutter view shows the one engine `WeftEngine` holds — which CarPlay or
/// Siri may have started before this scene ever connected.
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let windowScene = scene as? UIWindowScene {
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = WeftEngine.shared.viewController()
      self.window = window
      window.makeKeyAndVisible()
    }
    // After the window: Flutter finds the engine through its root view
    // controller and hands the scene's events to its plugins.
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    for activity in connectionOptions.userActivities {
      _ = WeftCallIntents.continueActivity(activity)
    }
  }

  /// A call from Recents, a contact card or Siri while Sennit is open.
  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if WeftCallIntents.continueActivity(userActivity) { return }
    super.scene(scene, continue: userActivity)
  }
}

/// The one Flutter engine, whoever needs it first.
///
/// Sennit used to get its engine from the storyboard's view controller, which
/// exists only once the phone's window scene connects. CarPlay connects a
/// scene of its own, often with the phone in a pocket and no window scene at
/// all, and a Siri intent launches the app in the background with no scene;
/// both need Dart for the conversations, the replies and the calls. So the
/// engine is made here, headless, by the first of the phone window, the
/// CarPlay scene and an intent, and the phone window shows it when it comes.
///
/// One engine, never two: two would be two Matrix clients on one database.
final class WeftEngine {
  static let shared = WeftEngine()

  private var engine: FlutterEngine?
  private weak var shownIn: FlutterViewController?

  /// Starts the engine and registers every plugin on it, once.
  @discardableResult
  func start() -> FlutterEngine {
    if !Thread.isMainThread {
      return DispatchQueue.main.sync { start() }
    }
    if let engine { return engine }
    let engine = FlutterEngine(name: "io.flutter", project: nil, allowHeadlessExecution: true)
    self.engine = engine
    engine.run()
    AppDelegate.registerPlugins(with: engine)
    (UIApplication.shared.delegate as? AppDelegate)?.replayLaunchToPlugins()
    return engine
  }

  /// The phone's Flutter view on the engine. A window scene that connects
  /// again after it was discarded gets the same controller back while it
  /// lives; an engine can drive only one.
  func viewController() -> FlutterViewController {
    if let shownIn { return shownIn }
    let controller = FlutterViewController(engine: start(), nibName: nil, bundle: nil)
    // The launch screen until the first frame. Flutter loads it by itself
    // only for a controller that makes its own engine; without it the screen
    // is blank in between.
    controller.loadDefaultSplashScreenView()
    shownIn = controller
    return controller
  }
}
