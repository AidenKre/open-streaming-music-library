import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    tellReduceMotion(to: flutterViewController.engine.binaryMessenger)
    tellDeviceStorage(to: flutterViewController.engine.binaryMessenger)
    showFiles(for: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  /// Flutter does not pass on the "Reduce motion" setting of macOS, so Dart
  /// asks for it here and is told of each change.
  private func tellReduceMotion(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "osml/reduce_motion", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "reducesMotion" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { _ in
      channel.invokeMethod(
        "changed", arguments: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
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

  /// Dart asks for files to be shown in Finder here: the sandbox lets the app
  /// ask Finder, not start a program that does.
  private func showFiles(for messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "osml/file_location", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard let path = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "markFile":
        result(NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: ""))
      case "openFolder":
        result(NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
