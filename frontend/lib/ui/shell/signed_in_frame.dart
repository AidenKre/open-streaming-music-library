import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What someone who is signed in has on screen: an `AppFrame` around the tabs
/// of the shared navigation, with the old pages and parts in it. It belongs
/// below an `AppRoot`, as the root of a `SessionHost`.
///
/// It opens the destinations of the effects queue as `openDestination` does,
/// and shows the tab and the pages that `navigationProvider` names. The roots
/// are the old Home, the old list of artists and the old Search. All three stay
/// mounted while hidden, so each keeps its text, its chip and its place.
///
/// The roots have the top bar of the frame at every width, with the buttons of
/// `topBarActionsProvider`; over a page above a root it is where the switch
/// says for that page. The old pages find in a `ShellChromeInsets` what a bar
/// or a banner covers of them, and their messages float above the bottom of the
/// frame.
///
/// The old mini player stands in the place of the mini player and of the
/// controls of a wide frame. A tap on it, 'Now playing' and 'Queue' open the
/// old player, over the tab that is shown.
///
/// A press on the shown tab closes its pages, and at its root goes to the top.
/// Search has the keyboard focus in its field each time it is shown at its
/// root, and not when it is shown with a page on it. `HomeSuggestionsControls`
/// is told whenever the root of Home comes into sight or goes out of it, also
/// with the app itself.
class SignedInFrame extends ConsumerStatefulWidget {
  const SignedInFrame({
    super.key,
    required this.markLettering,
    required this.markLabel,
  });

  /// The app's name as the mark draws it, and as a screen reader says it.
  final String markLettering;
  final String markLabel;

  @override
  ConsumerState<SignedInFrame> createState() => _SignedInFrameState();
}

class _SignedInFrameState extends ConsumerState<SignedInFrame> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
