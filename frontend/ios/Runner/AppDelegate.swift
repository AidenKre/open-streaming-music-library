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
    tellDeviceStorage(to: engineBridge.applicationRegistrar.messenger())
  }

  /// Answers how large the volume that holds a folder is.
  private func tellDeviceStorage(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "osml/device_storage", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "volumeBytes", let folder = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let values = try? URL(fileURLWithPath: folder, isDirectory: true)
        .resourceValues(forKeys: [.volumeTotalCapacityKey])
      result(values?.volumeTotalCapacity)
    }
  }
}
