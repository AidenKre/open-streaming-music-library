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

  /// The margins of the first line of a compact page with a [PageSpec.exit].
  static const _compactExitMargins = (left: 10.0, right: 16.0);

  /// Whether [buttons] have room as the [PageSpec.headerButtons] of a page with
  /// a compact [layout], as wide as the window, with a bell that is [bellWidth]
  /// wide and the title on a line of its own. The [context] is below an
  /// [OsmlTextScaleCap].
  static bool hasRoomFor(
    List<Button> buttons,
    BuildContext context,
    OsmlLayout layout, {
    required PageExit exit,
    required double bellWidth,
  }) {
    final (:left, :right) = _compactExitMargins;
    final back = Button(label: exit.label, sign: exit.sign, onTap: () {});
    // The place of the title is empty there, but has its own gap.
    const title = 0.0;
    final needed = PageFirstLine.widthOf([
      back.widthAt(context, layout),
      title,
      for (final button in buttons) button.widthAt(context, layout),
      bellWidth,
    ]);
    final window = MediaQuery.sizeOf(context).width;
    final safeAreas = MediaQuery.paddingOf(context).horizontal;
    return left + needed + right <= window - safeAreas;
  }

  final PageSpec _spec;
  final bool isWide;

  /// The bell of the frame, at the far right of the first line.
  final Widget? bell;
  final VoidCallback onExit;
  final PageHeaderKeys keys;

  /// The lines in three parts: those before the tools, those with tools where
  /// [PageTools.stays] says that they stay, and those after them. Without such
  /// tools all lines are in the first.
  ({List<Widget> above, List<Widget> staying, List<Widget> below}) get parts {
    final all = [...(isWide ? _wideLines : _compactLines)];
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
    PageTitle(:final kind, :final isBesideExit) =>
      !kind.hasOwnLine && (isWide || _spec.exit == null || isBesideExit),
  };

  /// Whether the tabs and the search stand on the line of the title.
  bool get _toolsAreBesideTitle =>
      isWide && _spec.exit == null && (_tabs ?? _search) != null;

  bool get _firstLineHasTools =>
      _toolsAreBesideTitle && (_titleIsFirst || _title == null);

  /// Whether the line below the title says how much the list holds, and so
  /// stands nearer to that.
  bool get _hasListLine =>
      _title?.lineBelow != null &&
      _spec.exit == null &&
      _spec.tools != null &&
      (!isWide || _tabs != null);

  Iterable<_Line> get _titleLines sync* {
    if (_hasFirstLine) yield (line: _firstLine, hasTools: _firstLineHasTools);
    if (_title case final title? when !_titleIsFirst) {
      yield (line: _ownTitleLine, hasTools: _toolsAreBesideTitle);
      if (title.kind.hasOwnLine) return;
    }
    if (_title?.lineBelow case final line?
        when !_title!.kind.hasOwnLine && !_hasListLine) {
      yield (line: _lineBelow(line), hasTools: false);
    }
  }

  Iterable<_Line> get _compactLines sync* {
    yield* _titleLines;
    if (_spec.actions.isNotEmpty) {
      yield (line: _line(_row(_spec.actions), left: 18), hasTools: false);
    }
    final reachesEdges = _spec.tools?.sortReachesEdges ?? false;
    for (final (part, left, right) in [
      (_tabs, 12.0, _right),
      (_search, 16.0, _right),
      if (reachesEdges) (_sort, 0.0, 0.0) else (_sort, 16.0, _right),
    ]) {
      if (part == null) continue;
      final line = Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: InHeadLine(child: part),
      );
      yield (line: _line(line, left: left, right: right), hasTools: true);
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
      yield (line: _line(line, left: 18), hasTools: false);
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
    padding: EdgeInsets.symmetric(horizontal: 40),
    child: Rule(color: .borderStrong, seed: 14),
  );

  double get _right => isWide ? 40 : _compactExitMargins.right;

  Widget _line(Widget child, {double? left, double? right, double after = 4}) =>
      Padding(
        padding: EdgeInsets.only(
          left: left ?? 40,
          right: right ?? _right,
          bottom: after,
        ),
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
      _firstLineHasTools ||
      _rightParts.isNotEmpty ||
      (_title == null && _spec.tonerPatch != null);

  _FirstRoom get _firstRoom => switch (isWide) {
    true when _spec.exit != null => (left: 40, top: 6, height: 64),
    // With the line below the tabs it is as high as another first line.
    true when _title != null && _tabs != null => (left: 40, top: 0, height: 56),
    // The words of the tabs begin 12 pixels after their edge.
    true => (left: _title == null ? 28 : 40, top: 4, height: 60),
    false when _spec.exit != null => (
      left: _compactExitMargins.left,
      top: 2,
      height: 56,
    ),
    false when _leading != null => (left: 16, top: 4, height: 56),
    false => (left: 18, top: 6, height: 60),
  };

  /// Where a title begins on a line of its own.
  double get _titleLeft => isWide ? 40 : 18;

  /// The room between the exit button and the title, besides that between any
  /// two buttons.
  double get _titleIndent {
    if (_spec.exit == null || !_titleIsFirst) return 0;
    return isWide ? 14 : 28;
  }

  Widget get _firstLine {
    final (:left, :top, :height) = _firstRoom;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Padding(
        padding: EdgeInsets.only(left: left, right: _right),
        child: PageFirstLine(
          measures: (
            top: top,
            indent: _titleIndent,
            ownLineLeft: _titleLeft - left,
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

  Widget get _ownTitleLine => Padding(
    padding: EdgeInsets.only(
      left: _titleLeft,
      right: _right,
      bottom: isWide ? 8 : 4,
    ),
    child: _titleBlock(),
  );

  /// The title, on the first line when that begins at [top], or else on a line
  /// of its own.
  Widget _titleBlock({double? top}) {
    final isFirst = top != null;
    final hasTitle = !isFirst || _titleIsFirst;
    final hasTools = isFirst ? _firstLineHasTools : _toolsAreBesideTitle;
    final tools = hasTools ? _titleTools : null;
    final next = [if (isFirst) ..._rightParts, ?tools?.search];
    return PageTitleBlock(
      place: (
        isWide: isWide,
        isFirst: isFirst,
        top: top ?? 0,
        isAfterExit: isFirst && _spec.exit != null,
        rightMargin: next.isEmpty ? _right : null,
      ),
      title: hasTitle ? _title : null,
      refresh: hasTitle ? _refreshAt(.afterTitle) : null,
      tools: tools,
      patch: hasTitle || _title == null ? _spec.tonerPatch : null,
      showsLineBelow: (_title?.kind.hasOwnLine ?? false) && !_hasListLine,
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
        ? EdgeInsets.fromLTRB(_spec.exit == null ? 40 : 48, 14.5, _right, 8)
        : EdgeInsets.fromLTRB(18, 0, _right, 8),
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
