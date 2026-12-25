import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// The look of all that is below it. A route that captures the themes of the
/// place it is opened from takes this one along.
class OsmlTheme extends InheritedTheme {
  const OsmlTheme({super.key, required this.tokens, required super.child});

  final OsmlTokens tokens;

  /// The tokens of the nearest [OsmlTheme]; [context] rebuilds when they
  /// change. Throws a [FlutterError] when there is none above.
  static OsmlTokens of(BuildContext context) {
    final theme = context.dependOnInheritedWidgetOfExactType<OsmlTheme>();
    if (theme == null) {
      throw FlutterError('No OsmlTheme above this context.');
    }
    return theme.tokens;
  }

  @override
  Widget wrap(BuildContext context, Widget child) =>
      OsmlTheme(tokens: tokens, child: child);

  @override
  bool updateShouldNotify(OsmlTheme oldWidget) => tokens != oldWidget.tokens;
}

extension OsmlThemeContext on BuildContext {
  OsmlTokens get osml => OsmlTheme.of(this);
}
