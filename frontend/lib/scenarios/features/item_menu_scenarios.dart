import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The item menu with its real view model, opened as a page of the app opens
/// it, over a page that has nothing but its title.
///
/// - `item_menu_kinds`: of a track, an album, an artist, a queue entry, a track
///   that is being converted and one with a damaged download.
/// - `item_menu_actions`: Delete downloads with its question, an album that
///   leaves the library while its menu is open, and Play next with its toast.
/// - `item_menu_offline`: the actions that are off, with why.
List<Scenario> itemMenuScenarios() => const [
  Scenario(name: 'item_menu_kinds', open: _kinds),
  Scenario(name: 'item_menu_actions', open: _actions),
  Scenario(name: 'item_menu_offline', open: _offline),
];

/// Of its 9 tracks 3 are on the device.
const _paperHearts = AlbumScope(artistId: 1, albumId: 2);
const _miraVelde = ArtistScope(artistId: 1);

ItemMenuSubject _song(int index) =>
    LibraryItemSubject(TrackScope(_songs[index]));

ItemMenuSubject _entry(int id) =>
    QueueEntrySubject(entryId: id, scope: TrackScope(_songs.first));

final _songs = sampleLibrary.queue;

ScenarioScreen _kinds() {
  final menus = _Menus(
    ScenarioItems(
      convertingUuid: _songs[1].uuidId,
      damagedUuid: _songs[2].uuidId,
      currentEntryId: 7,
    ),
  );
  return menus.screen([
    menus.opens(_song(0), label: 'Track'),
    menus.opens(const LibraryItemSubject(_paperHearts), label: 'Album'),
    menus.opens(const LibraryItemSubject(_miraVelde), label: 'Artist'),
    menus.opens(_entry(8), label: 'Queue entry'),
    menus.opens(_entry(7), label: 'Current entry'),
    menus.opens(_song(1), label: 'Converting'),
    menus.opens(_song(2), label: 'Damaged'),
  ]);
}

ScenarioScreen _actions() {
  final items = ScenarioItems();
  final menus = _Menus(items);
  const album = LibraryItemSubject(_paperHearts);
  return menus.screen([
    menus.opens(album, label: 'Album'),
    menus.presses(.deleteDownload, label: 'Question'),
    ScenarioStep(
      label: 'Deleted',
      action: 'delete',
      run: () async => menus.confirmQuestion(),
    ),
    menus.opens(album, label: 'Without downloads'),
    ScenarioStep(
      label: 'Gone',
      action: 'leave the library',
      run: () async => items.removeFromLibrary(_paperHearts),
    ),
    menus.opens(_song(0), label: 'Track'),
    menus.presses(.playNext, label: 'Plays next'),
  ]);
}

ScenarioScreen _offline() {
  final menus = _Menus(
    ScenarioItems(
      isOffline: true,
      convertingUuid: _songs[1].uuidId,
      damagedUuid: _songs[1].uuidId,
    ),
  );
  return menus.screen([
    menus.opens(const LibraryItemSubject(_paperHearts), label: 'Album offline'),
    menus.opens(_song(1), label: 'Track offline'),
  ]);
}

/// Opens one menu after the other, through the opener of the app's switch.
class _Menus {
  _Menus(this._items);

  static const _row = Rect.fromLTWH(16, 180, 358, 60);

  final ScenarioItems _items;
  late WidgetRef _ref;
  late ItemMenuSubject _subject;
  bool _isOpen = false;

  ScenarioScreen screen(List<ScenarioStep> steps) => ScenarioScreen(
    home: const PageTemplate(
      PageSpec(
        exit: .back,
        title: PageTitle('Library', kind: .item),
        body: [],
      ),
    ),
    overrides: _items.overrides,
    opener: _opener,
    steps: steps,
  );

  DestinationOpener _opener(BuildContext context, WidgetRef ref) {
    _ref = ref;
    return SwitchOpener(context, ref);
  }

  /// The commands of the menu that was opened last.
  ItemMenuCommands get commands =>
      _ref.read(itemMenuCommandsProvider(_subject));

  /// Answers the question that is open with its button.
  void confirmQuestion() => _ref
      .read(promptCommandsProvider)
      .confirm(_ref.read(activePromptProvider)!);

  /// Dismisses the menu before it, if that is still open, and opens that of
  /// [subject].
  ScenarioStep opens(ItemMenuSubject subject, {required String label}) =>
      ScenarioStep(
        label: label,
        action: 'open the menu',
        run: () async {
          if (_isOpen) commands.pressDismiss();
          _isOpen = true;
          _subject = subject;
          _ref.read(effectsCommandsProvider).open(OpenItemMenu(subject, _row));
        },
      );

  ScenarioStep presses(ItemActionKind kind, {required String label}) =>
      ScenarioStep(
        label: label,
        action: 'press ${kind.name}',
        run: () async {
          commands.pressAction(kind);
          _isOpen = false;
        },
      );
}
