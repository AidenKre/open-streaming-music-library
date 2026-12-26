import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_service_bridge.dart';

void main() {
  _connectedTest();
  _newerSessionTest();
}

class _Heard implements MediaCommands {
  final calls = <String>[];

  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> skipToNext() async => calls.add('next');
  @override
  Future<void> skipToPrevious() async => calls.add('previous');
  @override
  Future<void> seek(Duration position) async =>
      calls.add('seek ${position.inSeconds}');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> click(MediaButton button) async =>
      calls.add('click ${button.name}');
}

Future<void> _pressEach(AudioServiceBridge bridge) async {
  await bridge.play();
  await bridge.pause();
  await bridge.skipToNext();
  await bridge.skipToPrevious();
  await bridge.seek(const Duration(seconds: 5));
  await bridge.stop();
  await bridge.click(MediaButton.previous);
}

void _connectedTest() {
  test('each command is heard once while connected, and not before or '
      'after', () async {
    final bridge = AudioServiceBridge();
    final heard = _Heard();
    await _pressEach(bridge);
    expect(heard.calls, isEmpty);

    bridge.connect(heard);
    await _pressEach(bridge);
    const each = [
      'play',
      'pause',
      'next',
      'previous',
      'seek 5',
      'stop',
      'click previous',
    ];
    expect(heard.calls, each);

    bridge.disconnect(heard);
    await _pressEach(bridge);
    expect(heard.calls, each);
  });
}

void _newerSessionTest() {
  test('an older session that ends leaves the newer one connected', () async {
    final bridge = AudioServiceBridge();
    final (older, newer) = (_Heard(), _Heard());
    bridge.connect(older);
    bridge.connect(newer);
    bridge.disconnect(older);
    await bridge.play();
    expect(older.calls, isEmpty);
    expect(newer.calls, ['play']);
  });
}
