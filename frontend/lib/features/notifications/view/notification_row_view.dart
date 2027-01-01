import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/features/notifications/view/severity_look.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/notice_sign.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// One notification of the pop-up. One that leads somewhere is pressed as a
/// whole, and has a 'Review' button that does the same.
class NotificationRowView extends ConsumerWidget {
  const NotificationRowView(this.row, {super.key});

  final NotificationRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void open() => ref.read(notificationsCommandsProvider).openItem(row.id);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Rule(seed: row.id.codeUnits.fold(0, (sum, unit) => sum + unit)),
            if (!row.leadsSomewhere)
              _content(context, layout, null)
            else
              Pressable(
                onTap: open,
                builder: (context, states) => PressedGround(
                  isPressed: states.contains(WidgetState.pressed),
                  child: _content(context, layout, _review(layout, open)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _review(OsmlLayout layout, VoidCallback open) => ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: layout.responsive(compact: 120, medium: 130),
    ),
    child: Button(
      label: 'Review',
      spokenLabel: 'Review ${row.title}',
      onTap: open,
    ),
  );

  /// The sign and the texts, with [review] under them on a phone and beside
  /// them from the medium class on.
  Widget _content(BuildContext context, OsmlLayout layout, Widget? review) {
    final besides = layout.atLeast(.medium);
    final texts = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: layout.responsive(compact: 24, medium: 36),
          height: 22,
          child: _sign(),
        ),
        SizedBox(width: layout.responsive(compact: 8, medium: 4)),
        Expanded(child: _texts(context)),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: layout.responsive(compact: 5, medium: 6),
      ),
      child: review == null
          ? texts
          : besides
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: texts),
                const SizedBox(width: 14),
                Column(children: [const SizedBox(height: 4), review]),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                texts,
                const SizedBox(height: 6),
                Align(alignment: Alignment.centerRight, child: review),
              ],
            ),
    );
  }

  Widget _sign() {
    if (row.isOver) {
      return const Center(
        child: Sign(.done, label: 'Over', ink: .textMuted),
      );
    }
    final severity = noticeSeverityOf(row.severity);
    return Semantics(label: severity.word, child: NoticeSign(severity));
  }

  Widget _texts(BuildContext context) {
    final osml = context.osml;
    final title = osml
        .type(.body)
        .copyWith(
          color: osml.color(row.isOver ? .textMuted : .text),
          fontWeight: OsmlWeight.strong,
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(row.title, style: title),
        if (row.detail case final detail?) ...[
          const SizedBox(height: 6),
          Text(
            detail,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
        ],
        if (row.progress case final part?) ...[
          const SizedBox(height: 4),
          ProgressBar(label: row.title, value: part),
        ],
      ],
    );
  }
}
