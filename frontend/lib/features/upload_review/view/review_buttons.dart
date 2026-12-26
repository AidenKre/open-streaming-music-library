import 'package:flutter/widgets.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/features/upload_review/view/review_measures.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/ui/design/bottom_bar_ground.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The buttons that play, send again, cancel and view the file on screen, each
/// as wide as the room, but for Play and Cancel side by side where
/// [isPaired].
class ReviewFileButtons extends StatelessWidget {
  const ReviewFileButtons(
    this.state,
    this.commands, {
    super.key,
    this.isPaired = false,
  });

  final UploadReviewState state;
  final UploadReviewCommands commands;

  /// So that a wide page has room for them below the duplicates.
  final bool isPaired;

  @override
  Widget build(BuildContext context) {
    final file = state.file!;
    final preview = state.preview;
    final track = file.trackUuid;
    final play = Button(
      label: preview.isPlaying ? 'Pause this file' : 'Play this file',
      sign: preview.isPlaying ? .pause : .play,
      enabled: preview.isOn,
      onTap: commands.pressPreview,
    );
    final cancel = Button(
      label: DuplicateAnswer.cancelFile.label,
      kind: .quiet,
      enabled: file.canCancel,
      onTap: () => commands.pressCancelFile(file.shown),
    );
    return Column(
      crossAxisAlignment: .stretch,
      spacing: context.osml.space(.sm),
      children: [
        if (isPaired)
          Row(
            spacing: context.osml.space(.sm),
            children: [
              Expanded(child: play),
              Expanded(child: cancel),
            ],
          )
        else
          play,
        if (preview.message case final message?)
          Text(
            message,
            style: context.osml
                .type(.detail)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        if (file.offersTryAgain)
          Button(
            label: 'Try again',
            onTap: () => commands.pressTryAgainFile(file.shown),
          ),
        if (!isPaired) cancel,
        // The outcome above has its own button for that track.
        if (track != null && track != state.outcome?.trackUuid)
          Button(
            label: 'View track',
            onTap: () => commands.pressViewTrack(track),
          ),
      ],
    );
  }
}

Button _skip(ReviewedFile file, UploadReviewCommands commands) => Button(
  label: 'Skip edits and import',
  enabled: file.canSkip,
  onTap: () => commands.pressSkip(file.shown),
);

Button _confirm(ReviewedFile file, UploadReviewCommands commands) => Button(
  label: 'Confirm and import',
  kind: .primary,
  enabled: file.canConfirm,
  onTap: () => commands.pressConfirm(file.shown),
);

/// The buttons that import, for the bottom slot of a compact page.
class ReviewImportBar extends StatelessWidget {
  const ReviewImportBar(this.file, this.commands, {super.key});

  final ReviewedFile file;
  final UploadReviewCommands commands;

  /// Between the top of the bar and its paper.
  static const _abovePaper = 9.0;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.background),
    child: Padding(
      padding: const EdgeInsets.only(top: _abovePaper),
      child: BottomBarGround(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ReviewCompactMeasures.buttonMargin,
            ReviewCompactMeasures.buttonMargin - _abovePaper,
            ReviewCompactMeasures.buttonMargin,
            ReviewCompactMeasures.belowImport,
          ),
          child: Column(
            mainAxisSize: .min,
            crossAxisAlignment: .stretch,
            spacing: ReviewCompactMeasures.importGap,
            children: [_skip(file, commands), _confirm(file, commands)],
          ),
        ),
      ),
    ),
  );
}

/// Previous and Next at the left and the two that import at the right, of a
/// wide page; on two lines where one is too short.
class ReviewWideButtons extends StatelessWidget {
  const ReviewWideButtons(
    this.state,
    this.commands, {
    super.key,
    required this.importGap,
  });

  final UploadReviewState state;
  final UploadReviewCommands commands;
  final double importGap;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: .spaceBetween,
    runSpacing: context.osml.space(.sm),
    children: [
      _pair(ReviewWideMeasures.moveGap, [
        (
          ReviewWideMeasures.previous,
          Button(
            label: 'Previous',
            enabled: state.canGoBack,
            onTap: commands.pressPrevious,
          ),
        ),
        (
          ReviewWideMeasures.next,
          Button(
            label: 'Next',
            enabled: state.canGoOn,
            onTap: commands.pressNext,
          ),
        ),
      ]),
      _pair(importGap, [
        (ReviewWideMeasures.skip, _skip(state.file!, commands)),
        (ReviewWideMeasures.confirm, _confirm(state.file!, commands)),
      ]),
    ],
  );

  static Widget _pair(double gap, List<(double, Button)> buttons) => SizedBox(
    width: buttons.fold<double>(gap, (width, button) => width + button.$1),
    child: ButtonLines.fromLeft(
      widths: [for (final (width, _) in buttons) width],
      spacing: gap,
      children: [
        for (final (_, button) in buttons)
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ReviewWideMeasures.buttonHeight,
            ),
            child: button,
          ),
      ],
    ),
  );
}
