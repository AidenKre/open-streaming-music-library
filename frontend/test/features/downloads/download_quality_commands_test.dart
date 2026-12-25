import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/settings_service.dart';

import '../../helpers/fake_library_actions.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/test_container.dart';
import '../settings/settings_harness.dart' show HeldSettings;
import 'downloads_harness.dart';

const _album = AlbumScope(artistId: 4, albumId: 9);
const _artist = ArtistScope(artistId: 4);
const _once = DownloadInQuality(_album);
const _default = SetDefaultQuality();

void main() {
  _promptTests();
  _defaultTests();
  _onceTests();
  _cancelTests();
  _nextQuestionTests();
  _pageTests();
}

/// The questions over settings whose writes wait for the test, with 192 kbps
/// set.
class _Questions {
  final settings = HeldSettings(
    const AppSettings().withValue(Setting.downloadQuality, '192'),
  );
  final actions = FakeLibraryActions();
  late final container = testContainer(
    overrides: [
      settingsProvider.overrideWith(() => settings),
      libraryActionsProvider.overrideWithValue(actions),
    ],
  );

  static Future<_Questions> create() async {
    final questions = _Questions();
    await questions.container.read(settingsProvider.future);
    return questions;
  }

  DownloadQualityCommands get commands =>
      container.read(downloadQualityCommandsProvider);

  DownloadQualityPrompt? get prompt =>
      container.read(downloadQualityPromptProvider);

  List<(Setting<Object>, Object)> get writes => [
    for (final write in settings.writes) (write.setting, write.value),
  ];

  List<String> get toasts => [
    for (final toast in queuedToasts(container)) toast.message,
  ];
}

Map<String, String?> _marksOf(DownloadQualityPrompt? prompt) => {
  for (final choice in prompt!.choices)
    if (choice.mark != null) choice.label: choice.mark,
};

void _promptTests() {
  test('every quality is offered from the highest with what it uses', () async {
    final q = await _Questions.create();
    unawaited(q.commands.askQuality(_default));
    expect(
      [
        for (final QualityChoice(:quality, :label, :usage, :compactUsage)
            in q.prompt!.choices)
          (quality, label, usage, compactUsage),
      ],
      const [
        (
          'original',
          'Original',
          'As is · about 430 MB an hour',
          'As is · 430 MB an hour',
        ),
        (
          '320',
          '320 kbps',
          'AAC · about 144 MB an hour',
          'AAC · 144 MB an hour',
        ),
        (
          '256',
          '256 kbps',
          'AAC · about 115 MB an hour',
          'AAC · 115 MB an hour',
        ),
        ('192', '192 kbps', 'AAC · about 86 MB an hour', 'AAC · 86 MB an hour'),
        ('128', '128 kbps', 'AAC · about 58 MB an hour', 'AAC · 58 MB an hour'),
      ],
    );
  });

  test('the quality that is set is chosen and in use where the default is '
      'asked for, and only marked for one download', () async {
    final q = await _Questions.create();
    unawaited(q.commands.askQuality(_default));
    expect(q.prompt?.chosen, '192');
    expect(_marksOf(q.prompt), {'192 kbps': 'In use'});

    unawaited(q.commands.askQuality(_once));
    expect(q.prompt?.purpose, _once);
    expect(q.prompt?.chosen, isNull);
    expect(_marksOf(q.prompt), {'192 kbps': 'Default'});
  });

  test('an open question follows the setting', () async {
    final q = await _Questions.create();
    q.container.listen(downloadQualityPromptProvider, (_, _) {});
    unawaited(q.commands.askQuality(_default));
    unawaited(q.settings.set(Setting.downloadQuality, '320'));
    q.settings.writes.single.succeed();
    await q.container.pump();
    await q.container.pump();
    expect(q.prompt?.chosen, '320');
    expect(_marksOf(q.prompt), {'320 kbps': 'In use'});
  });
}

void _defaultTests() {
  test('a default is stored and downloads nothing, and its caller hears of it '
      'once it is stored', () async {
    final q = await _Questions.create();
    QualityAnswer? heard;
    final answer = q.commands.askQuality(_default)
      ..then((answer) => heard = answer).ignore();
    q.commands.chooseQuality('320');
    expect(q.prompt, isNull);
    expect(q.writes, [(Setting.downloadQuality, '320')]);
    await q.container.pump();
    expect(heard, isNull);

    q.settings.writes.single.succeed();
    expect(await answer, QualityAnswer.done);
    expect(q.actions.calls, isEmpty);
    expect(q.toasts, isEmpty);
  });

  test('a default that could not be stored fails with one toast', () async {
    final q = await _Questions.create();
    final answer = q.commands.askQuality(_default);
    q.commands.chooseQuality('320');
    q.settings.writes.single.refuse();
    expect(await answer, QualityAnswer.failed);
    expect(q.toasts, ["Couldn't save this setting."]);
  });
}

void _onceTests() {
  test('one download starts in its quality with one toast, and the default '
      'stays', () async {
    final q = await _Questions.create();
    final answer = q.commands.askQuality(_once);
    q.commands.chooseQuality('128');
    expect(q.prompt, isNull);
    expect(await answer, QualityAnswer.done);
    expect(q.actions.calls, ['downloadAtQuality album(4,9) 128']);
    expect(q.toasts, ['Downloads queued.']);
    expect(q.writes, isEmpty);
  });

  test('one download can take the default quality too', () async {
    final q = await _Questions.create();
    final answer = q.commands.askQuality(_once);
    q.commands.chooseQuality('192');
    expect(await answer, QualityAnswer.done);
    expect(q.actions.calls, ['downloadAtQuality album(4,9) 192']);
  });

  test('a download that could not be queued fails with one toast', () async {
    final q = await _Questions.create();
    q.actions.downloadError = StateError('disk');
    final answer = q.commands.askQuality(_once);
    q.commands.chooseQuality('128');
    expect(await answer, QualityAnswer.failed);
    expect(q.toasts, ["Couldn't queue the downloads."]);
  });

  test(
    'one download of what is on the device in that quality is done, and says '
    'that nothing was queued',
    () async {
      final q = await _Questions.create();
      q.actions.downloadResult = (queued: 0, underWay: 0);
      final answer = q.commands.askQuality(_once);
      q.commands.chooseQuality('192');
      expect(await answer, QualityAnswer.done);
      expect(q.toasts, ['Already on this device.']);
    },
  );

  test('a second press and a quality that is not offered do nothing', () async {
    final q = await _Questions.create();
    final answer = q.commands.askQuality(_once);
    q.commands.chooseQuality('384');
    expect(q.prompt?.purpose, _once);
    expect(q.actions.calls, isEmpty);

    q.commands
      ..chooseQuality('128')
      ..chooseQuality('320')
      ..cancelQuality();
    expect(await answer, QualityAnswer.done);
    expect(q.actions.calls, ['downloadAtQuality album(4,9) 128']);
  });
}

void _cancelTests() {
  for (final (name, purpose) in const [
    ('the default', _default),
    ('one download', _once),
  ]) {
    test(
      'a cancelled question for $name stores and downloads nothing',
      () async {
        final q = await _Questions.create();
        final answer = q.commands.askQuality(purpose);
        q.commands
          ..cancelQuality()
          ..chooseQuality('320');
        expect(await answer, QualityAnswer.cancelled);
        expect(q.prompt, isNull);
        expect(q.writes, isEmpty);
        expect(q.actions.calls, isEmpty);
        expect(q.toasts, isEmpty);
      },
    );
  }
}

void _nextQuestionTests() {
  test('each question that another one replaces is cancelled, and the choice '
      'is for the last', () async {
    final q = await _Questions.create();
    final answers = <(int, QualityAnswer)>[];
    final all = [
      for (final (index, purpose) in const [
        _once,
        _default,
        _once,
        DownloadInQuality(_artist),
      ].indexed)
        q.commands
            .askQuality(purpose)
            .then((answer) => answers.add((index, answer))),
    ];
    q.commands.chooseQuality('256');
    await Future.wait(all);
    expect(
      answers,
      unorderedEquals(const [
        (0, QualityAnswer.cancelled),
        (1, QualityAnswer.cancelled),
        (2, QualityAnswer.cancelled),
        (3, QualityAnswer.done),
      ]),
    );
    expect(q.actions.calls, ['downloadAtQuality artist(4) 256']);
    expect(q.writes, isEmpty);
  });

  test('another download can be chosen while the first one is still being '
      'queued', () async {
    final q = await _Questions.create();
    final gate = Completer<void>();
    q.actions.downloadGate = gate.future;
    final first = q.commands.askQuality(_once);
    q.commands.chooseQuality('128');
    final second = q.commands.askQuality(const DownloadInQuality(_artist));
    q.commands.chooseQuality('256');
    gate.complete();
    expect(await Future.wait([first, second]), [
      QualityAnswer.done,
      QualityAnswer.done,
    ]);
    expect(q.actions.calls, [
      'downloadAtQuality album(4,9) 128',
      'downloadAtQuality artist(4) 256',
    ]);
  });

  test('a caller may ask again as soon as it is answered', () async {
    final q = await _Questions.create();
    final next = q.commands.askQuality(_once).then((_) {
      final answer = q.commands.askQuality(_default);
      expect(q.prompt?.purpose, _default);
      return answer;
    });
    q.commands.cancelQuality();
    await q.container.pump();
    expect(q.prompt?.purpose, _default);
    q.commands.cancelQuality();
    expect(await next, QualityAnswer.cancelled);
  });
}

void _pageTests() {
  test('a question of the Downloads page is still answered when the page has '
      'gone', () async {
    final h = await DownloadsHarness.create();
    h.listen();
    final answer = h.commands.askQuality(_once);
    h.leave();
    await h.container.pump();
    expect(h.container.read(downloadQualityPromptProvider)?.purpose, _once);

    h.commands.chooseQuality('320');
    expect(await answer, QualityAnswer.done);
    expect(h.actions.calls, ['downloadAtQuality album(4,9) 320']);

    final cancelled = h.commands.askQuality(_default);
    h.commands.cancelQuality();
    expect(await cancelled, QualityAnswer.cancelled);
  });
}
