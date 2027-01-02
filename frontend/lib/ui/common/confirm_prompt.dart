import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/common/deletion_rows.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The question of a [ConfirmPrompt], as a dialog over the page.
///
/// In a destructive prompt Cancel is the emphasized button and has the keyboard
/// focus first, so that Enter destroys nothing in a dialog that has just
/// opened. In any other prompt no button has the focus at first.
///
/// The first answer closes the dialog, and only then is `onConfirm` or
/// `onCancel` called, once, so either may open the next panel. All that closes
/// the dialog but the confirm button is a cancel, also when the route is
/// removed.
class ConfirmPromptRoute extends PanelRoute<bool> {
  /// The answers of [prompt] itself are left to [onConfirm] and [onCancel].
  ConfirmPromptRoute({
    required super.area,
    required ConfirmPrompt prompt,
    required VoidCallback onConfirm,
    required VoidCallback onCancel,
  }) : super(builder: (_) => _Question(prompt)) {
    unawaited(
      popped.then(
        (isConfirmed) => isConfirmed ?? false ? onConfirm() : onCancel(),
      ),
    );
  }
}

/// A line height that makes room between the lines, not above or below them.
const _betweenLinesOnly = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
);

class _Question extends StatelessWidget {
  const _Question(this.prompt);

  final ConfirmPrompt prompt;

  @override
  Widget build(BuildContext context) {
    if (prompt.deletes case final deletes?) return _listing(context, deletes);
    final isDestructive = prompt.destructive;
    final aboveButtons = EdgeInsets.only(bottom: isDestructive ? 0 : 22);
    return Dialog(
      name: prompt.title,
      isDestructive: isDestructive,
      buttons: [
        Button(
          label: 'Cancel',
          kind: isDestructive ? .primary : .outlined,
          autofocus: isDestructive,
          onTap: () => _close(context, isConfirmed: false),
        ),
        Button(
          label: prompt.confirmLabel,
          kind: isDestructive ? .destructive : .primary,
          onTap: () => _close(context, isConfirmed: true),
        ),
      ],
      remark: switch (prompt.warning) {
        final warning? => Padding(
          padding: aboveButtons,
          child: _Warning(warning),
        ),
        null => null,
      },
      child: Padding(
        padding: EdgeInsets.only(
          top: isDestructive ? 8 : 0,
        ).add(prompt.warning == null ? aboveButtons : EdgeInsets.zero),
        child: _body(context),
      ),
    );
  }

  /// A question that lists what is deleted, with both buttons in frames.
  Widget _listing(BuildContext context, Deletions deletes) => Dialog(
    name: prompt.title,
    kind: .listing,
    buttons: [
      Button(
        label: 'Cancel',
        autofocus: prompt.destructive,
        onTap: () => _close(context, isConfirmed: false),
      ),
      Button(
        label: prompt.confirmLabel,
        kind: prompt.destructive ? .destructive : .primary,
        onTap: () => _close(context, isConfirmed: true),
      ),
    ],
    remark: switch (prompt.warning) {
      final warning? => _Warning(warning),
      null => null,
    },
    child: _Listing(deletes, body: prompt.body.isEmpty ? null : _body(context)),
  );

  Widget _body(BuildContext context) {
    final words = context.osml.type(.body);
    return Text(
      prompt.body,
      style: words.copyWith(
        color: context.osml.color(.text),
        height: 21 / words.fontSize!,
      ),
      textHeightBehavior: _betweenLinesOnly,
    );
  }

  /// A screen reader can press a button again before the next frame. The panel
  /// below then stays open.
  void _close(BuildContext context, {required bool isConfirmed}) {
    if (ModalRoute.of(context)!.isCurrent) {
      Navigator.pop(context, isConfirmed);
    }
  }
}

/// The list of [deletes], then [body], then what stays, in the quiet ink.
class _Listing extends StatelessWidget {
  const _Listing(this.deletes, {required this.body});

  final Deletions deletes;
  final Widget? body;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final apart = layout.responsive<double>(compact: 18, medium: 34);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DeletionRows(lead: deletes.lead, rows: deletes.rows),
          if (body case final body?) ...[SizedBox(height: apart), body],
          SizedBox(height: apart),
          Text(
            deletes.note,
            style: context.osml
                .type(.detail)
                .copyWith(color: context.osml.color(.textMuted), height: 1.5),
          ),
        ],
      );
    },
  );
}

/// [words] in the error ink, behind a sign. A screen reader reads both as one.
class _Warning extends StatelessWidget {
  const _Warning(this.words);

  final String words;

  @override
  Widget build(BuildContext context) {
    final style = context.osml.type(.body);
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(
            width: 12,
            child: Center(
              child: Sign(.close, label: 'Warning', ink: .error),
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: ConstrainedBox(
              // Short lines, so that it reads as a remark beside the body.
              constraints: BoxConstraints(maxWidth: 250 * textScaleOf(context)),
              child: Text(
                words,
                style: style.copyWith(
                  color: context.osml.color(.error),
                  height: 20 / style.fontSize!,
                ),
                textHeightBehavior: _betweenLinesOnly,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
