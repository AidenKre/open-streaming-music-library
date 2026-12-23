import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/shell/destination_answer.dart';

/// Answers every [Destination]: the one place that knows its page. Where there
/// is no new page yet, the answer is the old one.
typedef DestinationSwitch = DestinationAnswer Function(Destination destination);

/// The app's [DestinationSwitch]. It only answers: it opens nothing and looks
/// nothing up.
///
/// [OpenSearch] is the Search tab at its root. [OpenLibrary] is a page of the
/// Library tab, or that tab at its root for the list it starts with, without a
/// filter and without picking. [OpenQueue] is an action that opens the player's
/// sheet. The pages of the other destinations belong to no tab.
DestinationAnswer answerTo(Destination destination) =>
    throw UnimplementedError();

/// The switch that opens destinations and builds the pages of the tabs.
final destinationSwitchProvider = Provider<DestinationSwitch>(
  (ref) => answerTo,
);

/// Does at once what the switch answers to [destination]: opens a page through
/// the shared navigation, shows a tab at its root, or runs an action.
///
/// [context] is below the session host, and [ref] outlives the actions started
/// here.
void openDestination(
  BuildContext context,
  WidgetRef ref,
  Destination destination,
) => throw UnimplementedError();
