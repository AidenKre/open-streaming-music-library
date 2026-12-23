import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/ui/widgets/library_action_menu.dart';

/// Generic library item card used by [AlbumCard], [ArtistCard] and
/// [TrackCard].
///
/// Renders a square cover with an optional download badge overlay, a title
/// and optional subtitle. Its actions are [menu] (built by the one
/// menu builder, `buildLibraryActionMenu`): long-press opens it, and where
/// the device needs one a visible overflow button does too. The card holds
/// no action logic of its own; the surface supplies the primary [onTap]
/// (null: no primary action).
class LibraryCard extends ConsumerWidget {
  final Widget cover;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;

  /// The card's action menu; empty means no menu.
  final List<LibraryMenuEntry> menu;
  final bool isDownloading;

  /// Only for the "x/y" progress text while downloading.
  final AsyncValue<({int downloaded, int total})?> downloadCounts;

  /// The card's scope availability: decides the downloaded badge.
  final PlaybackAvailability availability;

  /// Rendered dimmed (e.g. offline and not playable). Navigation and the
  /// menu's inspection entries stay usable.
  final bool dimmed;

  /// Screen-reader label: entity type, name and context.
  final String? semanticLabel;

  const LibraryCard({
    super.key,
    required this.cover,
    required this.title,
    this.subtitle,
    this.onTap,
    this.menu = const [],
    required this.isDownloading,
    required this.downloadCounts,
    required this.availability,
    this.dimmed = false,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final counts = downloadCounts.value;
    final isFullyDownloaded = availability.isFullyDownloaded;
    final showOverflow =
        menu.isNotEmpty && ref.watch(capabilitiesProvider).needsMenuButton;

    final card = Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: onTap,
        onLongPress: menu.isEmpty
            ? null
            : () => showLibraryActionMenu(context, menu),
        child: Opacity(
          opacity: dimmed ? 0.5 : 1.0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: Stack(
                  children: [
                    Positioned.fill(child: cover),
                    if (isFullyDownloaded)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: DownloadedBadge(colorScheme: colorScheme),
                      )
                    else if (isDownloading && counts != null)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: DownloadProgressBadge(
                          downloaded: counts.downloaded,
                          total: counts.total,
                          colorScheme: colorScheme,
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: theme.textTheme.titleSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              subtitle!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (showOverflow) _OverflowButton(menu: menu),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (semanticLabel == null) return card;
    return Semantics(
      label: semanticLabel,
      button: onTap != null,
      container: true,
      child: card,
    );
  }
}

class _OverflowButton extends StatelessWidget {
  final List<LibraryMenuEntry> menu;
  const _OverflowButton({required this.menu});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 32,
      height: 32,
      child: IconButton(
        padding: EdgeInsets.zero,
        tooltip: 'More actions',
        icon: const Icon(Icons.more_vert, size: 18),
        onPressed: () => showLibraryActionMenu(context, menu),
      ),
    );
  }
}

class DownloadedBadge extends StatelessWidget {
  final ColorScheme colorScheme;
  const DownloadedBadge({super.key, required this.colorScheme});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colorScheme.primary,
        shape: BoxShape.circle,
      ),
      child: Icon(Icons.download_done, size: 14, color: colorScheme.onPrimary),
    );
  }
}

class DownloadProgressBadge extends StatelessWidget {
  final int downloaded;
  final int total;
  final ColorScheme colorScheme;
  const DownloadProgressBadge({
    super.key,
    required this.downloaded,
    required this.total,
    required this.colorScheme,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: colorScheme.primary.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$downloaded/$total',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: colorScheme.onPrimary,
        ),
      ),
    );
  }
}
