import 'package:flutter/widgets.dart';

import 'page_frame_scope.dart';
import 'panel_area.dart';

/// Where a panel stands, and with it what it leaves clear of the bar and how
/// the page behind it shows.
enum PanelPlace {
  /// In the middle of what the bar with its tabs leaves free, over a blurred
  /// page.
  centred,

  /// Down on the tabs, over the rest of the bar and a sharp page, which is
  /// dimmed a little less in the dark theme.
  bottom,
}

/// A panel over the page, above a scrim that dims it: a sheet or a dialog. It
/// belongs on the root navigator, above the frame.
///
/// It is in [area] for as long as it is open. Scrim and panel end at the top
/// edge of what [place] leaves clear of the [PanelArea.clearHeights], and
/// follow it. Below that edge everything takes presses and is read by a screen
/// reader as if no panel were open; where nothing is left clear, the scrim
/// covers the whole window. Above it a screen reader finds only the top panel.
///
/// Back, Escape, a press on the scrim and the dismiss of a screen reader cancel
/// the panel: it closes with null. While a [PopScope] in it forbids that, they
/// and [PanelArea.close] leave it open. A panel that is closing still takes the
/// presses on its scrim, so a second one reaches nothing behind it.
///
/// The keyboard focus stays in the panel, and a key that nothing in it uses
/// goes on to the handlers above the navigator. When the panel has gone, the
/// focus is where it was before, or on the page when that part is gone.
class PanelRoute<T> extends PopupRoute<T> {
  PanelRoute({
    required this.area,
    this.place = PanelPlace.centred,
    required this.builder,
  });

  final PanelArea area;
  final PanelPlace place;

  /// Builds the panel, which gets at most the room that the bar, the safe area
  /// and the on-screen keyboard leave free, and may be smaller. Below it the
  /// layout is that of the window, the text scale is capped, and a panel that
  /// it opens is in the same [area].
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => throw UnimplementedError();

  @override
  bool get barrierDismissible => throw UnimplementedError();

  @override
  String? get barrierLabel => throw UnimplementedError();

  @override
  Duration get transitionDuration => throw UnimplementedError();

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => throw UnimplementedError();
}

/// Opens a [PanelRoute] on the root navigator, in the [PanelArea] of the page
/// that [context] is in, and gives what the panel is closed with: null when it
/// is cancelled or removed.
Future<T?> showPanel<T>(
  BuildContext context, {
  PanelPlace place = PanelPlace.centred,
  required WidgetBuilder builder,
}) => Navigator.of(context, rootNavigator: true).push(
  PanelRoute<T>(
    area: PageFrameScope.panelAreaOf(context),
    place: place,
    builder: builder,
  ),
);
