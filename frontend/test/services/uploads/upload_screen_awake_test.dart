import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_screen_awake.dart';

import '../../helpers/fake_uploads_api.dart';
import 'controlled_transfer_fixture.dart';

/// What the app asked the screen setting to be, in order.
final _asked = <bool>[];

void _answer(Future<Object?> Function(bool on) reply) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(screenChannel, (call) {
          expect(call.method, 'keepScreenOn');
          final on = call.arguments as bool;
          _asked.add(on);
          return reply(on);
        });

void _noNativeSide() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .setMockMethodCallHandler(screenChannel, null);

/// The upload state: the files being sent, by item.
class _Uploads implements UploadManager {
  final sending = ValueNotifier<Map<String, int>>(const {});
  int reads = 0;

  @override
  ValueListenable<Map<String, int>> get progress {
    reads++;
    return sending;
  }

  @override
  void request(String reason, {bool bypassBackoff = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gate implements ServerBindingGate {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ImportSync implements UploadImportSync {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _scope(_Uploads uploads) => ProviderContainer(
  overrides: [
    uploadManagerProvider.overrideWithValue(uploads),
    serverBindingGateProvider.overrideWithValue(_Gate()),
    uploadImportSyncProvider.overrideWithValue(_ImportSync()),
  ],
);

/// Completes once [manager] lists exactly [count] files being sent.
Future<void> _sending(UploadManager manager, int count) {
  if (manager.progress.value.length == count) return Future.value();
  final reached = Completer<void>();
  void check() {
    if (manager.progress.value.length != count) return;
    manager.progress.removeListener(check);
    reached.complete();
  }

  manager.progress.addListener(check);
  return reached.future;
}

/// A real manager with the screen watched, after it has put [count] files on
/// the wire and each has reported its first bytes.
Future<(ControlledTransfer, List<FakePut>)> _twoSlots(int count) async {
  final t = await ControlledTransfer.create(
    slots: 2,
    allocated: [for (var i = 0; i < count; i++) 'i-$i'],
  );
  addTearDown(t.dispose);
  final awake = UploadScreenAwake(t.manager.progress);
  addTearDown(awake.dispose);
  final puts = <FakePut>[];
  final all = Completer<void>();
  t.listenPuts((put) {
    puts.add(put);
    if (puts.length == count) all.complete();
  });
  t.manager.start();
  await all.future;
  for (final put in puts) {
    put.onProgress!(1);
  }
  return (t, puts);
}

void _watchingTests() {
  late _Uploads uploads;
  late UploadScreenAwake awake;

  setUp(() {
    uploads = _Uploads();
    awake = UploadScreenAwake(uploads.sending);
  });

  test('one call on and one call off, however often the files change', () {
    expect(_asked, isEmpty);
    for (var bytes = 1; bytes <= 50; bytes++) {
      uploads.sending.value = {'a': bytes};
    }
    uploads.sending.value = {'a': 50, 'b': 1};
    uploads.sending.value = {'b': 2};
    expect(_asked, [true]);
    uploads.sending.value = const {};
    uploads.sending.value = {};
    awake.dispose();
    expect(_asked, [true, false]);
  });

  test('a file already being sent switches it on at the start', () {
    awake.dispose();
    uploads.sending.value = {'a': 1};
    awake = UploadScreenAwake(uploads.sending);
    expect(_asked, [true]);
  });

  test('disposed while sending: off, and later changes ask nothing', () {
    uploads.sending.value = {'a': 1};
    awake.dispose();
    uploads.sending.value = const {};
    uploads.sending.value = {'b': 1};
    expect(_asked, [true, false]);
  });

  test('another listener that throws does not keep it on', () {
    final reported = <Object>[];
    final before = FlutterError.onError;
    FlutterError.onError = (details) => reported.add(details.exception);
    addTearDown(() => FlutterError.onError = before);
    uploads.sending.addListener(() => throw StateError('another listener'));
    uploads.sending.value = {'a': 1};
    uploads.sending.value = const {};
    FlutterError.onError = before;
    expect(reported, hasLength(2));
    expect(_asked, [true, false]);
  });
}

void _failedCallTests() {
  late _Uploads uploads;

  setUp(() => uploads = _Uploads());

  test('a failed switching on is still followed by off', () async {
    _answer((_) async => throw PlatformException(code: 'no'));
    final awake = UploadScreenAwake(uploads.sending);
    uploads.sending.value = {'a': 1};
    await pumpEventQueue();
    uploads.sending.value = const {};
    await pumpEventQueue();
    awake.dispose();
    expect(_asked, [true, false, false]);
  });

  test('a failed switching off is asked again at dispose', () async {
    _answer((on) async => on ? null : throw PlatformException(code: 'no'));
    final awake = UploadScreenAwake(uploads.sending);
    uploads.sending.value = {'a': 1};
    uploads.sending.value = const {};
    await pumpEventQueue();
    awake.dispose();
    expect(_asked, [true, false, false]);
  });

  test('no native side does not throw', () async {
    _noNativeSide();
    final awake = UploadScreenAwake(uploads.sending);
    uploads.sending.value = {'a': 1};
    uploads.sending.value = const {};
    await pumpEventQueue();
    awake.dispose();
    expect(_asked, isEmpty);
  });
}

void _scopeTests() {
  Future<void> startUploads(ProviderContainer scope) => scope
      .read(recoverablesProvider)
      .singleWhere((r) => r.recoveryPriority == RecoveryPriority.uploads)
      .recover(RecoveryTrigger.coldStart);

  test('starting the uploads starts it once, and sign-out while sending '
      'switches it off', () async {
    final uploads = _Uploads();
    final scope = _scope(uploads);
    await startUploads(scope);
    await startUploads(scope);
    expect(uploads.reads, 1);
    uploads.sending.value = {'a': 1};
    expect(_asked, [true]);
    scope.dispose();
    expect(_asked, [true, false]);
  });

  test('other platforms make no call', () async {
    for (final platform in TargetPlatform.values) {
      if (platform == TargetPlatform.iOS) continue;
      debugDefaultTargetPlatformOverride = platform;
      final uploads = _Uploads();
      final scope = _scope(uploads);
      await startUploads(scope);
      uploads.sending.value = {'a': 1};
      uploads.sending.value = const {};
      scope.dispose();
      expect(uploads.reads, 0, reason: platform.name);
    }
    expect(_asked, isEmpty);
  });
}

void _realUploadTests() {
  test('on from the first file sent, on while one of two still is, off when '
      'the last one ends', () async {
    final (t, puts) = await _twoSlots(2);
    expect(_asked, [true]);
    puts.first.complete();
    await _sending(t.manager, 1);
    expect(_asked, [true]);
    puts.last.complete();
    await _sending(t.manager, 0);
    expect(_asked, [true, false]);
  });

  test('off when the last file fails', () async {
    final (t, puts) = await _twoSlots(1);
    puts.single.fail(apiError(422, 'upload_invalid'));
    await _sending(t.manager, 0);
    expect(_asked, [true, false]);
  });

  test('off when uploads wait for the server with nothing in flight', () async {
    final (t, puts) = await _twoSlots(1);
    puts.single.fail(
      apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
    );
    await _sending(t.manager, 0);
    expect(_asked, [true, false]);
  });

  test('off when an expired sign-in pauses the uploads', () async {
    final (t, puts) = await _twoSlots(1);
    puts.single.fail(apiError(401, 'unauthorized'));
    await _sending(t.manager, 0);
    expect(_asked, [true, false]);
  });

  test('off when the uploads are stopped while files are sent', () async {
    final (t, _) = await _twoSlots(2);
    await t.manager.quiesce();
    expect(_asked, [true, false]);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    _asked.clear();
    _answer((_) async => null);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    _noNativeSide();
  });

  group('watching the files sent', _watchingTests);
  group('a failed call', _failedCallTests);
  group('the scope', _scopeTests);
  group('a real upload', _realUploadTests);
}
