import 'package:flutter/widgets.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// A class of widths, by the width it begins at.
@immutable
class OsmlWidthClass {
  @visibleForTesting
  const OsmlWidthClass({required double from}) : _from = from;

  static const compact = OsmlWidthClass(from: 0);
  static const medium = OsmlWidthClass(from: 600);
  static const wide = OsmlWidthClass(from: 1000);

  /// Every class, the narrowest first.
  static const values = [compact, medium, wide];

  final double _from;
}

/// The room at the sides of a page.
abstract final class PageMargins {
  /// On compact and medium. A text begins 2 pixels further in than a frame or a
  /// rule.
  static const compact = EdgeInsets.only(
    left: _compactSide + 2,
    right: _compactSide,
  );
  static const compactFrames = EdgeInsets.symmetric(horizontal: _compactSide);

  /// Of a line on compact that begins with the button that leaves the page.
  static const compactAtExit = EdgeInsets.only(left: 10, right: _compactSide);

  /// Of such a line that ends with a button that is no nearer to the edge.
  static const compactBetweenButtons = EdgeInsets.symmetric(horizontal: 10);

  static const wide = EdgeInsets.symmetric(horizontal: 40);

  static const _compactSide = 16.0;
}

/// How much room a page is laid out for: `layout.atLeast(.wide)`,
/// `layout.responsive(compact: 2, wide: 6)`.
@immutable
class OsmlLayout {
  const OsmlLayout._(this._widthClass, this._table);

  /// The layout for the widest class of [table] that begins at [width] or
  /// below. [table] is in order, the narrowest class first and beginning at 0.
  @visibleForTesting
  factory OsmlLayout.forWidth(
    double width, {
    List<OsmlWidthClass> table = OsmlWidthClass.values,
  }) => OsmlLayout._(
    table.lastWhere((widthClass) => widthClass._from <= width),
    table,
  );

  final OsmlWidthClass _widthClass;
  final List<OsmlWidthClass> _table;

  /// Whether the class of this layout is [widthClass] or a wider one.
  bool atLeast(OsmlWidthClass widthClass) {
    assert(
      _table.contains(widthClass),
      'This width class is not in the table.',
    );
    return _widthClass._from >= widthClass._from;
  }

  /// The value given for the class of this layout, or else for the nearest
  /// narrower class that has one.
  T responsive<T extends Object>({required T compact, T? medium, T? wide}) =>
      (atLeast(.wide) ? wide : null) ??
      (atLeast(.medium) ? medium : null) ??
      compact;
}

/// Builds with the layout of the nearest [OsmlLayoutBuilder] above. The
/// outermost one takes it from the width it is given, so everything in a frame
/// has the frame's layout, however narrow its own place is.
class OsmlLayoutBuilder extends StatelessWidget {
  const OsmlLayoutBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, OsmlLayout layout) builder;

  @override
  Widget build(BuildContext context) {
    final inherited = context
        .dependOnInheritedWidgetOfExactType<_InheritedLayout>();
    if (inherited != null) return builder(context, inherited.layout);
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = OsmlLayout.forWidth(constraints.maxWidth);
        return _InheritedLayout(
          layout: layout,
          child: builder(context, layout),
        );
      },
    );
  }
}

class _InheritedLayout extends InheritedWidget {
  const _InheritedLayout({required this.layout, required super.child});

  final OsmlLayout layout;

  @override
  bool updateShouldNotify(_InheritedLayout oldWidget) =>
      layout._widthClass != oldWidget.layout._widthClass;
}
