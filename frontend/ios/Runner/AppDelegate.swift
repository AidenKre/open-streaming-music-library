import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FlutterMethodChannel(
      name: "aiden_music/backup",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      guard call.method == "excludeFromBackup", let path = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(AppDelegate.excludeFromBackup(path))
    }
    FlutterMethodChannel(
      name: "aiden_music/screen",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      guard call.method == "keepScreenOn" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let on = call.arguments as? Bool else {
        result(FlutterError(code: "bad_argument", message: nil, details: nil))
        return
      }
      UIApplication.shared.isIdleTimerDisabled = on
      result(nil)
    }
    FlutterMethodChannel(
      name: "aiden_music/app_version",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      guard call.method == "read" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(AppDelegate.appVersion())
    }
  }

  /// A key the bundle lacks, or that is not text, is left out.
  private static func appVersion() -> [String: String] {
    var answer: [String: String] = [:]
    answer["version"] =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    answer["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    return answer
  }

  private static func excludeFromBackup(_ path: String) -> Bool {
    var url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let container = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
    guard url.path.hasPrefix(container.path + "/") else { return false }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try url.setResourceValues(values)
      return true
    } catch {
      return false
    }
  }
}
