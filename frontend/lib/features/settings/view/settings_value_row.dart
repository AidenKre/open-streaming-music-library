import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/settings_row_texts.dart';
import 'package:frontend/ui/common/value_with_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// A row that shows a value. Its [link] stands at the right end of the last
/// line of the note, or on an empty line where there is none.
class SettingsValueRow extends StatelessWidget {
  const SettingsValueRow(
    this.row,
    this.control, {
    super.key,
    required this.subtitle,
    required this.searched,
    this.link,
  });

  final SettingsRowState row;
  final ValueControl control;
  final String? subtitle;
  final String searched;
  final Button? link;

  /// How far the place where [link] is pressed goes on below the texts.
  static const reachOfLink = 17.0;

  static const _leastHeight = 50.0;

  @override
  Widget build(BuildContext context) {
    final link = this.link;
    if (link == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _leastHeight),
        child: _value(switch (subtitle) {
          null => null,
          final subtitle => _note(subtitle),
        }),
      );
    }
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: reachOfLink),
          child: _value(_beside(link, _note(subtitle ?? ''))),
        ),
        Positioned(right: 0, bottom: 0, child: link),
      ],
    );
  }

  Widget _value(Widget? note) => ValueWithBar(
    name: row.title,
    title: SettingsRowTitle(row.title, searched: searched),
    value: control.value,
    share: control.share,
    note: note,
  );

  Widget _note(String text) => SettingsRowNote(text, searched: searched);

  /// The [note] as wide as [link] leaves room for it.
  Widget _beside(Button link, Widget note) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => Padding(
        padding: EdgeInsets.only(
          right: link.widthAt(context, layout) + context.osml.space(.xs),
        ),
        child: note,
      ),
    ),
  );
}
