import 'package:flutter/widgets.dart';

/// A class of widths, by the width it begins at.
@immutable
class OsmlWidthClass {
  const OsmlWidthClass({required double from});

  static const compact = OsmlWidthClass(from: 0);
  static const medium = OsmlWidthClass(from: 600);
  static const wide = OsmlWidthClass(from: 1000);

  /// Every class, the narrowest first.
  static const values = [compact, medium, wide];
}

/// How much room a page is laid out for: `layout.atLeast(.wide)`,
/// `layout.responsive(compact: 2, wide: 6)`.
@immutable
class OsmlLayout {
  /// The layout for the widest class of [table] that begins at [width] or
  /// below. [table] is in order, the narrowest class first and beginning at 0.
  factory OsmlLayout.forWidth(
    double width, {
    List<OsmlWidthClass> table = OsmlWidthClass.values,
  }) => throw UnimplementedError();

  /// Whether the class of this layout is [widthClass] or a wider one.
  bool atLeast(OsmlWidthClass widthClass) => throw UnimplementedError();

  /// The value given for the class of this layout, or else for the nearest
  /// narrower class that has one.
  T responsive<T extends Object>({required T compact, T? medium, T? wide}) =>
      throw UnimplementedError();
}

/// Builds with the layout of the nearest [OsmlLayoutBuilder] above. The
/// outermost one takes it from the width it is given, so everything in a frame
/// has the frame's layout, however narrow its own place is.
class OsmlLayoutBuilder extends StatelessWidget {
  const OsmlLayoutBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, OsmlLayout layout) builder;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
