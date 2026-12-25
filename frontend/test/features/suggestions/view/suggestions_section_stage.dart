import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/suggestions/suggestions.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../fake_suggestions_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// A track that can play, with nothing of it on this device.
SuggestedTrackRow suggestion(
  String id,
  String title, {
  String? artist = 'Mira Velde',
  int? cover,
  bool isPlaying = false,
  RowDownload download = const NotDownloaded(),
  String? playOffReason,
}) => SuggestedTrackRow(
  LibraryTrackRow(
    id: id,
    coverArtId: cover,
    canPlay: playOffReason == null,
    isPlaying: isPlaying,
    title: title,
    artist: artist,
    album: 'Salt and Signal',
    year: 2019,
    length: const Duration(minutes: 4, seconds: 12),
    download: download,
    offersDownload: false,
    unsupportedCodec: null,
    isConverting: false,
  ),
  playOffReason: playOffReason,
);

/// [count] tracks 'Track 1' and so on, whose ids sort the other way round.
List<SuggestedTrackRow> manySuggestions(int count) => [
  for (var number = 1; number <= count; number++)
    suggestion('id ${99 - number}', 'Track $number'),
];

ShownSuggestionRail readyRail(
  SuggestionRail rail,
  List<SuggestedTrackRow> rows, {
  LoadStatus updateStatus = const ReadyStatus(),
}) => ShownSuggestionRail(
  rail: rail,
  status: const ReadyStatus(),
  rows: rows,
  updateStatus: updateStatus,
);

/// A rail that shows [status] in the place of its rows.
ShownSuggestionRail railWithoutRows(SuggestionRail rail, LoadStatus status) =>
    ShownSuggestionRail(
      rail: rail,
      status: status,
      rows: const [],
      updateStatus: const ReadyStatus(),
    );

const loadFailed = ErrorStatus(
  message: suggestionsLoadFailedMessage,
  canRetry: true,
);
const updateFailed = ErrorStatus(
  message: suggestionsUpdateFailedMessage,
  canRetry: true,
);
const emptiedByFilter = EmptyStatus(message: noDownloadedSuggestionsMessage);

SuggestionsState suggestionsState(
  List<ShownSuggestionRail> rails, {
  bool alwaysShowsRowMenu = false,
  bool isBusy = false,
}) => SuggestionsState(
  rails: rails,
  alwaysShowsRowMenu: alwaysShowsRowMenu,
  isBusy: isBusy,
);

/// Gives the section [state] and has its commands recorded in [commands].
List<Override> suggestionsFakes(
  SuggestionsState state, {
  SuggestionsCommands? commands,
}) => [
  suggestionsStateProvider.overrideWithBuild((_, _) => state),
  suggestionsCommandsProvider.overrideWithValue(
    commands ?? FakeSuggestionsCommands(),
  ),
];

/// Shows the section at the top of a page that is as large as [window], with
/// covers that never arrive, and returns what records its commands.
Future<FakeSuggestionsCommands> showSuggestions(
  WidgetTester tester,
  SuggestionsState state, {
  required Size window,
}) async {
  final commands = FakeSuggestionsCommands();
  await pumpApp(
    tester,
    const SingleChildScrollView(child: SuggestionsSection()),
    surface: window,
    overrides: suggestionsFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: osmlApp(.dark, page),
      ),
    ),
  );
  await tester.pump();
  return commands;
}

/// Gives the section on the screen another [state].
Future<void> changeSuggestions(
  WidgetTester tester,
  SuggestionsState state,
) async {
  ProviderScope.containerOf(
    tester.element(find.byType(SuggestionsSection)),
  ).read(suggestionsStateProvider.notifier).state = state;
  await tester.pump();
  await tester.pump();
}

/// What a screen reader calls [label], where a press meets it, the first from
/// the top.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

/// The lines of cards that scroll sideways, from the top.
List<ScrollPosition> railScrolls(WidgetTester tester) => [
  for (final scrollable in tester.stateList<ScrollableState>(
    find.byType(Scrollable),
  ))
    if (scrollable.position.axis == .horizontal) scrollable.position,
];
