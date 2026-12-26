import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_root.dart';

import '../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../helpers/fake_covers.dart';
import '../../helpers/fake_item_menu_commands.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/reduced_motion.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_offline.dart';
import '../../ui/design/covered_page_sample.dart';
import '../../ui/design/panel_stage.dart';
import '../../ui/design/sample_pictures.dart';
import 'item_menu_samples.dart';

/// An app with a page of the approved drawings, over which [openItemMenu] opens
/// menus. What the menus read is in the container.
class ItemMenuApp {
  ItemMenuApp(this.tester, this.container);

  final WidgetTester tester;
  final ProviderContainer container;
  late WidgetRef _ref;

  Widget build({
    Size window = compactWindow,
    OsmlTokens tokens = OsmlTokens.dark,
    SamplePage? page,
    required ui.Image cover,
  }) => UncontrolledProviderScope(
    container: container,
    child: osmlApp(
      tokens,
      AppRoot(
        child: Consumer(
          builder: (_, ref, _) {
            _ref = ref;
            return SampleFrame(
              window: window,
              page:
                  page ?? (window == wideWindow ? albumOnWide : albumOnCompact),
              cover: cover,
            );
          },
        ),
      ),
    ),
  );

  /// Draws the page until it is still.
  Future<void> show({Size window = compactWindow}) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = window;
    addTearDown(tester.view.reset);
    reduceMotion(tester);
    await tester.pumpWidget(build(window: window, cover: sampleCover()));
    await tester.pumpAndSettle();
  }

  /// Opens the menu of [subject] from the page and draws one frame.
  Future<void> openMenuOf(
    ItemMenuSubject subject, {
    Rect anchor = const Rect.fromLTWH(20, 100, 300, 60),
  }) {
    openItemMenu(subject, anchor)(
      tester.element(find.byKey(samplePageKey)),
      _ref,
    );
    return tester.pump();
  }

  bool get showsPage => find.byKey(samplePageKey).evaluate().isNotEmpty;

  bool get showsMenu =>
      find.byType(Menu).evaluate().isNotEmpty ||
      find.byType(Sheet).evaluate().isNotEmpty;

  PanelArea get area =>
      tester.state<PanelFrameState>(find.byType(PanelFrame)).area;

  /// The items of the menu or the sheet that is open, from top to bottom.
  List<MenuItem> get items {
    final anchored = tester.widgetList<Menu>(find.byType(Menu)).singleOrNull;
    return anchored?.items ??
        tester.widget<MenuItems>(find.byType(MenuItems)).items;
  }
}

/// The state and the commands of every item menu, for as long as the test runs.
/// The cover [sampleCoverId] is there at once.
List<Override> itemMenuFakes(
  FakeItemMenuCommands commands,
  ItemMenuState Function(Ref ref) state,
) => [
  itemMenuStateProvider.overrideWithBuild((ref, _) => state(ref)),
  itemMenuCommandsProvider.overrideWith((_, _) => commands),
  coverArtCacheProvider.overrideWithValue(
    FakeCovers(ready: {sampleCoverId: sampleCover()}),
  ),
  offlineModeProvider.overrideWith(() => TestOffline(false)),
];

/// An [ItemMenuApp] in which the test says what the state of the menu is.
class ItemMenuStage extends ItemMenuApp {
  factory ItemMenuStage(WidgetTester tester) {
    final commands = FakeItemMenuCommands();
    final state = testValue(menuSamples['track']!.state(isAnchored: true));
    final container = testContainer(
      overrides: itemMenuFakes(commands, (ref) => ref.watch(state)),
    );
    return ItemMenuStage._(tester, container, commands, state);
  }

  ItemMenuStage._(super.tester, super.container, this.commands, this._state);

  final FakeItemMenuCommands commands;
  final NotifierProvider<TestValue<ItemMenuState>, ItemMenuState> _state;

  set state(ItemMenuState state) => container.read(_state.notifier).set(state);

  /// The kinds of the actions that were pressed, in order.
  List<String> get pressed => [
    for (final call in commands.calls)
      if (call.startsWith('press ')) call.substring('press '.length),
  ];

  int get dismissals =>
      commands.calls.where((call) => call == 'dismiss').length;

  /// Opens the menu of [subject] in [state] and waits until it is open.
  Future<void> open(
    ItemMenuState state, {
    ItemMenuSubject subject = const LibraryItemSubject(
      ArtistScope(artistId: 4),
    ),
    Rect anchor = const Rect.fromLTWH(20, 100, 300, 60),
  }) async {
    this.state = state;
    await openMenuOf(subject, anchor: anchor);
    await tester.pumpAndSettle();
  }

  /// Opens the menu [sample], at its own place where it is anchored.
  Future<void> openSample(MenuSample sample, {required bool isAnchored}) =>
      open(
        sample.state(isAnchored: isAnchored),
        subject: sample.subject,
        anchor: sample.anchor,
      );
}
