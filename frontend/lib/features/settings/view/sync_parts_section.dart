import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/fact_lines.dart';
import 'package:frontend/features/settings/view/sync_storage_measures.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/common/job_row_details.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/small_title.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// How each part of the sync stands, those that are open with their details
/// right below, and two sentences on what stays on this device for a while.
class SyncPartsSection extends StatelessWidget {
  const SyncPartsSection(
    this.parts,
    this.commands, {
    super.key,
    required this.measures,
  });

  final List<SyncPartState> parts;
  final SyncStorageCommands commands;
  final SyncStorageMeasures measures;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      for (final part in parts) ...[
        _PartRow(
          part,
          onToggle: () => commands.toggleDetails(part.part),
          measures: measures,
        ),
        if (part.details case final details? when part.isOpen)
          _Details(details, commands, ruleSeed: part.part.index),
      ],
      Padding(
        padding: EdgeInsets.only(
          left: SyncStorageMeasures.beforeText,
          top: measures.aboveSentences,
        ),
        child: const Column(
          crossAxisAlignment: .start,
          spacing: 20,
          children: [
            _Sentence(
              'Downloaded files that could not be deleted yet are retried '
              'automatically; a local reset removes them.',
            ),
            _Sentence(
              'Uploads from an earlier sign-in are never sent; Disconnect '
              'clears them.',
            ),
          ],
        ),
      ),
    ],
  );
}

/// The name of [part] and how it stands, with the button for its details, and a
/// rule below.
class _PartRow extends StatelessWidget {
  const _PartRow(this.part, {required this.onToggle, required this.measures});

  final SyncPartState part;
  final VoidCallback onToggle;
  final SyncStorageMeasures measures;

  static const _aboveTitle = 3.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Column(
      crossAxisAlignment: .stretch,
      children: [
        ButtonsBesideTexts(
          place: (
            leastTexts: 160,
            gap: 8,
            textsEnd: 0,
            belowTexts: 10,
            isInMiddle: false,
          ),
          texts: MergeSemantics(child: _texts(context)),
          buttons: [
            if (part.details != null)
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: measures.leastButton),
                child: _toggle(),
              ),
          ],
        ),
        PulledUp(
          by: measures.ruleIntoRow,
          child: Rule(seed: part.part.index),
        ),
        SizedBox(height: measures.belowRule),
      ],
    ),
  );

  Widget _toggle() {
    final label = part.isOpen ? 'Close' : 'Open';
    return Button(
      label: label,
      spokenLabel: '$label ${part.part.title}',
      size: .low,
      onTap: onToggle,
    );
  }

  Widget _texts(BuildContext context) {
    final osml = context.osml;
    final words = JobRow(title: part.part.title, details: part.summary);
    return Padding(
      padding: EdgeInsets.only(left: measures.beforeRow, top: _aboveTitle),
      child: Column(
        crossAxisAlignment: .start,
        spacing: 2.5,
        children: [
          Text(
            words.title,
            style: osml
                .type(.body)
                .copyWith(
                  color: osml.color(.text),
                  fontWeight: const FontWeight(560),
                ),
          ),
          JobRowDetails(words, hasSign: false),
        ],
      ),
    );
  }
}

class _Sentence extends StatelessWidget {
  const _Sentence(this.text);

  final String text;

  /// Longer lines are hard to read.
  static const _widest = 610.0;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: _widest),
    child: Text(
      text,
      style: context.osml
          .type(.detail)
          .copyWith(color: context.osml.color(.text), height: 1.5),
    ),
  );
}

/// What an open part says below its row, with a rule at the end.
class _Details extends StatelessWidget {
  const _Details(this.details, this.commands, {required this.ruleSeed});

  final SyncPartDetails details;
  final SyncStorageCommands commands;
  final int ruleSeed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: SyncStorageMeasures.beforeText,
      vertical: context.osml.space(.sm),
    ),
    child: Column(
      crossAxisAlignment: .stretch,
      spacing: context.osml.space(.md),
      children: [
        FactLines(details.lines, betweenLines: context.osml.space(.sm)),
        for (final failure in details.failures) StatusLine.failed(failure),
        for (final explanation in details.explanations) _Sentence(explanation),
        for (final conflict in details.conflicts)
          _Conflict(
            conflict,
            onKeep: () => commands.keepServerVersion(conflict.eventUuid),
          ),
        if (details.offersRetry) _retry(),
        Rule(seed: ruleSeed),
      ],
    ),
  );

  Widget _retry() => Column(
    crossAxisAlignment: .start,
    children: [
      Button(
        label: 'Retry',
        spokenLabel: 'Retry the history sync',
        enabled: details.retryOffReason == null,
        onTap: commands.retryHistory,
      ),
      if (details.retryOffReason case final reason?) ReasonLine(reason),
    ],
  );
}

/// Both copies of an event, and the button that keeps the server's.
class _Conflict extends StatelessWidget {
  const _Conflict(this.conflict, {required this.onKeep});

  final ConflictState conflict;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .start,
    spacing: context.osml.space(.sm),
    children: [
      _copy(context, 'This device', conflict.onThisDevice),
      _copy(context, 'Server', conflict.onServer),
      Button(label: "Keep the server's version", onTap: onKeep),
    ],
  );

  Widget _copy(BuildContext context, String side, EventCopy copy) {
    final muted = context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted));
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: .start,
        children: [
          SmallTitle(side),
          for (final line in [
            copy.event.join(RowWords.betweenFacts),
            'Occurred: ${copy.occurredAt}',
            copy.lengths.join(RowWords.betweenFacts),
          ])
            Text(line, style: muted),
        ],
      ),
    );
  }
}
