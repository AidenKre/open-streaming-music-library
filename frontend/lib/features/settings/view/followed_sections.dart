import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/ui/design/motion.dart';

/// What a page needs to name its sections and to go to them.
typedef SectionPlaces = ({
  /// Those of the whole list, also during a search.
  List<SettingsSection> names,

  /// Where the page is; null during a search.
  SettingsSection? marked,

  /// The key for a section that scrolls with the page. One without its key only
  /// gets the mark when it is pressed.
  Key Function(SettingsSection section) keyOf,
  ValueChanged<SettingsSection> goTo,
});

/// Marks the section at the top of the page that [builder] makes, and scrolls
/// that page to another one.
///
/// At the end of the page the lowest section is marked, and among sections side
/// by side the first. One that was pressed keeps the mark until the page is
/// scrolled or gets another width, for it may be too near the end to come up to
/// the top.
///
/// The sections that have a key are all built, and their places are counted
/// from the uppermost one.
class FollowedSections extends StatefulWidget {
  const FollowedSections({
    super.key,
    required this.pageWidth,
    required this.shown,
    required this.onShowAll,
    required this.builder,
  });

  /// With another one the sections may stand in other places.
  final double pageWidth;

  /// The sections of the list; null while a search takes its place.
  final List<SettingsSection>? shown;

  /// Ends the search, for a section that was pressed during it.
  final VoidCallback onShowAll;

  final Widget Function(BuildContext context, SectionPlaces places) builder;

  @override
  State<FollowedSections> createState() => _FollowedSectionsState();
}

/// A section that was pressed, and the offset that the page goes to for it.
class _Goal {
  const _Goal(this.section, this.offset);

  final SettingsSection section;
  final double offset;
}

/// Moves the page to an offset, and meanwhile lets a press reach the names of
/// the sections, which scroll with the page. `animateTo` lets none through.
class _Glide extends DrivenScrollActivity {
  _Glide(ScrollPositionWithSingleContext super.scroll, {required super.to})
    : super(
        from: scroll.pixels,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        vsync: scroll.context.vsync,
      );

  @override
  bool get shouldIgnorePointer => false;
}

class _FollowedSectionsState extends State<FollowedSections> {
  final _keys = {
    for (final section in SettingsSection.values) section: GlobalKey(),
  };

  late List<SettingsSection> _names = widget.shown ?? const [];
  late SettingsSection? _marked = widget.shown?.firstOrNull;

  _Goal? _goal;

  /// Where a glide that is under way leads, null while there is none.
  _Goal? _glidingTo;

  /// Was pressed during a search, which is about to end.
  SettingsSection? _awaited;

  @override
  void didUpdateWidget(FollowedSections oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pageWidth != oldWidget.pageWidth) _goal = null;
    if (widget.shown case final shown?) {
      _names = shown;
    } else {
      _awaited = null;
    }
    // The sections are not laid out yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
  }

  /// How far each section with a key is below the uppermost one.
  Map<SettingsSection, double> get _tops {
    final tops = {
      for (final section in _names)
        if (_keys[section]!.currentContext?.findRenderObject()
            case final RenderBox box)
          section: box.localToGlobal(Offset.zero).dy,
    };
    if (tops.isEmpty) return tops;
    final uppermost = tops.values.reduce(math.min);
    return tops.map((section, top) => MapEntry(section, top - uppermost));
  }

  ScrollPosition? get _scroll {
    final context = _names
        .map((section) => _keys[section]!.currentContext)
        .nonNulls
        .firstOrNull;
    return context == null ? null : Scrollable.of(context).position;
  }

  bool _scrolled(Notification notification) {
    final isOfPage = switch (notification) {
      ScrollUpdateNotification(:final depth) ||
      ScrollMetricsNotification(:final depth) => depth == 0,
      _ => false,
    };
    if (isOfPage) _follow();
    return false;
  }

  void _follow() {
    if (!mounted || widget.shown == null) return;
    if (_awaited case final awaited? when _names.contains(awaited)) {
      _awaited = null;
      // The page stops a glide that begins with a new list.
      return _goTo(awaited, glides: false);
    }
    final marked = _keepsGoal ? _goal!.section : _sectionAtTop;
    if (marked != _marked) setState(() => _marked = marked);
  }

  bool get _keepsGoal {
    final goal = _goal;
    if (goal == null || !_names.contains(goal.section)) return false;
    return _glidingTo == goal ||
        ((_scroll?.pixels ?? 0) - goal.offset).abs() < 1;
  }

  SettingsSection? get _sectionAtTop {
    final scroll = _scroll;
    if (scroll == null) return _names.firstOrNull;
    final isAtEnd =
        scroll.maxScrollExtent > 0 &&
        scroll.pixels > scroll.maxScrollExtent - 1;
    final line = isAtEnd ? double.infinity : math.max(0, scroll.pixels) + 1;
    MapEntry<SettingsSection, double>? last;
    for (final section in _tops.entries) {
      if (section.value > line) continue;
      if (last == null || section.value > last.value) last = section;
    }
    return last?.key;
  }

  void _press(SettingsSection section) {
    if (widget.shown != null) return _goTo(section, glides: true);
    _awaited = section;
    widget.onShowAll();
  }

  void _goTo(SettingsSection section, {required bool glides}) {
    final scroll = _scroll;
    final top = _tops[section];
    final here = scroll?.pixels ?? 0;
    final goal = _Goal(
      section,
      top == null ? here : math.min(top, scroll!.maxScrollExtent),
    );
    setState(() {
      _goal = goal;
      _marked = section;
    });
    if (glides && goal.offset != here && OsmlMotion.allowedOf(context)) {
      unawaited(_glideTo(goal, scroll!));
    } else {
      _glidingTo = null;
      // Also ends a glide to another section.
      scroll?.jumpTo(goal.offset);
    }
  }

  Future<void> _glideTo(_Goal goal, ScrollPosition scroll) async {
    _glidingTo = goal;
    final glide = _Glide(
      scroll as ScrollPositionWithSingleContext,
      to: goal.offset,
    );
    scroll.beginActivity(glide);
    // Also done when something else moves the page.
    await glide.done;
    if (goal != _glidingTo) return;
    _glidingTo = null;
    _follow();
  }

  @override
  Widget build(BuildContext context) => NotificationListener(
    onNotification: _scrolled,
    child: widget.builder(context, (
      names: _names,
      marked: widget.shown == null ? null : _marked,
      keyOf: (section) => _keys[section]!,
      goTo: _press,
    )),
  );
}
