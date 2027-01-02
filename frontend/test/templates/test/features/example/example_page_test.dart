import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../../helpers/osml_app.dart';
import '../../../../helpers/page_smoke.dart';
import '../../../../helpers/pump_app.dart';
import '../../../../helpers/typed_parts.dart';
import '../../../app/features/example/example.dart';
import '../../../app/features/example/example_viewmodel.dart';
import 'fake_example_commands.dart';

const _album = AlbumScope(artistId: 4, albumId: 9);

final _ready = ExampleState(
  status: const ReadyStatus(),
  title: sampleLibrary.albums.last.name,
  artist: sampleLibrary.albums.last.artist,
  trackCount: 11,
);
const _onlyTitle = ExampleState(status: ReadyStatus(), title: 'White Room');
const _gone = ExampleState(status: EmptyStatus(message: exampleGoneMessage));
const _failed = ExampleState(
  status: ErrorStatus(message: exampleLoadFailedMessage, canRetry: true),
);
const _failedForGood = ExampleState(
  status: ErrorStatus(message: exampleLoadFailedMessage, canRetry: false),
);

/// Shows the page of [_album] in [state] and returns what records its commands.
Future<FakeExampleCommands> _show(
  WidgetTester tester,
  ExampleState state,
) async {
  final commands = FakeExampleCommands();
  await pumpApp(
    tester,
    const ExamplePage(album: _album),
    surface: const Size(390, 844),
    overrides: [
      exampleStateProvider(_album).overrideWithBuild((_, _) => state),
      exampleCommandsProvider(_album).overrideWithValue(commands),
    ],
    wrap: (page, overrides) => ProviderScope(
      overrides: overrides,
      child: osmlApp(OsmlTokens.dark, page),
    ),
  );
  return commands;
}

void main() {
  testWidgets(
    'the page holds in each state, at every width and size of text',
    (tester) => smokePage<ExampleState>(
      tester,
      page: const ExamplePage(album: _album),
      states: {
        'loading': const ExampleState(status: LoadingStatus()),
        'gone': _gone,
        'failed': _failed,
        'ready': _ready,
        'only a title': _onlyTitle,
      },
      statusOf: (state) => state.status,
      overridesFor: (state) => [
        exampleStateProvider(_album).overrideWithBuild((_, _) => state),
        exampleCommandsProvider(
          _album,
        ).overrideWithValue(FakeExampleCommands()),
      ],
    ),
  );

  testWidgets('the page tells the title, the artist and the number of tracks, '
      'and a press on the artist is sent', (tester) async {
    final commands = await _show(tester, _ready);
    expect(
      spokenLabels(tester).join('\n'),
      allOf(contains('White Room'), contains('Mira Velde'), contains('11')),
    );

    await tester.tap(find.bySemanticsLabel('Mira Velde').hitTestable().first);
    expect(commands.calls, ['artist']);
  });

  testWidgets('what is not known of the album is left out', (tester) async {
    await _show(tester, _onlyTitle);

    final spoken = spokenLabels(tester).join('\n');
    expect(spoken, contains('White Room'));
    expect(
      spoken,
      isNot(matches(RegExp(r'\d|null|unknown', caseSensitive: false))),
    );
  });

  _sharedPartTests();
}

void _sharedPartTests() {
  group('in place of the album the shared part of a page', () {
    testWidgets('says that the album is read, above a shimmer of rows', (
      tester,
    ) async {
      await _show(tester, const ExampleState(status: LoadingStatus()));

      expect(spokenLabels(tester).join('\n'), contains('Loading'));
      expect(
        find.descendant(
          of: find.byType(PageState),
          matching: find.byType(RowShimmer),
        ),
        findsWidgets,
      );
    });

    testWidgets('says why there is none, with Try again only where trying '
        'again can help', (tester) async {
      for (final (state, message, offered) in [
        (_gone, exampleGoneMessage, <String>[]),
        (_failedForGood, exampleLoadFailedMessage, <String>[]),
        (_failed, exampleLoadFailedMessage, ['retry']),
      ]) {
        final commands = await _show(tester, state);

        expect(find.byType(PageState), findsOneWidget);
        expect(spokenLabels(tester).join('\n'), contains(message));
        final tryAgain = find.bySemanticsLabel('Try again');
        expect(tryAgain, findsNWidgets(offered.length));
        if (offered.isNotEmpty) await tester.tap(tryAgain);
        expect(commands.calls, offered);
        await teardownTree(tester);
      }
    });
  });
}
