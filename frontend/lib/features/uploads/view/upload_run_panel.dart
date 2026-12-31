import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/upload_panel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';

/// The folder that is being read, which can be stopped.
class FolderReadPanel extends ConsumerWidget {
  const FolderReadPanel(this.readText, {super.key, required this.isWide});

  final String readText;
  final bool isWide;

  @override
  Widget build(BuildContext context, WidgetRef ref) => UploadPanel(
    title: 'Folder',
    isWide: isWide,
    seed: 51,
    corner: _CornerStop(
      spokenLabel: 'Stop reading the folder',
      isWide: isWide,
      onTap: ref.watch(uploadAddingCommandsProvider).pressStopReading,
    ),
    children: [
      SizedBox(height: isWide ? 16 : 8),
      _LineBesideStop(readText, isWide: isWide),
      SizedBox(height: isWide ? 4 : 8),
      const ProgressBar(label: 'Reading the folder', value: null, look: .typed),
    ],
  );
}

/// One upload that was added on this device.
class UploadRunPanel extends ConsumerWidget {
  const UploadRunPanel(
    this.run, {
    super.key,
    required this.isWide,
    required this.canUseServer,
  });

  final UploadRunEntry run;

  /// A compact page says what is over the limit below its rows instead.
  final bool isWide;
  final bool canUseServer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = run.progress;
    final done = [?progress?.text, ?run.ignoredText].join('  ·  ');
    final showsLimit = isWide && run.limitText != null;
    final buttons = _buttons(ref, showsRetry: run.limitText == null);
    return UploadPanel(
      title: run.isFolder ? 'Folder' : 'Files',
      isWide: isWide,
      seed: 51,
      corner: run.offersCancel
          ? _CornerStop(
              spokenLabel: 'Cancel the upload of ${run.name}',
              isWide: isWide,
              onTap: () =>
                  ref.read(uploadRunsCommandsProvider).pressCancelRun(run.id),
            )
          : null,
      children: [
        SizedBox(height: isWide ? 16 : 8),
        if (run.offersCancel)
          _LineBesideStop(_nameLine, isWide: isWide)
        else
          _line(context, _nameLine),
        if (progress != null) ...[
          SizedBox(height: isWide ? 4 : 8),
          ProgressBar(
            label: 'Uploading ${run.name}',
            value: progress.fraction,
            look: .typed,
          ),
        ],
        const SizedBox(height: 4),
        for (final text in [done, ?run.statusText, ?run.tallyText])
          if (text.isNotEmpty) _small(context, text),
        if (showsLimit) ...[
          const SizedBox(height: 4),
          UploadLimitPart(run, canUseServer: canUseServer),
        ],
        if (buttons.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 8, children: buttons),
        ],
      ],
    );
  }

  String get _nameLine => [
    run.name,
    if (run.progress case UploadRunProgress(:final total))
      countText(total, '1 audio file', 'audio files'),
  ].join('  ·  ');

  List<Widget> _buttons(WidgetRef ref, {required bool showsRetry}) {
    final commands = ref.read(uploadRunsCommandsProvider);
    final name = run.name;
    return [
      if (run.offersReview)
        Button(
          label: 'Review tags',
          spokenLabel: 'Review tags for $name',
          kind: .primary,
          enabled: canUseServer,
          onTap: () => commands.pressReviewRun(run.id),
        ),
      if (showsRetry && (run.failedImports ?? 0) > 0)
        _retry(commands, run, canUseServer),
      if (run.offersChooseFolder)
        Button(
          label: 'Choose folder',
          spokenLabel: 'Choose the folder of $name',
          onTap: () =>
              ref.read(uploadAddingCommandsProvider).pressChooseFolder(run.id),
        ),
      if (run.offersDismiss)
        Button(
          label: 'Dismiss',
          spokenLabel: 'Dismiss $name',
          onTap: () => commands.pressDismissRun(run.id),
        ),
    ];
  }
}

/// What can be done about the files of [run] that are over the storage limit,
/// with Try again for those whose import failed.
class UploadLimitPart extends ConsumerWidget {
  const UploadLimitPart(this.run, {super.key, required this.canUseServer});

  /// Its [UploadRunEntry.limitText] is known.
  final UploadRunEntry run;
  final bool canUseServer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final osml = context.osml;
    final detail = osml.type(.detail);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        const Rule(color: .borderStrong, seed: 5),
        const SizedBox(height: 6),
        Text(
          run.limitText!,
          style: detail.copyWith(
            color: osml.color(.error),
            height: 19 / detail.fontSize!,
          ),
        ),
        if ((run.failedImports ?? 0) > 0) ...[
          const SizedBox(height: 6),
          Align(
            alignment: .centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 170),
              child: _retry(
                ref.read(uploadRunsCommandsProvider),
                run,
                canUseServer,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// An upload that was added on another device.
class OtherDevicePanel extends ConsumerWidget {
  const OtherDevicePanel(
    this.upload, {
    super.key,
    required this.isWide,
    required this.canUseServer,
  });

  final UploadBatchEntry upload;
  final bool isWide;
  final bool canUseServer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.read(uploadRunsCommandsProvider);
    final buttons = [
      if (upload.offersReview)
        Button(
          label: 'Review tags',
          spokenLabel: 'Review tags for ${upload.name}',
          kind: .primary,
          enabled: canUseServer,
          onTap: () => commands.pressReviewBatch(upload.id),
        ),
      if (upload.failedImports case final failed? when failed > 0)
        Button(
          label: 'Try again (${formatCount(failed)})',
          spokenLabel: 'Try again for ${upload.name}',
          enabled: canUseServer,
          isBusy: upload.isRetryingImports,
          onTap: () => commands.pressRetryBatchImports(upload.id),
        ),
    ];
    return UploadPanel(
      title: 'Another device',
      isWide: isWide,
      seed: 55,
      children: [
        SizedBox(height: isWide ? 16 : 8),
        _line(context, upload.name),
        if (upload.tallyText case final tally?) _small(context, tally),
        if (buttons.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 8, children: buttons),
        ],
      ],
    );
  }
}

Button _retry(
  UploadRunsCommands commands,
  UploadRunEntry run,
  bool canUseServer,
) => Button(
  label: 'Try again (${formatCount(run.failedImports!)})',
  spokenLabel: 'Try again for ${run.name}',
  enabled: canUseServer,
  isBusy: run.isRetryingImports,
  onTap: () => commands.pressRetryRunImports(run.id),
);

class _CornerStop extends StatelessWidget {
  const _CornerStop({
    required this.spokenLabel,
    required this.isWide,
    required this.onTap,
  });

  final String spokenLabel;
  final bool isWide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minWidth: isWide ? 100 : 84),
    child: Button(label: 'Stop', spokenLabel: spokenLabel, onTap: onTap),
  );
}

/// The first line of a panel with a [_CornerStop]. One that is too long to end
/// before the button begins below it.
class _LineBesideStop extends StatelessWidget {
  const _LineBesideStop(this.text, {required this.isWide});

  final String text;
  final bool isWide;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: _lineStyle(context)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      // The frame of the button stands a little inside its target.
      final fits = painter.width <= constraints.maxWidth - (isWide ? 88 : 72);
      painter.dispose();
      return Padding(
        padding: EdgeInsets.only(
          top: fits ? 0 : context.osml.space(isWide ? .sm : .md),
        ),
        child: _line(context, text),
      );
    },
  );
}

TextStyle _lineStyle(BuildContext context) {
  final osml = context.osml;
  return osml.type(.body).copyWith(color: osml.color(.text));
}

Widget _line(BuildContext context, String text) =>
    Text(text, style: _lineStyle(context));

Widget _small(BuildContext context, String text) {
  final osml = context.osml;
  return Text(
    text,
    style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
  );
}
