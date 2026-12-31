import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';

/// One top-bar button: opens its [destination]. [isAvailable]
/// (null = always) reads capability/state providers, so a button for a
/// feature the server doesn't offer never shows (no dead buttons).
@immutable
class TopBarAction {
  const TopBarAction({
    required this.destination,
    required this.icon,
    required this.tooltip,
    this.isAvailable,
  });

  final Destination destination;
  final IconData icon;
  final String tooltip;
  final ProviderListenable<bool>? isAvailable;
}

/// The top-bar actions, in order: Downloads, Uploads (only when
/// the server advertises `uploads`) and Settings (Conversions is reached from
/// Settings -> Library tools).
final topBarActionsProvider = Provider<List<TopBarAction>>(
  (ref) => [
    const TopBarAction(
      destination: OpenDownloads(),
      icon: Icons.download,
      tooltip: 'Downloads',
    ),
    TopBarAction(
      destination: const OpenUploads(),
      icon: Icons.upload,
      tooltip: 'Uploads',
      isAvailable: uploadsAdvertisedProvider,
    ),
    const TopBarAction(
      destination: OpenSettings(),
      icon: Icons.settings,
      tooltip: 'Settings',
    ),
  ],
);

/// Renders [topBarActionsProvider]; every button asks the app root for its
/// destination, never with a local push.
List<Widget> buildTopBarActions(BuildContext context, WidgetRef ref) {
  return [
    for (final action in ref.watch(topBarActionsProvider))
      if (action.isAvailable == null || ref.watch(action.isAvailable!))
        IconButton(
          // An explicit accessible name (a tooltip alone is not a label).
          icon: Icon(action.icon, semanticLabel: action.tooltip),
          tooltip: action.tooltip,
          // A full-size target on every platform (desktop density would
          // shrink it to 40).
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          onPressed: () => askForDestination(context, action.destination),
        ),
  ];
}
