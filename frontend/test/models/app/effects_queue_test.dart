import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:riverpod/riverpod.dart';

void main() {
  late ProviderContainer container;
  late EffectsCommands commands;

  setUp(() {
    container = ProviderContainer.test();
    commands = container.read(effectsCommandsProvider);
  });

  List<QueuedEffect> queued() => container.read(effectsQueueProvider);
  List<Effect> effects() => [for (final q in queued()) q.effect];

  test('starts empty', () {
    expect(queued(), isEmpty);
  });

  test('keeps every effect, in order, until a host mounts', () async {
    commands.open(OpenSettings());
    commands.showToast(ToastMessage('Signed in'));
    commands.open(OpenUploads());
    // Nothing listens yet; a queue that was disposed here would lose them.
    await container.pump();

    final seen = <List<Effect>>[];
    container.listen(
      effectsQueueProvider,
      (_, next) => seen.add([for (final q in next) q.effect]),
      fireImmediately: true,
    );

    expect(seen.single, [
      DestinationEffect(OpenSettings()),
      ToastEffect(ToastMessage('Signed in')),
      DestinationEffect(OpenUploads()),
    ]);
  });

  test('tells a mounted host about a new effect', () async {
    final lengths = <int>[];
    container.listen(
      effectsQueueProvider,
      (_, next) => lengths.add(next.length),
    );

    commands.open(OpenPlayer());
    await container.pump();
    commands.open(OpenPlayer());
    await container.pump();

    expect(lengths, [1, 2]);
  });

  test('the same destination twice is two entries with their own ids', () {
    commands.open(OpenPlayer());
    commands.open(OpenPlayer());

    expect(queued(), hasLength(2));
    expect(queued().first.id, isNot(queued().last.id));
  });

  test('a consumed effect is acknowledged once', () async {
    commands.open(OpenSettings());
    commands.open(OpenPlayer());
    commands.open(OpenUploads());
    final middle = queued()[1].id;
    var notified = 0;
    container.listen(effectsQueueProvider, (_, _) => notified++);

    expect(commands.acknowledge(middle), isTrue);
    await container.pump();
    expect(effects(), [
      DestinationEffect(OpenSettings()),
      DestinationEffect(OpenUploads()),
    ]);

    expect(commands.acknowledge(middle), isFalse);
    await container.pump();
    expect(queued(), hasLength(2));
    expect(notified, 1);
  });

  test('a list already read does not change under the reader', () {
    commands.open(OpenSettings());
    final before = queued();

    commands.open(OpenPlayer());
    commands.acknowledge(before.single.id);

    expect(before.single.effect, DestinationEffect(OpenSettings()));
    expect(effects(), [DestinationEffect(OpenPlayer())]);
  });
}
