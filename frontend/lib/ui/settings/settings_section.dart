import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

/// A titled Settings section with its rows in display order; hidden when none
/// of them is available.
@immutable
class SettingsSection {
  const SettingsSection({
    required this.id,
    required this.title,
    required this.rows,
  });

  final String id;
  final String title;
  final List<SettingsRow> rows;
}

/// One row of a section. [isAvailable] (null = always) lets a row react to
/// capabilities or session state. Rows that open a page navigate through
/// `askForDestination`, or `openSession` where the page is not yet a
/// destination of the app.
@immutable
class SettingsRow {
  const SettingsRow({required this.build, this.isAvailable});

  final WidgetBuilder build;
  final ProviderListenable<bool>? isAvailable;
}
