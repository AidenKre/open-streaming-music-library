import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'area_route.dart';
import 'osml_theme.dart';
import 'page_frame_scope.dart';
import 'panel_area.dart';
import 'tokens.dart';

/// Where a panel stands, and with it what it leaves clear of the bar and how
/// the page behind it shows.
enum PanelPlace {
  /// In the middle of what the bar with its tabs leaves free, over a blurred
  /// page.
  centred(blursPage: true, coversPlayer: false),

  /// Down on the tabs, over the rest of the bar and a sharp page, which is
  /// dimmed a little less in the dark theme.
  bottom(blursPage: false, coversPlayer: true);

  const PanelPlace({required bool blursPage, required bool coversPlayer})
    : _blursPage = blursPage,
      _coversPlayer = coversPlayer;

  final bool _blursPage;
  final bool _coversPlayer;
}

/// A panel over the page, above a scrim that dims it: a sheet or a dialog.
///
/// The panel ends at the top edge of what [place] leaves clear of the
/// [PanelArea.clearHeights], and follows it. So does the scrim, but it goes
/// down to the tabs under every panel while [PanelArea.isPlayerCovered]. Below
/// the scrim everything takes presses and is read by a screen reader as if no
/// panel were open; where nothing is left clear, it covers the whole window.
/// Above its edge a screen reader finds only the top panel, as the frame hides
/// from it what the [area] says is covered.
///
/// A press on the scrim cancels the panel as back does. A panel that is closing
/// still takes the presses on its scrim, so a second one reaches nothing behind
/// it.
class PanelRoute<T> extends AreaRoute<T> {
  PanelRoute({
    required super.area,
    this.place = PanelPlace.centred,
    required this.builder,
  }) : super(blursPage: place._blursPage, coversPlayer: place._coversPlayer);

  final PanelPlace place;

  /// Builds the panel, which gets at most the room that the bar, the safe area
  /// and the on-screen keyboard leave free, and may be smaller.
  final WidgetBuilder builder;

  @override
  Widget buildPanel(BuildContext context) => _PanelRoom(
    area: area,
    place: place,
    child: Builder(builder: builder),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation,
    child: _OverScrim(area: area, place: place, onCancel: cancel, child: child),
  );
}

/// Builds with the height that a panel in [place] leaves clear at the bottom of
/// the window.
class _ClearHeightBuilder extends StatelessWidget {
  const _ClearHeightBuilder({
    required this.area,
    required this.place,
    required this.builder,
  });

  final PanelArea area;
  final PanelPlace place;
  final Widget Function(BuildContext context, double clear) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: area.clearHeights,
    builder: (context, heights, _) => builder(context, switch (place) {
      .centred => heights.bar,
      .bottom => heights.tabs,
    }),
  );
}

/// [child] with the scrim behind it.
class _OverScrim extends StatelessWidget {
  const _OverScrim({
    required this.area,
    required this.place,
    required this.onCancel,
    required this.child,
  });

  final PanelArea area;
  final PanelPlace place;
  final VoidCallback onCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isTop = ModalRoute.isCurrentOf(context) ?? true;
    final OsmlColor color = switch (place) {
      .centred => .scrim,
      .bottom => .bottomSheetScrim,
    };

    return Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder(
          valueListenable: area.isPlayerCovered,
          builder: (_, isCovered, _) => _ClearHeightBuilder(
            area: area,
            place: isCovered ? .bottom : place,
            builder: (context, clear) => Padding(
              padding: EdgeInsets.only(bottom: clear),
              // With a bar the frame hides what is covered of it and of the
              // page, and the rest of the bar is read.
              child: BlockSemantics(
                blocking: isTop && clear == 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: onCancel,
                  child: ColoredBox(color: context.osml.color(color)),
                ),
              ),
            ),
          ),
        ),
        ExcludeSemantics(
          excluding: !isTop,
          // A panel reaches below the scrim of one above it that is in another
          // area and leaves more clear.
          child: IgnorePointer(ignoring: !isTop, child: child),
        ),
      ],
    );
  }
}

/// Gives [child] the room that is free, and puts it in its [place] there.
class _PanelRoom extends StatelessWidget {
  const _PanelRoom({
    required this.area,
    required this.place,
    required this.child,
  });

  final PanelArea area;
  final PanelPlace place;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.of(context);
    final safe = window.padding;

    return _ClearHeightBuilder(
      area: area,
      place: place,
      builder: (_, clear) => Padding(
        padding: safe.copyWith(
          bottom: [
            clear,
            safe.bottom,
            window.viewInsets.bottom,
          ].reduce(math.max),
        ),
        child: MediaQuery(
          data: window
              .removePadding(
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
              )
              .removeViewInsets(removeBottom: true),
          child: Align(
            alignment: switch (place) {
              .centred => Alignment.center,
              .bottom => Alignment.bottomCenter,
            },
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Opens a [PanelRoute] on the root navigator, in the [PanelArea] of the page
/// that [context] is in, and gives what the panel is closed with: null when it
/// is cancelled or removed.
Future<T?> showPanel<T>(
  BuildContext context, {
  PanelPlace place = PanelPlace.centred,
  required WidgetBuilder builder,
}) => PanelRoute<T>(
  area: PageFrameScope.panelAreaOf(context),
  place: place,
  builder: builder,
).openFrom(context);
