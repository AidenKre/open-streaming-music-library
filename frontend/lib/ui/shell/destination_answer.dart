import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

/// What opening a destination comes to.
sealed class DestinationAnswer {
  const DestinationAnswer();

  /// Whether what is on screen gives way to it. A sheet, a menu and a page
  /// outside the app leave it where it is.
  bool get takesPlaceOfScreen;
}

/// A page above the root of a tab.
final class OpensPage extends DestinationAnswer {
  const OpensPage(this.page, {this.tab, this.topBar = FrameTopBar.wideOnly});

  final Widget page;

  /// The tab the page belongs to; null: the shown one, whichever that is.
  final ShellTab? tab;

  /// Where the frame shows its top bar while the page is on top:
  /// [FrameTopBar.never] for an old page, which has an `AppBar` of its own.
  final FrameTopBar topBar;

  @override
  bool get takesPlaceOfScreen => true;
}

/// An old page that covers the whole frame, with an `AppBar` of its own. It
/// goes on the session host, on top of what is there, and is on no tab.
final class OpensAboveFrame extends DestinationAnswer {
  const OpensAboveFrame(this.page);

  final Widget page;

  @override
  bool get takesPlaceOfScreen => true;
}

/// A tab at its root. A page of the tab with unsaved changes is shown in its
/// place.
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
