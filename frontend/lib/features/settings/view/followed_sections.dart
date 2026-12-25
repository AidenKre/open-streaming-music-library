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
/// scrolled, for it may be too near the end to come up to the top.
///
/// The sections that have a key are all built, and their places are counted
/// from the uppermost one.
class FollowedSections extends StatefulWidget {
  const FollowedSections({
    super.key,
    required this.shown,
    required this.onShowAll,
    required this.builder,
  });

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

class _FollowedSectionsState extends State<FollowedSections> {
  final _keys = {
    for (final section in SettingsSection.values) section: GlobalKey(),
  };

  late List<SettingsSection> _names = widget.shown ?? const [];
  late SettingsSection? _marked = widget.shown?.firstOrNull;

  _Goal? _goal;
  bool _isGliding = false;

  /// Was pressed during a search, which is about to end.
  SettingsSection? _awaited;

  @override
  void didUpdateWidget(FollowedSections oldWidget) {
    super.didUpdateWidget(oldWidget);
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
      return _goTo(awaited);
    }
    final marked = _keepsGoal ? _goal!.section : _sectionAtTop;
    if (marked != _marked) setState(() => _marked = marked);
  }

  bool get _keepsGoal {
    final goal = _goal;
    if (goal == null || !_names.contains(goal.section)) return false;
    return _isGliding || ((_scroll?.pixels ?? 0) - goal.offset).abs() < 1;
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

  void _goTo(SettingsSection section) {
    if (widget.shown == null) {
      _awaited = section;
      return widget.onShowAll();
    }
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
    if (goal.offset == here) return;
    if (OsmlMotion.allowedOf(context)) {
      unawaited(_glideTo(goal, scroll!));
    } else {
      scroll!.jumpTo(goal.offset);
    }
  }

  Future<void> _glideTo(_Goal goal, ScrollPosition scroll) async {
    _isGliding = true;
    // Returns too when something else moves the page.
    await scroll.animateTo(
      goal.offset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    if (goal != _goal) return;
    _isGliding = false;
    _follow();
  }

  @override
  Widget build(BuildContext context) => NotificationListener(
    onNotification: _scrolled,
    child: widget.builder(context, (
      names: _names,
      marked: widget.shown == null ? null : _marked,
      keyOf: (section) => _keys[section]!,
      goTo: _goTo,
    )),
  );
}
