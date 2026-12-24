import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/navigation.dart';

/// What opening a destination comes to.
sealed class DestinationAnswer {
  const DestinationAnswer();

  /// Whether what is on screen gives way to it. A sheet, a menu and a page
  /// outside the app leave it where it is.
  bool get takesPlaceOfScreen;
}

/// A page above the root of a tab.
final class OpensPage extends DestinationAnswer {
  const OpensPage(this.page, {this.tab});

  final Widget page;

  /// The tab the page belongs to; null: the shown one, whichever that is.
  final ShellTab? tab;

  @override
  bool get takesPlaceOfScreen => true;
}

/// A tab at its root, with no page above it.
final class ShowsTabRoot extends DestinationAnswer {
  const ShowsTabRoot(this.tab);

  final ShellTab tab;

  @override
  bool get takesPlaceOfScreen => true;
}

/// Something that is done at once and is no page of a tab.
final class RunsAction extends DestinationAnswer {
  const RunsAction(this.run, {required this.takesPlaceOfScreen});

  /// The context is below the session host and below the frame's
  /// `PageFrameScope`, and the ref outlives what is started with it.
  final void Function(BuildContext context, WidgetRef ref) run;

  /// True for what covers the whole screen, such as the full player.
  @override
  final bool takesPlaceOfScreen;
}
