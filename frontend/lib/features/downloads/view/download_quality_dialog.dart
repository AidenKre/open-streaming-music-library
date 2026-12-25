import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The open question for a quality of downloads, for a centred panel. A tap on
/// a quality answers it. While the panel closes after that, it keeps what it
/// said last.
class DownloadQualityDialog extends ConsumerStatefulWidget {
  const DownloadQualityDialog({super.key});

  @override
  ConsumerState<DownloadQualityDialog> createState() =>
      _DownloadQualityDialogState();
}

class _DownloadQualityDialogState extends ConsumerState<DownloadQualityDialog> {
  DownloadQualityPrompt? _last;

  @override
  Widget build(BuildContext context) {
    final prompt = _last = ref.watch(downloadQualityPromptProvider) ?? _last;
    if (prompt == null) return const SizedBox.shrink();
    final commands = ref.watch(downloadQualityCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (context, layout) => _dialog(context, prompt, commands, layout),
    );
  }

  static Widget _dialog(
    BuildContext context,
    DownloadQualityPrompt prompt,
    DownloadQualityCommands commands,
    OsmlLayout layout,
  ) {
    final isCompact = !layout.atLeast(.medium);
    return Dialog(
      name: downloadQualityName,
      buttons: [
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: isCompact ? 180 : 210),
          child: Button(label: 'Cancel', onTap: commands.cancelQuality),
        ),
      ],
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          _Words(prompt.purpose),
          const SizedBox(height: 10),
          Padding(
            padding: isCompact
                ? EdgeInsets.symmetric(horizontal: context.osml.space(.sm))
                : EdgeInsets.zero,
            child: ChoiceList(
              choices: [
                for (final choice in prompt.choices)
                  Choice(
                    choice.quality,
                    title: choice.label,
                    detail: isCompact ? choice.compactUsage : choice.usage,
                    mark: choice.mark,
                  ),
              ],
              chosen: prompt.chosen,
              onChosen: commands.chooseQuality,
            ),
          ),
        ],
      ),
    );
  }
}

/// What the choice is for and what a tap does.
class _Words extends StatelessWidget {
  const _Words(this.purpose);

  final QualityPurpose purpose;

  @override
  Widget build(BuildContext context) {
    final (whatFor, whatNext) = switch (purpose) {
      SetDefaultQuality() => (
        'For downloads on this device.',
        'Tap one to pick it.',
      ),
      DownloadInQuality() => (
        'For this download only.',
        'Tap one to start it.',
      ),
    };
    final osml = context.osml;
    final body = osml.type(.body);
    Widget line(String text, OsmlColor ink) => Text(
      text,
      textAlign: .center,
      style: body.copyWith(color: osml.color(ink), height: 22 / body.fontSize!),
    );
    return Column(
      crossAxisAlignment: .stretch,
      children: [line(whatFor, .text), line(whatNext, .textMuted)],
    );
  }
}
