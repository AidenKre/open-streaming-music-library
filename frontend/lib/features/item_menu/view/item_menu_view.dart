import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination_payloads.dart';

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
) => throw UnimplementedError();

/// What can be done with [subject], one row for each action of its menu:
/// '+ Queue' and 'Play next' share one, and an action that is off says why in a
/// second line. The head names the item, in a sheet beside its cover, which is
/// round for an artist. Until the item is read there is no head.
///
/// It is a menu or the content of a sheet, as its state says.
class ItemMenu extends ConsumerWidget {
  const ItemMenu(this.subject, {super.key});

  final ItemMenuSubject subject;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
