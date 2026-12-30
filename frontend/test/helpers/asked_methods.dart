import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The methods that [ask] calls on [channel], by the name of the channel. Each
/// call gets [answer].
Future<Map<String, Set<String>>> askedOf(
  MethodChannel channel,
  Future<Object?> Function() ask, {
  Object? answer,
}) async {
  final asked = <String>{};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    asked.add(call.method);
    return answer;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await ask();
  return {channel.name: asked};
}
