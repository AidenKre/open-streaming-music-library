import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';

/// What the server found that the file on screen may be a copy of, a panel for
/// each kind of match, with the answers about it. A file that failed has none.
class DuplicatePanels extends ConsumerWidget {
  const DuplicatePanels(
    this.opened,
    this.state, {
    super.key,
    required this.isCompact,
  });

  final OpenUploadReview opened;
  final UploadReviewState state;
  final bool isCompact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final file = state.file!;
    final choices = ref.watch(duplicateChoicesProvider(opened));
    final commands = ref.watch(duplicateChoicesCommandsProvider(opened));
    final conflict = file.conflict;
    _DuplicatePanel panel(
      Object? kind, {
      required String headline,
      required List<DuplicateRow> rows,
      required List<DuplicateAnswerButton> answers,
      String? chosenText,
    }) => _DuplicatePanel(
      key: ValueKey((file.shown, kind)),
      headline: headline,
      rows: rows,
      answers: answers,
      chosenText: chosenText,
      isCompact: isCompact,
      choices: choices,
      commands: commands,
      shown: file.shown,
    );
    return Column(
      crossAxisAlignment: .stretch,
      spacing: context.osml.space(.sm),
      children: [
        if (conflict != null)
          panel(
            null,
            headline: conflict.headline,
            rows: conflict.rows,
            answers: choices.conflictAnswers,
          )
        else if (state.asksAboutDuplicates)
          for (final banner in file.duplicates.banners)
            panel(
              banner.kind,
              headline: banner.headline,
              rows: banner.rows,
              answers: choices.answers[banner.kind] ?? const [],
              chosenText: choices.chosenTexts[banner.kind],
            ),
      ],
    );
  }
}

class _DuplicatePanel extends StatefulWidget {
  const _DuplicatePanel({
    super.key,
    required this.headline,
    required this.rows,
    required this.answers,
    required this.chosenText,
    required this.isCompact,
    required this.choices,
    required this.commands,
    required this.shown,
  });

  final String headline;
  final List<DuplicateRow> rows;
  final List<DuplicateAnswerButton> answers;
  final String? chosenText;
  final bool isCompact;
  final DuplicateChoices choices;
  final DuplicateChoicesCommands commands;
  final ShownFile shown;

  @override
  State<_DuplicatePanel> createState() => _DuplicatePanelState();
}

/// Where the parts of a panel stand, from its edges.
typedef _PanelRoom = ({
  double sign,
  double side,
  double top,
  double belowHead,
  double answerGap,
});

const _PanelRoom _compactRoom = (
  sign: 42,
  side: 14,
  top: 12,
  belowHead: 2,
  answerGap: 0,
);

const _PanelRoom _wideRoom = (
  sign: 52,
  side: 20,
  top: 20,
  belowHead: 18,
  answerGap: 4,
);

class _DuplicatePanelState extends State<_DuplicatePanel> {
  bool _isOpen = false;

  @override
  Widget build(BuildContext context) {
    final isCompact = widget.isCompact;
    final room = isCompact ? _compactRoom : _wideRoom;
    final rows = _isOpen
        ? widget.rows
        : widget.rows.take(duplicateDisplayCap).toList();
    // With one match, its button stands below the answers, so that the drawn
    // parts keep their places.
    final single = widget.rows.length == 1 ? widget.rows.single : null;
    final more = widget.rows.length - rows.length;
    return Box(
      marks: .sparse,
      color: .warning,
      filled: true,
      child: Padding(
        padding: EdgeInsets.only(top: room.top, bottom: room.side),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            _head(context, room),
            Padding(
              padding: EdgeInsets.only(left: room.sign, right: room.side),
              child: Column(
                crossAxisAlignment: .stretch,
                children: [
                  for (final row in rows)
                    _row(context, row, hasButton: single == null),
                  if (more > 0)
                    Button(
                      label: '+$more more',
                      kind: .textOnly,
                      onTap: () => setState(() => _isOpen = true),
                    ),
                ],
              ),
            ),
            SizedBox(height: room.belowHead),
            _answers(context, room, single: single),
          ],
        ),
      ),
    );
  }

  Widget _head(BuildContext context, _PanelRoom room) => Padding(
    padding: EdgeInsets.only(right: room.side),
    child: Row(
      crossAxisAlignment: .start,
      children: [
        SizedBox(
          width: room.sign,
          // The headline beside it says it.
          child: ExcludeSemantics(
            child: Center(
              child: Sign(.attention, label: widget.headline, ink: .warning),
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: context.osml.space(.xs)),
            child: Text(
              widget.headline,
              style: context.osml
                  .type(widget.isCompact ? .detail : .body)
                  .copyWith(
                    color: context.osml.color(.text),
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _row(
    BuildContext context,
    DuplicateRow row, {
    required bool hasButton,
  }) {
    final words = _muted(
      context,
      joinKnownFacts([
        row.title,
        ...row.facts,
      ], separator: RowWords.betweenFacts)!,
    );
    if (!hasButton || row.trackUuid == null) return words;
    return Row(
      spacing: context.osml.space(.sm),
      children: [
        Expanded(child: words),
        _playButton(row.trackUuid!, isSignOnly: true),
      ],
    );
  }

  Widget _playButton(String trackUuid, {required bool isSignOnly}) {
    final choices = widget.choices;
    final isPlaying = choices.playingTrackUuid == trackUuid;
    final label = isPlaying ? 'Pause existing' : 'Play existing';
    final sign = isPlaying ? OsmlSign.pause : OsmlSign.play;
    final enabled = isPlaying || choices.canPlayTracks;
    void press() => widget.commands.pressPlayTrack(trackUuid);
    return isSignOnly
        ? Button.signOnly(
            sign: sign,
            label: label,
            enabled: enabled,
            onTap: press,
          )
        : Button(
            label: label,
            sign: sign,
            kind: .textOnly,
            enabled: enabled,
            onTap: press,
          );
  }

  Widget _muted(BuildContext context, String text) => Text(
    text,
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );

  Widget _answers(
    BuildContext context,
    _PanelRoom room, {
    required DuplicateRow? single,
  }) => Padding(
    padding: EdgeInsets.symmetric(horizontal: room.side),
    child: Column(
      crossAxisAlignment: .stretch,
      spacing: room.answerGap,
      children: [
        if (widget.chosenText case final text?) _muted(context, text),
        for (final DuplicateAnswerButton(:answer, :isOn) in widget.answers)
          Button(
            label: answer.label,
            size: widget.isCompact ? .low : .regular,
            enabled: isOn,
            onTap: () => widget.commands.pressAnswer(widget.shown, answer),
          ),
        if (single?.trackUuid case final uuid?)
          _playButton(uuid, isSignOnly: false),
      ],
    ),
  );
}
