import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:riverpod/riverpod.dart';

void main() {
  late ProviderContainer container;
  late PromptCommands commands;
  late List<String> answers;

  setUp(() {
    container = ProviderContainer.test();
    commands = container.read(promptCommandsProvider);
    answers = [];
  });

  ConfirmPrompt? active() => container.read(activePromptProvider);

  ConfirmPrompt prompt(String name) => ConfirmPrompt(
    title: name,
    body: 'Body of $name',
    confirmLabel: 'Delete',
    onConfirm: () => answers.add('$name confirmed'),
    onCancel: () => answers.add('$name cancelled'),
  );

  test('there is no prompt at first', () {
    expect(active(), isNull);
  });

  test('a prompt is not destructive unless it says so', () {
    expect(prompt('a').destructive, isFalse);
  });

  test('a prompt published before a host listens is still there', () async {
    final asked = prompt('a');
    commands.publish(asked);
    await container.pump();

    expect(active(), same(asked));
    expect(answers, isEmpty);
  });

  test('confirm closes the prompt and answers it once', () {
    final asked = prompt('a');
    commands.publish(asked);

    commands.confirm(asked);
    commands.confirm(asked);
    commands.cancel(asked);

    expect(active(), isNull);
    expect(answers, ['a confirmed']);
  });

  test('cancel closes the prompt and answers it once', () {
    final asked = prompt('a');
    commands.publish(asked);

    commands.cancel(asked);
    commands.cancel(asked);
    commands.confirm(asked);

    expect(active(), isNull);
    expect(answers, ['a cancelled']);
  });

  test('a replaced prompt is cancelled and can no longer be answered', () {
    final first = prompt('a');
    final second = prompt('b');
    commands.publish(first);

    commands.publish(second);
    commands.confirm(first);

    expect(active(), same(second));
    expect(answers, ['a cancelled']);
  });

  test('publishing the active prompt again does not cancel it', () {
    final asked = prompt('a');
    commands.publish(asked);
    commands.publish(asked);

    expect(active(), same(asked));
    expect(answers, isEmpty);
  });
}
