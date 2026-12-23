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
}
