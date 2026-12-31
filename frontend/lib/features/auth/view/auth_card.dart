import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

/// The opaque sheet that a page before the app is open stands its form on,
/// with a strip of tape at each upper corner, almost level.
class AuthCard extends StatelessWidget {
  const AuthCard({
    super.key,
    this.padding = _compactPadding,
    this.minHeight = 0,
    required this.child,
  }) : _isTapedAcross = false;

  /// With its strips of tape across the corners.
  const AuthCard.tapedAcross({
    super.key,
    this.padding = _compactPadding,
    this.minHeight = 0,
    required this.child,
  }) : _isTapedAcross = true;

  /// On a sheet that fills the width of a phone.
  static const _compactPadding = EdgeInsets.fromLTRB(
    _compactSide,
    _compactTop,
    _compactSide,
    _bottom,
  );
  static const _compactSide = 20.0;
  static const _compactTop = 40.0;
  static const _bottom = 24.0;

  final EdgeInsets padding;
  final double minHeight;
  final Widget child;

  final bool _isTapedAcross;

  @override
  Widget build(BuildContext context) {
    final sheet = TornSheet(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Padding(padding: padding, child: child),
      ),
    );
    return _isTapedAcross
        ? Tape.onSheet(child: sheet)
        : Tape.onSheetTop(child: sheet);
  }
}
