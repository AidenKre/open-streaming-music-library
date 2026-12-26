import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/ui/settings/device_setting_rows.dart';
import 'package:frontend/ui/settings/settings_section.dart';
import 'package:frontend/ui/settings_controller.dart';

final playbackSettings = SettingsSection(
  id: 'playback',
  title: 'Playback quality',
  rows: [SettingsRow(build: (_) => const _StreamQualityRow())],
);

/// Only setting a stream-quality default calls the backend (the PUT
/// pre-transcodes server-side); offline the PUT would retry and fail, so the
/// stream choice sheet's "Set as default" is disabled with an explanation.
/// Download quality (saved on this device) and the session-only stream
/// quality (kept in memory) stay usable offline.
Widget _offlineTooltip({required bool canChange, required Widget child}) {
  if (canChange) return child;
  return Tooltip(message: unavailableOfflineMessage, child: child);
}

class _StreamQualityRow extends StatelessWidget {
  const _StreamQualityRow();

  @override
  Widget build(BuildContext context) {
    return SettingsValue(
      builder: (context, ref, settings) {
        return ListTile(
          title: const Text('Stream quality'),
          subtitle: DropdownButton<String>(
            isExpanded: true,
            value: settings.streamQuality,
            items: [
              for (final q in qualityPresets)
                DropdownMenuItem(value: q, child: Text(qualityLabel(q))),
            ],
            onChanged: (value) {
              if (value != null && value != settings.streamQuality) {
                unawaited(
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => _StreamQualityChoiceSheet(value),
                  ),
                );
              }
            },
          ),
        );
      },
    );
  }
}

/// Persistent-vs-session choice as a bottom sheet (no dialog-on-dialog
/// dismiss ordering issues); it pops only itself.
class _StreamQualityChoiceSheet extends ConsumerWidget {
  const _StreamQualityChoiceSheet(this.quality);

  final String quality;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canChange = ref
        .watch(settingsControlsProvider)
        .canChangeServerQuality;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Set stream quality to ${qualityLabel(quality)}?',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            ..._choice(
              'Set as default:',
              'Persists across restarts and tells the server to '
                  'pre-transcode all tracks. Playback may experience brief '
                  'startup delays until the server finishes.',
            ),
            const SizedBox(height: 12),
            ..._choice(
              'This session only:',
              'Reverts when the app is restarted. No server-side '
                  'transcoding is triggered.',
            ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    ref
                        .read(settingsControlsProvider)
                        .setStreamQualityForSession(quality);
                  },
                  child: const Text('This session only'),
                ),
                _offlineTooltip(
                  canChange: canChange,
                  child: FilledButton(
                    onPressed: canChange
                        ? () => _setDefault(context, ref)
                        : null,
                    child: const Text('Set as default'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static List<Widget> _choice(String title, String explanation) => [
    Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
    const SizedBox(height: 4),
    Text(explanation, style: const TextStyle(fontSize: 12)),
  ];

  /// Pops the sheet, then sets the default; says so when the server did not
  /// take it (the row keeps the old default).
  Future<void> _setDefault(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final controls = ref.read(settingsControlsProvider);
    Navigator.of(context).pop();
    try {
      await controls.setStreamQualityDefault(quality);
    } catch (_) {
      messenger?.showSnackBar(
        const SnackBar(content: Text(saveDefaultQualityFailedMessage)),
      );
    }
  }
}
