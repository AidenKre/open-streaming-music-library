import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/sign.dart';

/// Shows [page] in each of [states], in the fonts of the app and with nothing
/// moving, and fails where one of these does not hold:
///
/// - nothing overflows, and nothing else goes wrong while it is drawn;
/// - a screen reader gets words for every [Sign]: its own label, or that of the
///   control it stands in. Blank ones are none;
/// - with the system's text at 200% every text is drawn at 130%.
///
/// The first two are looked at with the text at 100% and at 130%, and all of
/// them in every width: in windows of 390, 430 and 1280 pixels and of each of
/// [moreWidths], and in a place of 840 and of 760 pixels in a wide window, as
/// beside the docked queue.
///
/// The page is placed as in the frame of the app: its [PageFrameScope] has a
/// place for the bottom slot, which is shown below the page, and below the wide
/// class a stand-in for the bell.
///
/// [states] are by name: one at least for each kind of [LoadStatus], which
/// [statusOf] reads from a state, and one for each other state that the page
/// can be in, such as selecting. A kind that has none fails before anything is
/// drawn. [statusOf] is null for a section that has no [LoadStatus].
///
/// [overridesFor] brings the page into a state. It gives the page fakes for its
/// state provider and its commands provider.
///
/// Every failure is a [TestFailure]. It names the kind of [LoadStatus] that is
/// missing, as `EmptyStatus`, or the state, the width and the size of the text
/// at which something is wrong. Afterwards the page is out of the tree, and the
/// window and the size of the text are as they were.
Future<void> smokePage<S>(
  WidgetTester tester, {
  required Widget page,
  required Map<String, S> states,
  required LoadStatus Function(S state)? statusOf,
  required List<Override> Function(S state) overridesFor,
  List<double> moreWidths = const [],
}) => throw UnimplementedError();
