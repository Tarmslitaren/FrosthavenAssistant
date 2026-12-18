import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// Held while the game server runs; see MacOsHostingActivity in Dart.
  private var hostingActivity: NSObjectProtocol?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let hostingChannel = FlutterMethodChannel(
      name: "com.tarmslitaren.frosthaven_assistant/hosting_activity",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    hostingChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "start":
        if self.hostingActivity == nil {
          // userInitiated disables App Nap; idleSystemSleepDisabled keeps an
          // unattended laptop awake. Display sleep is still allowed.
          self.hostingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Hosting X-haven Assistant game server")
        }
        result(nil)
      case "stop":
        if let activity = self.hostingActivity {
          ProcessInfo.processInfo.endActivity(activity)
          self.hostingActivity = nil
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
