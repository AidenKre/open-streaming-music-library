import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;

/// What the user, or Home around the rails, can do with the suggestions. A
/// command for a row that is not shown does nothing. So does one that plays or
/// queues while another of these is under way. A row that cannot play now is
/// not queued, and a tap on it says why it does not play.
abstract interface class SuggestionsCommands {
  /// Whether Home is what the user sees. Coming back to it does what
  /// [takeNewPicks] does. While it is away nothing is read, and the rails keep
  /// what they show.
  void setHomeVisible(bool visible);

  /// Gives the rails the Downloaded filter of Home. With another one they take
  /// new picks, at once or when Home comes back.
  void setDownloadedOnly(bool value);

  /// Takes new picks for every rail, without a sync. The rows stay until the
  /// new ones are there. Does nothing while Home is away.
  void takeNewPicks();

  /// Reads again the rails that could not be read.
  void retry();

  /// Plays the one track [id]. Its row stays where it is.
  void tapRow(SuggestionRail rail, String id);

  /// Opens the item menu of the row [id] at [anchor].
  void longPressRow(SuggestionRail rail, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void rightClickRow(SuggestionRail rail, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void pressRowMore(SuggestionRail rail, String id, Rect anchor);

  /// Play next or Add to queue for the row [id], which it offers while the
  /// pointer is over it. Any other [action] does nothing.
  void pressRowAction(SuggestionRail rail, String id, ItemActionKind action);
}
