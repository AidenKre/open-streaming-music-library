import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// [child] on the ground of [tokens].
Widget onGround(OsmlTokens tokens, Widget child) => OsmlTheme(
  tokens: tokens,
  child: ColoredBox(color: tokens.color(.background), child: child),
);

/// An app that shows [child] on the ground of [tokens] and moves the focus by
/// key. Every route has the theme. It has nothing of Material.
Widget osmlApp(OsmlTokens tokens, Widget child) => WidgetsApp(
  color: tokens.color(.background),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (_, navigator) => OsmlTheme(tokens: tokens, child: navigator!),
  home: ColoredBox(color: tokens.color(.background), child: child),
);
