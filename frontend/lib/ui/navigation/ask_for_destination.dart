import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';

/// Puts [destination] on the effects queue of the provider scope around
/// [context], for the app root to open.
void askForDestination(BuildContext context, Destination destination) =>
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(effectsCommandsProvider).open(destination);
