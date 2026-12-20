import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Gives [tokens] to the widgets below it.
class OsmlTheme extends InheritedWidget {
  const OsmlTheme({super.key, required this.tokens, required super.child});

  final OsmlTokens tokens;

  /// The tokens of the nearest [OsmlTheme]; [context] rebuilds when they
  /// change. Throws a [FlutterError] when there is none above.
  static OsmlTokens of(BuildContext context) => throw UnimplementedError();

  @override
  bool updateShouldNotify(OsmlTheme oldWidget) => throw UnimplementedError();
}

extension OsmlThemeContext on BuildContext {
  /// [OsmlTheme.of] this context.
  OsmlTokens get osml => throw UnimplementedError();
}
