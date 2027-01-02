import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/scenarios/fakes/collection_info_fakes.dart';
import 'package:frontend/scenarios/fakes/edit_fakes.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Get info pages of 'Night Drive', of its album and of its artist in the
/// sample library, with their real view models.
///
/// - `get_info_edit`: Edit, another title, and Back with its question, which
///   drops the change.
/// - `get_info_save`: another title that is written to the file too, the
///   question before that, and the save.
/// - `get_info_offline`: a save that waits for the server.
/// - `get_info_gone`: a sync removes the track.
/// - `get_info_album`: Edit, another genre for the album, and Save.
/// - `get_info_merge`: the artist gets the name of another one, the question
///   before that, and the save.
///
/// The edits that need the person, over that page and with their real view
/// model:
///
/// - `edit_conflict`: one conflict, which is kept, and the empty sheet.
/// - `edit_issues`: one of each kind, answered one after the other.
/// - `edit_rename`: a rename whose other artist is gone, which is agreed to.
List<Scenario> getInfoScenarios() => const [
  Scenario(name: 'get_info_edit', open: _edit),
  Scenario(name: 'get_info_save', open: _save),
  Scenario(name: 'get_info_offline', open: _offline),
  Scenario(name: 'get_info_gone', open: _gone),
  Scenario(name: 'get_info_album', open: _album),
  Scenario(name: 'get_info_merge', open: _merge),
  Scenario(name: 'edit_conflict', open: _conflict),
  Scenario(name: 'edit_issues', open: _issues),
  Scenario(name: 'edit_rename', open: _rename),
];

final _nightDrive = TrackScope(sampleLibrary.playing);

/// The page of the track over [items], and the steps that [stepsOf] makes with
/// what the page commands.
ScenarioScreen _screen(
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf, {
  List<EditIssue> issues = const [],
}) => _screenOf(
  GetInfoPage(track: _nightDrive),
  items,
  (ref) => ref.read(getInfoCommandsProvider(_nightDrive)),
  stepsOf,
  // The page reads its album for the totals of its numbers.
  overrides: ScenarioCollections().overrides,
  issues: issues,
);

/// As [_screen], for the page of an album or an artist.
ScenarioScreen _collectionScreen(
  CollectionScope collection,
  List<ScenarioStep> Function(_Page page) stepsOf,
) => _screenOf(
  GetInfoCollectionPage(collection: collection),
  ScenarioItems(),
  (ref) => ref.read(getInfoCollectionCommandsProvider(collection)),
  stepsOf,
  overrides: ScenarioCollections().overrides,
);

ScenarioScreen _screenOf(
  Widget home,
  ScenarioItems items,
  GetInfoCommands Function(WidgetRef ref) commandsOf,
  List<ScenarioStep> Function(_Page page) stepsOf, {
  List<Override> overrides = const [],
  List<EditIssue> issues = const [],
}) {
  final page = _Page(commandsOf);
  return ScenarioScreen(
    home: home,
    overrides: [
      ...items.overrides,
      ...ScenarioEdits(isOffline: items.isOffline, issues: issues).overrides,
      ...overrides,
    ],
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'Get info', action: 'open'),
      ...stepsOf(page),
    ],
  );
}

class _Page {
  _Page(this.commandsOf);

  final GetInfoCommands Function(WidgetRef ref) commandsOf;
  late final WidgetRef ref;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(GetInfoCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(commandsOf(ref)),
  );

  /// Opens the sheet of the edits that need the person.
  ScenarioStep opensIssues() => ScenarioStep(
    label: 'Edits to review',
    action: 'open the sheet',
    run: () async =>
        ref.read(effectsCommandsProvider).open(const OpenEditConflict()),
  );

  /// Presses what [press] does on that sheet.
  ScenarioStep answers(
    String label, {
    required String action,
    required void Function(EditIssuesCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(ref.read(editIssuesCommandsProvider)),
  );

  /// Says yes to the question on the screen.
  ScenarioStep confirms(String label) => ScenarioStep(
    label: label,
    action: 'confirm',
    run: () async {
      final question = ref.read(activePromptProvider)!;
      ref.read(promptCommandsProvider).confirm(question);
    },
  );
}

void _changeTitle(GetInfoCommands commands) => commands
  ..pressEdit()
  ..changeTag('title', 'Night Drive II');

ScenarioScreen _edit() => _screen(
  ScenarioItems(),
  (page) => [
    page.step(
      'Editing',
      action: 'press Edit',
      press: (commands) => commands.pressEdit(),
    ),
    page.step('Changed', action: 'type another title', press: _changeTitle),
    page.step(
      'Question',
      action: 'press Back',
      press: (commands) => commands.pressBack(),
    ),
    page.confirms('Dropped'),
  ],
);

ScenarioScreen _save() => _screen(
  ScenarioItems(),
  (page) => [
    page.step(
      'With the file',
      action: 'change the title and turn the switch',
      press: (commands) {
        _changeTitle(commands);
        commands.setWritesFile(writesFile: true);
      },
    ),
    page.step(
      'Question',
      action: 'press Save',
      press: (commands) => commands.pressSave(),
    ),
    page.confirms('Saved'),
  ],
);

ScenarioScreen _offline() => _screen(
  ScenarioItems(isOffline: true),
  (page) => [
    page.step(
      'Waits',
      action: 'change the title and save',
      press: (commands) {
        _changeTitle(commands);
        commands.pressSave();
      },
    ),
  ],
);

ScenarioScreen _gone() {
  final items = ScenarioItems();
  return _screen(
    items,
    (page) => [
      ScenarioStep(
        label: 'Gone',
        action: 'the track is deleted',
        run: () async => items.removeFromLibrary(_nightDrive),
      ),
    ],
  );
}

final _trackConflict = EditConflict(
  entryId: 1,
  name: sampleLibrary.playing.title!,
  artist: sampleLibrary.playing.artist,
  trackCount: null,
  changedCount: 0,
  changedTracks: const [],
);

ScenarioScreen _conflict() => _screen(
  ScenarioItems(),
  issues: [_trackConflict],
  (page) => [
    page.opensIssues(),
    page.answers(
      'Kept',
      action: 'press Keep mine',
      press: (commands) => commands.pressKeepMine(1),
    ),
    page.answers(
      'Closed',
      action: 'press Close',
      press: (commands) => commands.close(),
    ),
  ],
);

final _oneOfEach = <EditIssue>[
  _trackConflict,
  MergeQuestion(
    entryId: 2,
    name: 'Mira Veld',
    trackCount: 8,
    renamed: const ArtistScope(artistId: 900),
    newName: sampleLibrary.playing.artist!,
    question: artistMergeQuestion(sampleLibrary.playing.artist!),
  ),
  const RejectedEdit(
    entryId: 3,
    name: 'Tidewater',
    artist: 'Jonas Ekholm',
    trackCount: 9,
    reason: 'The album or one of its tracks is no longer on the server.',
  ),
  const UnsavedEdit(
    entryId: 4,
    name: 'Glass Harbour',
    artist: 'Jonas Ekholm',
    trackCount: null,
    sentence: 'The server has not enough space. Nothing was changed.',
  ),
];

ScenarioScreen _issues() => _screen(
  ScenarioItems(),
  issues: _oneOfEach,
  (page) => [
    page.opensIssues(),
    page.answers(
      'What the merge does',
      action: 'press Review',
      press: (commands) => commands.pressReview(2),
    ),
    page.answers(
      'Merged',
      action: 'press Merge artists',
      press: (commands) => commands.pressMerge(),
    ),
    page.answers(
      'Dismissed',
      action: 'press Dismiss',
      press: (commands) => commands.pressDismiss(3),
    ),
    page.answers(
      'Saved',
      action: 'press Try again',
      press: (commands) => commands.pressTryAgain(4),
    ),
    page.answers(
      'Closed',
      action: 'press Decide later',
      press: (commands) => commands.pressDecideLater(),
    ),
  ],
);

ScenarioScreen _rename() => _screen(
  ScenarioItems(),
  issues: [
    MergeQuestion(
      entryId: 1,
      name: 'Mira Veld',
      trackCount: 8,
      renamed: const ArtistScope(artistId: 900),
      newName: 'Mira Velde Quartet',
      question: artistMergeQuestion('Mira Velde Quartet'),
    ),
  ],
  (page) => [
    page.opensIssues(),
    page.answers(
      'Renamed',
      action: 'press Rename artist',
      press: (commands) => commands.pressMerge(),
    ),
  ],
);

final _playingAlbum = AlbumScope(
  artistId: sampleLibrary.playing.artistId!,
  albumId: sampleLibrary.playing.albumId!,
);

ScenarioScreen _album() => _collectionScreen(
  _playingAlbum,
  (page) => [
    page.step(
      'Changed',
      action: 'press Edit and type another genre',
      press: (commands) => commands
        ..pressEdit()
        ..changeTag('genre', 'Ambient'),
    ),
    page.step(
      'Saved',
      action: 'press Save',
      press: (commands) => commands.pressSave(),
    ),
  ],
);

ScenarioScreen _merge() => _collectionScreen(
  ArtistScope(artistId: sampleLibrary.playing.artistId!),
  (page) => [
    page.step(
      'Typed',
      action: 'press Edit and type the name of another artist',
      press: (commands) => commands
        ..pressEdit()
        ..changeTag('artist', 'Halcyon Pier'),
    ),
    page.step(
      'Question',
      action: 'press Save',
      press: (commands) => commands.pressSave(),
    ),
    page.confirms('Merged'),
  ],
);
