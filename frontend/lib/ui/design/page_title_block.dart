import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'display.dart';
import 'osml_theme.dart';
import 'page_head_line.dart';
import 'page_spec.dart';
import 'page_title_line.dart';
import 'small_title.dart';
import 'tokens.dart';
import 'toner_patch.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Where a [PageTitleBlock] stands in the header.
typedef TitleBlockPlace = ({
  bool isWide,

  /// Whether it is a part of the first line, which has it among its buttons or
  /// below them.
  bool isFirst,

  /// How far below the top of the page it begins.
  double top,

  /// Whether a button stands left of it.
  bool isAfterExit,

  /// The room from its right edge to that of the page; null when something
  /// stands there.
  double? rightMargin,
});

/// The tools of a page that has them at its title: its tabs, the line below
/// these and its search.
typedef TitleTools = ({Widget? tabs, Widget? tabsLine, Widget? search});

/// The title of a page with the refresh button, the tools and the toner patch.
class PageTitleBlock extends StatelessWidget {
  const PageTitleBlock({
    super.key,
    required this.place,
    required this.title,
    required this.refresh,
    required this.tools,
    required this.patch,
  });

  final TitleBlockPlace place;
  final PageTitle? title;
  final Widget? refresh;
  final TitleTools? tools;
  final TonerPatch? patch;

  @override
  Widget build(BuildContext context) => PageTitleLine(
    measures: _measuresOf(context),
    parts: {
      if (title case final title?)
        .title: switch (title.kind) {
          .page => Display(title.text, step: _stepOf(title.kind)),
          .small => Semantics(header: true, child: SmallTitle(title.text)),
        },
      .refresh: ?refresh,
      .tabs: ?tools?.tabs,
      .tabsLine: ?tools?.tabsLine,
      .search: ?tools?.search,
      .patch: ?patch,
    },
  );

  OsmlType _stepOf(PageTitleKind kind) => switch (kind) {
    .page => place.isWide ? .display : .displayCompact,
    .small => .body,
  };

  TitleLineMeasures _measuresOf(BuildContext context) {
    var lineHeight = 0.0;
    if (title case final title?) {
      final style = context.osml.type(_stepOf(title.kind));
      lineHeight =
          MediaQuery.textScalerOf(context).scale(style.fontSize!) *
          style.height!;
      // As high as its letters are laid out, to stand just where the slim head
      // has it.
      if (title.kind == .small) lineHeight = lineHeight.roundToDouble();
    }
    final height = place.isFirst
        ? headLineRoom.minHeight
        : math.max(headLineRoom.minHeight, lineHeight);
    return (
      height: height,
      titleTop: (height - lineHeight) / 2 + _titleShift,
      patch: _patchPlaceIn(height),
    );
  }

  /// How far below the middle of the buttons on the first line a title stands.
  double get _titleShift {
    if (!place.isFirst) return 0;
    // As in the slim head.
    if (title?.kind == .small) return 1.5;
    if (!place.isAfterExit) return 6;
    return place.isWide ? -4 : -2;
  }

  PatchPlace _patchPlaceIn(double height) {
    final margin = place.rightMargin;
    if (patch?.corner != null) {
      // In the corner of the page itself, where nothing stands there.
      return (
        size: const Size(56, 52),
        top: place.isFirst ? -place.top : 0,
        inset: 0,
        reach: margin ?? 0,
      );
    }
    if (title == null && place.isFirst && !place.isWide) {
      // It hangs over the top of the page, a little right of its middle.
      return (
        size: const Size(150, 56),
        top: -36 - place.top,
        inset: 50,
        reach: 0,
      );
    }
    final size = place.isWide ? const Size(300, 44) : const Size(116, 30);
    return (
      size: size,
      top: place.isFirst ? 2 : (height - size.height) / 2,
      inset: place.isWide ? 60 : 0,
      reach: margin == null || place.isWide ? 0 : 4,
    );
  }
}
