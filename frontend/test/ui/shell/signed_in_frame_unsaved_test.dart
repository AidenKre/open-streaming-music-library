import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/edit_fakes.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/design/dialog.dart' as osml;
import 'package:frontend/ui/home/home_page.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import '../design/buttons.dart' show buttonNamed;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// What a press on the shown tab, and what else shows the root of a tab, does
/// with tags that were typed on Get info and not saved.
void main() {
  _stage = SignedInStage();
  _shownTabTests();
  _pageAboveTests();
  _nothingToLoseTests();
  _otherTabTests();
}

const _album = OpenAlbum(AlbumScope(artistId: 2, albumId: 20));

final _infoPage = find.byType(GetInfoPage);
final _question = find.byWidgetPredicate(
  (widget) => widget is osml.Dialog && widget.name == 'Discard your changes?',
);

Future<void> _answer(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: _question, matching: buttonNamed(label)),
  );
  await tester.pumpAndSettle();
}

/// Shows the app with Get info of 'Remote Song' open on [tab], where the title
/// 'New Name' is typed.
Future<GetInfoCommands> _typeTitle(
  WidgetTester tester, {
  ShellTab tab = .home,
}) async {
  final track = TrackScope(await _stage.song(tester, 's1'));
  await _stage.show(
    tester,
    appInfo: const AppInfo(
      entities: {'track': EntityInfo(fields: defaultEditableTrackFields)},
    ),
    overrides: [editOutboxProvider.overrideWithValue(ScenarioEdits())],
  );
  navigationOf(tester).open(OpenGetInfo(track), tab: tab);
  await tester.pumpAndSettle();
  final commands = scopeOf(tester).read(getInfoCommandsProvider(track))
    ..pressEdit()
    ..changeTag('title', 'New Name');
  await tester.pumpAndSettle();
  _expectTyped();
  return commands;
}

void _expectTyped() {
  expect(_infoPage, findsOneWidget);
  expect(find.text('New Name'), findsOneWidget);
}

void _expectAtRoot(WidgetTester tester) {
  expect(_question, findsNothing);
  expect(_infoPage, findsNothing);
  expect(find.byType(HomePage), findsOneWidget);
  expect(navigationStateOf(tester).pages, isEmpty);
}

void _shownTabTests() {
  testWidgets('a press on the shown tab asks before typed tags are lost: a no '
      'and another press on the tab keep them, a yes closes the page', (
    tester,
  ) async {
    await _typeTitle(tester);

    await tapFrameTab(tester, 'Home');
    expect(_question, findsOneWidget);
    await _answer(tester, 'Cancel');
    expect(_question, findsNothing);
    _expectTyped();

    await tapFrameTab(tester, 'Home');
    await tapFrameTab(tester, 'Home');
    expect(_question, findsOneWidget, reason: 'asked again');
    _expectTyped();

    await _answer(tester, 'Discard');
    _expectAtRoot(tester);
    await teardownTree(tester);
  });
}

void _pageAboveTests() {
  testWidgets('with an album above typed tags, a press on the tab closes the '
      'album and stops at Get info, and the next press asks', (tester) async {
    await _typeTitle(tester);
    navigationOf(tester).open(_album);
    await tester.pumpAndSettle();
    expect(find.byType(AlbumPage), findsOneWidget);

    await tapFrameTab(tester, 'Home');
    expect(find.byType(AlbumPage), findsNothing);
    expect(_question, findsNothing);
    _expectTyped();

    await tapFrameTab(tester, 'Home');
    expect(_question, findsOneWidget);
    await teardownTree(tester);
  });
}

void _nothingToLoseTests() {
  testWidgets('once the old tag is typed back, a press on the tab goes to its '
      'root at once', (tester) async {
    final commands = await _typeTitle(tester);
    await tapFrameTab(tester, 'Home');
    await _answer(tester, 'Cancel');

    commands.changeTag('title', 'Remote Song');
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Home');
    _expectAtRoot(tester);
    await teardownTree(tester);
  });

  testWidgets('once the tags are saved, a press on the tab goes to its root '
      'at once', (tester) async {
    final commands = await _typeTitle(tester);
    await tapFrameTab(tester, 'Home');
    await _answer(tester, 'Cancel');

    commands.pressSave();
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);
    await tapFrameTab(tester, 'Home');
    _expectAtRoot(tester);
    await teardownTree(tester);
  });
}

void _otherTabTests() {
  testWidgets('what opens the root of a tab with typed tags from another tab '
      'shows Get info there with the question, and a yes closes it', (
    tester,
  ) async {
    await _typeTitle(tester, tab: .library);
    await tapFrameTab(tester, 'Home');
    expect(_infoPage, findsNothing);
    expect(_question, findsNothing);

    effectsOf(tester).open(const OpenLibrary());
    await tester.pumpAndSettle();
    expect(navigationStateOf(tester).tab, ShellTab.library);
    expect(_question, findsOneWidget);
    _expectTyped();

    await _answer(tester, 'Discard');
    expect(_infoPage, findsNothing);
    expect(navigationStateOf(tester).tab, ShellTab.library);
    expect(navigationStateOf(tester).pages, isEmpty);
    await teardownTree(tester);
  });
}
