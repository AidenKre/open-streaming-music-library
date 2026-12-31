import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    FlutterMethodChannel(
      name: "aiden_music/app_version",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { call, result in
      guard call.method == "read" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(MainFlutterWindow.appVersion())
    }

    super.awakeFromNib()
  }

  /// A key the bundle lacks, or that is not text, is left out.
  private static func appVersion() -> [String: String] {
    var answer: [String: String] = [:]
    answer["version"] =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    answer["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    return answer
  }
}
