import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/anchored_route.dart';
import 'package:frontend/ui/design/area_route.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';

/// Opens the [ItemMenu] of [subject]: at [anchor], where the row it belongs to
/// stands in the window, or as a sheet from the bottom, over the mini player,
/// where menus are not anchored.
///
/// The menu closes when its state is no longer open, and then nothing but the
/// menu does. When it is closed in any other way, its commands are told of the
/// dismissal.
void Function(BuildContext context, WidgetRef ref) openItemMenu(
  ItemMenuSubject subject,
  Rect anchor,
) => (context, ref) {
  final menu = itemMenuStateProvider(subject);
  if (ref.read(menu).isOpen) return _open(context, ref, subject, anchor);

  // The state of a closed menu stays until the menu has faded out, and for the
  // frame after that. A request during the fade opens nothing.
  final providers = ProviderScope.containerOf(context, listen: false);
  unawaited(
    providers.pump().then((_) {
      if (context.mounted && ref.read(menu).isOpen) {
        _open(context, ref, subject, anchor);
      }
    }),
  );
};

void _open(
  BuildContext context,
  WidgetRef ref,
  ItemMenuSubject subject,
  Rect anchor,
) {
  late final AreaRoute<void> route;
  final menu = ref.listenManual(itemMenuStateProvider(subject), (_, state) {
    // The state may change while the tree is built, when no route may close.
    if (state.isOpen) return;
    scheduleMicrotask(() {
      if (route.isActive) route.cancelNow();
    });
  });

  final area = PageFrameScope.panelAreaOf(context);
  Widget buildMenu(BuildContext _) => ItemMenu(subject);
  route = menu.read().isAnchored
      ? AnchoredRoute(area: area, anchor: anchor, builder: buildMenu)
      : PanelRoute(area: area, place: .bottom, builder: buildMenu);
  unawaited(
    route.openFrom(context).then((_) {
      // Closed with the widget of [ref], when the whole app is gone.
      if (menu.closed) return;
      if (menu.read().isOpen) {
        ref.read(itemMenuCommandsProvider(subject)).pressDismiss();
      }
      menu.close();
    }),
  );
}

/// What can be done with [subject], one row for each action of its menu:
/// '+ Queue' and 'Play next' share one, and an action that is off says why in a
/// second line. The head names the item, in a sheet beside its cover, which is
/// round for an artist. Until the item is read there is no head.
///
/// It is a [Menu] or a [Sheet], as its state says.
class ItemMenu extends ConsumerWidget {
  const ItemMenu(this.subject, {super.key});

  final ItemMenuSubject subject;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ItemMenuState(:head, :actions, :isAnchored) = ref.watch(
      itemMenuStateProvider(subject),
    );
    final commands = ref.watch(itemMenuCommandsProvider(subject));
    final name = head?.title ?? 'More actions';
    final items = [
      if (head != null)
        MenuHeader(
          cover: isAnchored ? null : Cover(head.coverArtId, shape: _coverShape),
          title: head.title,
          subtitle: head.subtitle,
        ),
      ..._rowsOf(actions, commands),
    ];
    return isAnchored
        ? Menu(name: name, items: items)
        : Sheet(name: name, child: MenuItems(items));
  }

  CoverShape get _coverShape => switch (subject.scope) {
    ArtistScope() => .round,
    AlbumScope() || TrackScope() || TracksScope() => .square,
  };
}

List<MenuItem> _rowsOf(List<ItemAction> actions, ItemMenuCommands commands) {
  final rows = <ItemActionKind, MenuItem>{
    for (final action in actions) action.kind: _rowFor(action, commands),
  };
  if ((rows[ItemActionKind.addToQueue], rows[ItemActionKind.playNext]) case (
    final MenuAction toQueue,
    final MenuAction playNext,
  )) {
    rows
      ..[ItemActionKind.playNext] = MenuSplit(toQueue, playNext)
      ..remove(ItemActionKind.addToQueue);
  }
  return [...rows.values];
}

MenuAction _rowFor(ItemAction action, ItemMenuCommands commands) {
  final ItemAction(:kind, :label, :isOff, :offReason) = action;
  final (sign, :isDestructive) = _lookOf(kind);
  return MenuAction(
    sign: sign,
    label: label,
    isDestructive: isDestructive,
    enabled: !isOff,
    disabledBecause: offReason,
    onTap: () => commands.pressAction(kind),
  );
}

(OsmlSign, {bool isDestructive}) _lookOf(ItemActionKind kind) => switch (kind) {
  .play => (.play, isDestructive: false),
  .shuffle => (.shuffle, isDestructive: false),
  .playNext => (.playNext, isDestructive: false),
  .addToQueue => (.queue, isDestructive: false),
  .goToAlbum => (.album, isDestructive: false),
  .goToArtist => (.artist, isDestructive: false),
  .download || .downloadAgain => (.download, isDestructive: false),
  .deleteDownload || .deleteDamagedFile => (.close, isDestructive: true),
  .getInfo => (.info, isDestructive: false),
  .convert => (.convert, isDestructive: false),
  .cancelConversion || .removeFromQueue => (.close, isDestructive: false),
};
