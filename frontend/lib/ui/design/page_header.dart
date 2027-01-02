import 'package:flutter/widgets.dart';

import 'button.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'page_first_line.dart';
import 'page_head_line.dart';
import 'page_spec.dart';
import 'page_title_block.dart';
import 'refresh_button.dart';
import 'rule.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Keep the state of the parts that have another place on a wide layout, such
/// as what is being typed.
class PageHeaderKeys {
  final tabs = GlobalKey();
  final search = GlobalKey();
  final sort = GlobalKey();
}

/// A line of the header, with the room below it.
typedef _Line = ({Widget line, bool hasTools});

/// The room around the first line. The next line begins at `height`, or that
/// much lower where the title does not fit on the first.
typedef _FirstRoom = ({double left, double top, double height});

/// Puts the parts of a [PageSpec] on the lines of a header.
///
/// A line has the [headLineRoom] and is 4 pixels apart from the next.
class PageHeader {
  PageHeader(
    this._spec, {
    required this.isWide,
    required this.bell,
    required this.onExit,
    required this.keys,
  });

  /// Whether [buttons] have room as the [PageSpec.headerButtons] of a page with
  /// a compact [layout], as wide as the window, beside a bell where it
  /// [hasBell] and with the title on a line of its own. The [context] is below
  /// an [OsmlTextScaleCap].
  static bool hasRoomFor(
    List<Button> buttons,
    BuildContext context,
    OsmlLayout layout, {
    required PageExit exit,
    bool hasBell = true,
  }) {
    final margins = PageMargins.compactAtExit.horizontal;
    final back = Button(label: exit.label, sign: exit.sign, onTap: () {});
    // The place of the title is empty there, but has its own gap.
    const title = 0.0;
    final needed = PageFirstLine.widthOf([
      back.widthAt(context, layout),
      title,
      for (final button in buttons) button.widthAt(context, layout),
      hasBell ? _bellWidth * textScaleOf(context) : 0,
    ]);
    final window = MediaQuery.sizeOf(context).width;
    final safeAreas = MediaQuery.paddingOf(context).horizontal;
    return margins + needed <= window - safeAreas;
  }

  static const _bellWidth = 64.0;

  /// Where the first tab begins on compact. Its words stand further in.
  static const _compactTabsLeft = 12.0;

  /// How far after the edge of the first tab its words begin on wide.
  static const _beforeTabWords = 12.0;

  final PageSpec _spec;
  final bool isWide;

  /// The bell of the frame, at the far right of the first line.
  final Widget? bell;
  final VoidCallback onExit;
  final PageHeaderKeys keys;

  /// The lines in three parts: those before the tools, those with tools where
  /// [PageTools.stays] says that they stay, and those after them. Without such
  /// tools all lines are in the first, but for a first line that stays.
  ({List<Widget> above, List<Widget> staying, List<Widget> below}) get parts {
    final all = [...(isWide ? _wideLines : _compactLines)];
    if (_firstLineStays) {
      return (
        above: const [],
        staying: [all.first.line],
        below: [for (final (:line, hasTools: _) in all.skip(1)) line],
      );
    }
    final lines = [
      for (final (index, (:line, hasTools: _)) in all.indexed)
        Padding(
          padding: EdgeInsets.only(bottom: index == all.length - 1 ? 2 : 0),
          child: line,
        ),
    ];
    final stays = _spec.tools?.stays ?? false;
    final first = stays ? all.indexWhere((line) => line.hasTools) : -1;
    if (first < 0) return (above: lines, staying: const [], below: const []);
    final end = all.lastIndexWhere((line) => line.hasTools) + 1;
    return (
      above: lines.sublist(0, first),
      staying: lines.sublist(first, end),
      below: lines.sublist(end),
    );
  }

  bool get _firstLineStays => _spec.firstLineStays && !isWide;

  PageTitle? get _title => _spec.title;
  Widget? get _tabs => _keyed(_spec.tools?.tabs, keys.tabs);
  Widget? get _search => _keyed(_spec.tools?.search, keys.search);
  Widget? get _sort => _keyed(_spec.tools?.sort, keys.sort);

  static Widget? _keyed(Widget? part, GlobalKey key) =>
      part == null ? null : KeyedSubtree(key: key, child: part);

  RefreshButton? _refreshAt(RefreshPlace place) =>
      _spec.refreshPlace == place ? _spec.refresh : null;

  bool get _titleIsFirst => switch (_title) {
    null => false,
    PageTitle(:final isBesideExit) =>
      isWide || _spec.exit == null || isBesideExit,
  };

  /// Whether the tabs and the search stand on the line of the title.
  bool get _toolsAreBesideTitle =>
      isWide && _spec.exit == null && (_tabs ?? _search) != null;

  /// Whether the line below the title says how much the list holds, and so
  /// stands nearer to that.
  bool get _hasListLine =>
      _title?.lineBelow != null &&
      _spec.exit == null &&
      _spec.tools != null &&
      (!isWide || _tabs != null);

  Iterable<_Line> get _titleLines sync* {
    if (_hasFirstLine) yield (line: _firstLine, hasTools: _toolsAreBesideTitle);
    if (_title != null && !_titleIsFirst) {
      yield (line: _ownTitleLine, hasTools: false);
    }
    if (_title?.lineBelow case final line? when !_hasListLine) {
      yield (line: _lineBelow(line), hasTools: false);
    }
  }

  Iterable<_Line> get _compactLines sync* {
    yield* _titleLines;
    if (_spec.actions.isNotEmpty) {
      yield (line: _line(_row(_spec.actions)), hasTools: false);
    }
    final reachesEdges = _spec.tools?.sortReachesEdges ?? false;
    const frames = PageMargins.compactFrames;
    for (final (part, margins) in [
      (_tabs, frames.copyWith(left: _compactTabsLeft)),
      (_search, frames),
      (_sort, reachesEdges ? EdgeInsets.zero : frames),
    ]) {
      if (part == null) continue;
      final line = Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: InHeadLine(child: part),
      );
      yield (line: _line(line, margins: margins), hasTools: true);
    }
    if (_spec.select != null || _hasListLine) {
      final line = Row(
        spacing: 8,
        children: [
          Expanded(
            child: _hasListLine
                ? _MutedLine(_title!.lineBelow!)
                : const SizedBox.shrink(),
          ),
          ..._selectParts,
        ],
      );
      yield (line: _line(line), hasTools: false);
    }
  }

  Iterable<_Line> get _wideLines sync* {
    yield* _titleLines;
    if (!_toolsAreBesideTitle && (_tabs ?? _search) != null) {
      final line = Row(
        spacing: 8,
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              heightFactor: 1,
              child: _tabs,
            ),
          ),
          ?_wideSearch,
        ],
      );
      yield (line: _line(line), hasTools: true);
    }
    final hasRule = _spec.tools != null || _spec.select != null;
    final buttons = [..._spec.actions, ?_sort];
    if (buttons.isNotEmpty || _spec.select != null) {
      final line = Row(
        spacing: 8,
        children: [
          Expanded(child: _row(buttons)),
          ..._selectParts,
        ],
      );
      yield (
        line: hasRule
            ? Column(children: [_line(line, after: 0), _rule])
            : _line(line),
        hasTools: _sort != null,
      );
    } else if (hasRule) {
      yield (line: _rule, hasTools: true);
    }
  }

  static const _rule = Padding(
    padding: PageMargins.wide,
    child: Rule(color: .borderStrong, seed: 14),
  );

  EdgeInsets get _margins => isWide ? PageMargins.wide : PageMargins.compact;

  Widget _line(Widget child, {EdgeInsets? margins, double after = 4}) =>
      Padding(
        padding: (margins ?? _margins).copyWith(bottom: after),
        child: ConstrainedBox(constraints: headLineRoom, child: child),
      );

  Widget _row(List<Widget> parts) => Wrap(
    spacing: isWide ? 14 : 12,
    runSpacing: 4,
    children: [for (final part in parts) InHeadLine(child: part)],
  );

  List<Widget> get _selectParts => [
    if (_spec.select case final select?)
      for (final button in [?_refreshAt(.besideSelect), select])
        InHeadLine(child: button),
  ];

  Widget? get _wideSearch => switch (_search) {
    null => null,
    final search => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 228),
      child: search,
    ),
  };

  // The first line.

  Widget? get _leading => isWide ? null : _spec.leading;

  List<Widget> get _rightParts => [
    for (final button in _spec.headerButtons) InHeadLine(child: button),
    if (bell case final bell?) InHeadLine(child: bell),
  ];

  bool get _hasFirstLine =>
      _titleIsFirst ||
      _spec.exit != null ||
      _leading != null ||
      _toolsAreBesideTitle ||
      _rightParts.isNotEmpty ||
      (_title == null && _spec.tonerPatch != null);

  _FirstRoom get _firstRoom => switch (isWide) {
    true when _spec.exit != null => (left: _margins.left, top: 6, height: 64),
    // With the line below the tabs it is as high as another first line.
    true when _title != null && _tabs != null => (
      left: _margins.left,
      top: 0,
      height: 56,
    ),
    true => (
      left: _margins.left - (_title == null ? _beforeTabWords : 0),
      top: 4,
      height: 60,
    ),
    false when _spec.exit != null => (
      left: PageMargins.compactAtExit.left,
      top: 2,
      // One that stays ends at its buttons, so that it covers little.
      height: _firstLineStays ? 0 : 56,
    ),
    false when _leading != null => (
      left: PageMargins.compactFrames.left,
      top: 4,
      height: 56,
    ),
    false => (left: _margins.left, top: 6, height: 60),
  };

  /// The room between the exit button and the title, besides that between any
  /// two buttons.
  double get _titleIndent {
    if (_spec.exit == null || !_titleIsFirst) return 0;
    return isWide ? 14 : exitToTitle.left;
  }

  Widget get _firstLine {
    final (:left, :top, :height) = _firstRoom;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Padding(
        padding: EdgeInsets.only(
          left: left,
          right: _firstLineStays
              ? PageMargins.compactBetweenButtons.right
              : _margins.right,
        ),
        child: PageFirstLine(
          measures: (
            top: top,
            indent: _titleIndent,
            ownLineLeft: _margins.left - left,
          ),
          start: [
            if (_spec.exit case final exit?)
              PageExitButton(exit, isWide: isWide, onTap: onExit),
            if (_leading case final leading?) InHeadLine(child: leading),
          ],
          title: _titleBlock(top: top),
          end: _rightParts,
        ),
      ),
    );
  }

  /// Only a compact page has it.
  Widget get _ownTitleLine => Padding(
    padding: PageMargins.compact.copyWith(bottom: 4),
    child: _titleBlock(),
  );

  /// The title, on the first line when that begins at [top], or else on a line
  /// of its own.
  Widget _titleBlock({double? top}) {
    final isFirst = top != null;
    final hasTitle = !isFirst || _titleIsFirst;
    final tools = _toolsAreBesideTitle ? _titleTools : null;
    final next = [if (isFirst) ..._rightParts, ?tools?.search];
    return PageTitleBlock(
      place: (
        isWide: isWide,
        isFirst: isFirst,
        top: top ?? 0,
        isAfterExit: isFirst && _spec.exit != null,
        rightMargin: next.isEmpty ? _margins.right : null,
      ),
      title: hasTitle ? _title : null,
      refresh: hasTitle ? _refreshAt(.afterTitle) : null,
      tools: tools,
      patch: hasTitle || _title == null ? _spec.tonerPatch : null,
    );
  }

  TitleTools get _titleTools => (
    tabs: switch (_tabs) {
      null => null,
      final tabs => InHeadLine(child: tabs),
    },
    tabsLine: _hasListLine ? _MutedLine(_title!.lineBelow!) : null,
    search: _wideSearch,
  );

  /// The line below the name of a page.
  Widget _lineBelow(String line) => Padding(
    padding: isWide
        ? _margins.copyWith(
            left: _margins.left + (_spec.exit == null ? 0 : 8),
            top: 14.5,
            bottom: 8,
          )
        : _margins.copyWith(bottom: 8),
    child: _MutedLine(line, step: isWide ? .body : .detail),
  );
}

/// What a page or its list holds: '23 albums · newest first'.
class _MutedLine extends StatelessWidget {
  const _MutedLine(this.line, {this.step = .detail});

  final String line;
  final OsmlType step;

  @override
  Widget build(BuildContext context) => Text(
    line,
    style: context.osml
        .type(step)
        .copyWith(color: context.osml.color(.textMuted)),
  );
}
