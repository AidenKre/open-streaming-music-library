import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';

/// Opens [destination]: the one place a destination turns into a route. An
/// unbuilt feature opens its old page; its piece swaps in its own `open...()`.
///
/// [context] is inside a tab's navigator, below the session host, and [ref]
/// outlives the flows started here. Pages go on the navigator of [context];
/// session destinations and sheets go above the shell, on the session's.
///
/// Completes once the page or sheet is up (or the flow is started), never when
/// it closes. A destination naming an album or artist that has left the
/// library opens nothing.
Future<void> openDestination(
  BuildContext context,
  WidgetRef ref,
  Destination destination,
) async {
  throw UnimplementedError();
}
