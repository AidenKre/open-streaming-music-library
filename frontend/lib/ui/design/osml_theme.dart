import 'package:flutter/widgets.dart';

import 'tokens.dart';

class OsmlTheme extends InheritedWidget {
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
  bool updateShouldNotify(OsmlTheme oldWidget) => tokens != oldWidget.tokens;
}

extension OsmlThemeContext on BuildContext {
  OsmlTokens get osml => OsmlTheme.of(this);
}
