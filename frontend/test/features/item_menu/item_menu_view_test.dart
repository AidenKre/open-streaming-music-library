import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../ui/design/panel_stage.dart';
import 'item_menu_samples.dart';
import 'item_menu_stage.dart';

void main() {
  _rowTests();
  _offTests();
  _headTests();
}

/// How the action of each kind is drawn, in the order of a menu that has them
/// all.
const _drawnAs = <ItemActionKind, (String, OsmlSign, {bool isDestructive})>{
  .play: ('Play', .play, isDestructive: false),
  .shuffle: ('Shuffle', .shuffle, isDestructive: false),
  .addToQueue: ('+ Queue', .queue, isDestructive: false),
  .playNext: ('Play next', .playNext, isDestructive: false),
  .goToAlbum: ('Go to album', .album, isDestructive: false),
  .goToArtist: ('Go to artist', .artist, isDestructive: false),
  .download: ('Download', .download, isDestructive: false),
  .downloadAgain: ('Download again', .download, isDestructive: false),
  .deleteDownload: ('Delete download', .close, isDestructive: true),
  .deleteDamagedFile: ('Delete damaged file', .close, isDestructive: true),
  .getInfo: ('Get info', .info, isDestructive: false),
  .convert: ('Convert', .convert, isDestructive: false),
  .cancelConversion: ('Cancel conversion', .close, isDestructive: false),
  .removeFromQueue: ('Remove from queue', .close, isDestructive: false),
};

/// An action of every kind. The model has Play next before + Queue.
const _everyAction = [
  ItemAction(.play, label: 'Play'),
  ItemAction(.shuffle, label: 'Shuffle'),
  ItemAction(.playNext, label: 'Play next', isHoverAction: true),
  ItemAction(.addToQueue, label: '+ Queue', isHoverAction: true),
  ItemAction(.goToAlbum, label: 'Go to album'),
  ItemAction(.goToArtist, label: 'Go to artist'),
  ItemAction(.download, label: 'Download'),
  ItemAction(.downloadAgain, label: 'Download again'),
  ItemAction(.deleteDownload, label: 'Delete download'),
  ItemAction(.deleteDamagedFile, label: 'Delete damaged file'),
  ItemAction(.getInfo, label: 'Get info'),
  ItemAction(.convert, label: 'Convert'),
  ItemAction(.cancelConversion, label: 'Cancel conversion'),
  ItemAction(.removeFromQueue, label: 'Remove from queue'),
];

ItemMenuState _menuWith(
  List<ItemAction> actions, {
  ItemMenuHead? head = const ItemMenuHead(title: 'Air', subtitle: 'Ann'),
  bool isAnchored = true,
}) => ItemMenuState(
  head: head,
  actions: actions,
  isAnchored: isAnchored,
  isOpen: true,
);

/// The actions in each row, from left to right.
List<List<MenuAction>> _rowsOf(ItemMenuStage stage) => [
  for (final item in stage.items)
    ...switch (item) {
      MenuAction() => [
        [item],
      ],
      MenuSplit(:final left, :final right) => [
        [left, right],
      ],
      _ => const <List<MenuAction>>[],
    },
];

void _rowTests() {
  group('the rows', () {
    for (final isAnchored in [true, false]) {
      testWidgets('are in the order of the actions, with + Queue left of Play '
          'next in one, ${isAnchored ? 'in a menu' : 'in a sheet'}', (
        tester,
      ) async {
        final everyKind = ItemActionKind.values.toSet();
        expect(_drawnAs.keys.toSet(), everyKind);
        expect({for (final action in _everyAction) action.kind}, everyKind);

        final stage = ItemMenuStage(tester);
        await stage.show(window: wideWindow);
        await stage.open(_menuWith(_everyAction, isAnchored: isAnchored));

        final rows = _rowsOf(stage);
        expect(
          [
            for (final row in rows) [for (final action in row) action.label],
          ],
          [
            ['Play'],
            ['Shuffle'],
            ['+ Queue', 'Play next'],
            ['Go to album'],
            ['Go to artist'],
            ['Download'],
            ['Download again'],
            ['Delete download'],
            ['Delete damaged file'],
            ['Get info'],
            ['Convert'],
            ['Cancel conversion'],
            ['Remove from queue'],
          ],
        );
        expect(
          [
            for (final action in rows.expand((row) => row))
              (action.label, action.sign, isDestructive: action.isDestructive),
          ],
          [..._drawnAs.values],
        );
      });
    }

    testWidgets('report each the action that was pressed', (tester) async {
      final stage = ItemMenuStage(tester);
      await stage.show(window: wideWindow);
      for (final (label, _, isDestructive: _) in _drawnAs.values) {
        await stage.open(_menuWith(_everyAction));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(stage.showsMenu, isFalse, reason: label);
      }

      expect(stage.pressed, [for (final kind in _drawnAs.keys) kind.name]);
    });

    testWidgets('follow the actions while the menu is open', (tester) async {
      final stage = ItemMenuStage(tester);
      await stage.show(window: wideWindow);
      await stage.open(
        _menuWith(const [ItemAction(.download, label: 'Download')]),
      );
      stage.state = _menuWith(const [
        ItemAction(.deleteDownload, label: 'Delete download'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Download'), findsNothing);
      await tester.tap(find.text('Delete download'));
      expect(stage.pressed, ['deleteDownload']);
    });
  });
}

void _offTests() {
  testWidgets('an action that is off says why in a second line, or nothing '
      'where that is not known, and takes no press', (tester) async {
    const reason = 'This is the current track.';
    final stage = ItemMenuStage(tester);
    await stage.show(window: wideWindow);
    await stage.open(
      _menuWith(const [
        ItemAction(.play, label: 'Play', isOff: true),
        ItemAction(.playNext, label: 'Play next', isOff: true),
        ItemAction(
          .addToQueue,
          label: '+ Queue',
          isOff: true,
          offReason: 'Nothing here plays offline.',
        ),
        ItemAction(
          .removeFromQueue,
          label: 'Remove from queue',
          isOff: true,
          offReason: reason,
        ),
      ]),
    );

    expect(
      tester.getTopLeft(find.text(reason)).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.text('Remove from queue')).dy - 1,
      ),
    );
    expect(
      [
        for (final row in _rowsOf(stage))
          for (final action in row) (action.label, action.disabledBecause),
      ],
      [
        ('Play', null),
        ('+ Queue', 'Nothing here plays offline.'),
        ('Play next', null),
        ('Remove from queue', reason),
      ],
    );
    for (final label in ['Play', '+ Queue', 'Play next', 'Remove from queue']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(stage.pressed, isEmpty);
    expect(stage.showsMenu, isTrue);
  });
}

void _headTests() {
  group('the head', () {
    testWidgets('has the cover of the item in a sheet, round only for an '
        'artist, and none in a menu', (tester) async {
      final stage = ItemMenuStage(tester);
      await stage.show();
      for (final (name, shape) in [
        ('track', CoverShape.square),
        ('album_partly', CoverShape.square),
        ('artist', CoverShape.round),
        ('queue_entry', CoverShape.square),
      ]) {
        final sample = menuSamples[name]!;
        await stage.openSample(sample, isAnchored: false);
        var head = sample.head(isAnchored: false);
        final cover = tester.widget<Cover>(find.byType(Cover));
        expect((cover.coverArtId, cover.shape), (31, shape), reason: name);
        expect(find.text(head.title), findsOneWidget);
        expect(find.text(head.subtitle!), findsOneWidget);
        await goBack(tester);

        await stage.openSample(sample, isAnchored: true);
        head = sample.head(isAnchored: true);
        expect(find.byType(Cover), findsNothing, reason: name);
        expect(find.text(head.title), findsOneWidget);
        expect(find.text(head.subtitle!), findsOneWidget);
        await goBack(tester);
      }
    });

    testWidgets('keeps the place of a cover there is none of', (tester) async {
      final stage = ItemMenuStage(tester);
      await stage.show();
      await stage.open(
        _menuWith(
          _everyAction.sublist(0, 1),
          head: const ItemMenuHead(title: 'Bo'),
          isAnchored: false,
        ),
        subject: const LibraryItemSubject(ArtistScope(artistId: 9)),
      );

      expect(find.byType(CoverPlaceholder), findsOneWidget);
      expect(find.text('Bo'), findsOneWidget);
    });

    for (final isAnchored in [true, false]) {
      testWidgets('comes once the item is read, and names the '
          '${isAnchored ? 'menu' : 'sheet'}', (tester) async {
        final stage = ItemMenuStage(tester);
        await stage.show();
        final actions = _everyAction.sublist(0, 1);
        await stage.open(
          _menuWith(actions, head: null, isAnchored: isAnchored),
        );
        expect(stage.items.whereType<MenuHeader>(), isEmpty);
        expect(find.text('Play'), findsOneWidget);
        expect(spokenOnOpening()?.trim(), isNotEmpty);

        stage.state = _menuWith(actions, isAnchored: isAnchored);
        await tester.pumpAndSettle();
        final head = stage.items.first as MenuHeader;
        expect((head.title, head.subtitle), ('Air', 'Ann'));
        expect(spokenOnOpening(), 'Air');
      });
    }
  });
}
