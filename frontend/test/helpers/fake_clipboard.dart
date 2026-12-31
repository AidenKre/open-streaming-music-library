import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The clipboard of the system while a test runs. It holds [text], or nothing
/// for null.
class FakeClipboard {
  FakeClipboard(WidgetTester tester, {this.text}) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, _answer);
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  String? text;

  Future<Object?> _answer(MethodCall call) async {
    switch (call.method) {
      case 'Clipboard.hasStrings':
        return {'value': text != null};
      case 'Clipboard.getData':
        return text == null ? null : {'text': text};
      case 'Clipboard.setData':
        text = (call.arguments as Map)['text'] as String?;
    }
    return null;
  }
}
