import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/design/panel_area.dart';

/// Shows [child] and, above it, what a view model asks for from anywhere: it
/// opens the destinations and shows the toasts of the effects queue, and asks
/// the active prompt. It belongs inside the root navigator, around all that is
/// the app, with the theme above that navigator.
///
/// The effects are taken in order, also those that came before this was in the
/// tree. Each is acknowledged once, when it is done, and only then is the next
/// one taken. A destination waits in the queue while no [FrameRegistration] is
/// below this; the toasts behind it are shown all the same.
///
/// Before a destination that takes the place of the screen all panels of the
/// frame are cancelled, and an open prompt is answered before the destination
/// opens. When a panel stays, the destination is acknowledged and not opened.
///
/// One toast is shown at a time: a new one takes the place of the one before,
/// also when both say the same. Its lower edge is 12 pixels above the
/// [FrameRegistration.bottomHeight], or above the safe area or the on-screen
/// keyboard where that is higher. It leaves 10 pixels at each side, and is at
/// most 754 pixels wide.
///
/// The active prompt is a route of the root navigator, in the
/// [FrameRegistration.area]. It closes when the prompt is no longer the active
/// one, whoever answered it.
class AppRoot extends ConsumerStatefulWidget {
  const AppRoot({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends ConsumerState<AppRoot> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// What opens the destinations for an [AppRoot].
abstract interface class DestinationOpener {
  /// Whether [destination] takes the place of what is on screen, as a page, a
  /// tab and the full player do. A sheet, a menu and an external link do not.
  bool takesPlaceOfScreen(Destination destination);

  void open(Destination destination);
}

/// Tells the [AppRoot] above it of the frame, for as long as this is in the
/// tree. When one frame takes the place of another, that of the new one counts.
class FrameRegistration extends StatefulWidget {
  const FrameRegistration({
    super.key,
    required this.opener,
    required this.area,
    this.bottomHeight = 0,
    required this.child,
  });

  final DestinationOpener opener;

  /// Where the panels of the frame are open.
  final PanelArea area;

  /// How much of the bottom of the window the frame takes, with the safe area.
  final double bottomHeight;

  final Widget child;

  @override
  State<FrameRegistration> createState() => _FrameRegistrationState();
}

class _FrameRegistrationState extends State<FrameRegistration> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
