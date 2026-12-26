import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;

/// Records every command a view of the suggestions sends, for widget tests that
/// override `suggestionsCommandsProvider`.
class FakeSuggestionsCommands implements SuggestionsCommands {
  final calls = <String>[];

  /// The place given with each command that opens a menu, in order.
  final anchors = <Rect>[];

  void _menu(String call, Rect anchor) {
    anchors.add(anchor);
    calls.add(call);
  }

  @override
  void setHomeVisible(bool visible) => calls.add('home visible $visible');

  @override
  void setDownloadedOnly(bool value) => calls.add('downloaded only $value');

  @override
  void takeNewPicks() => calls.add('new picks');

  @override
  void retry() => calls.add('retry');

  @override
  void tapRow(SuggestionRail rail, String id) =>
      calls.add('tap ${rail.name} $id');

  @override
  void longPressRow(SuggestionRail rail, String id, Rect anchor) =>
      _menu('long press ${rail.name} $id', anchor);

  @override
  void rightClickRow(SuggestionRail rail, String id, Rect anchor) =>
      _menu('right click ${rail.name} $id', anchor);

  @override
  void pressRowMore(SuggestionRail rail, String id, Rect anchor) =>
      _menu('more ${rail.name} $id', anchor);

  @override
  void pressRowAction(SuggestionRail rail, String id, ItemActionKind action) =>
      calls.add('${action.name} ${rail.name} $id');
}
