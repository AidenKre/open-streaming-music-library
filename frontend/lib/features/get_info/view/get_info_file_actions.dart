import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/features/get_info/view/muted_detail.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

const _label = 'Convert...';

/// Convert, right of the sentence that says what it does.
class ConvertBesideSentence extends StatelessWidget {
  const ConvertBesideSentence(
    this.sentence, {
    super.key,
    required this.onConvert,
  });

  final String sentence;
  final VoidCallback onConvert;

  @override
  Widget build(BuildContext context) => ButtonsBesideTexts(
    place: (
      leastTexts: 160,
      gap: 12,
      textsEnd: 0,
      belowTexts: 0,
      isInMiddle: true,
    ),
    texts: Padding(
      padding: EdgeInsets.only(
        left: context.osml.space(.xs),
        top: GetInfoMeasures.sentenceDrop,
      ),
      child: MutedDetail(sentence),
    ),
    buttons: [
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 170),
        child: Button(label: _label, onTap: onConvert),
      ),
    ],
  );
}

/// Convert, as wide as the page, below the sentence that says what it does.
class ConvertBelowSentence extends StatelessWidget {
  const ConvertBelowSentence(
    this.sentence, {
    super.key,
    required this.onConvert,
  });

  final String sentence;
  final VoidCallback onConvert;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(
        padding: EdgeInsets.only(
          left: context.osml.space(.xxs),
          bottom: GetInfoMeasures.belowSentence,
        ),
        child: MutedDetail(sentence),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Button(label: _label, onTap: onConvert),
      ),
    ],
  );
}

/// Whether a save rewrites the [files] on the server too, with what that means.
/// It can be turned while the page is edited and no save runs.
class FileWriteSwitch extends StatelessWidget {
  const FileWriteSwitch(
    this.state,
    this.commands, {
    super.key,
    required this.files,
  });

  final GetInfoEditState state;
  final GetInfoCommands commands;
  final int files;

  @override
  Widget build(BuildContext context) {
    final (:name, :note) = fileSwitchWords(files);
    return _buildSwitch(context, name, note);
  }

  Widget _buildSwitch(BuildContext context, String name, String note) =>
      Padding(
        padding: EdgeInsets.only(left: context.osml.space(.xs)),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            Row(
              spacing: context.osml.space(.md),
              children: [
                Expanded(
                  // The switch is read out with this name.
                  child: ExcludeSemantics(
                    child: OsmlTextScaleCap(
                      child: Text(
                        name,
                        style: context.osml
                            .type(.body)
                            .copyWith(
                              color: context.osml.color(.text),
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(
                    right: GetInfoMeasures.afterSwitch,
                  ),
                  child: Switch(
                    label: name,
                    isOn: state.writesFile,
                    enabled: state.isEditing && !state.isSaving,
                    onChanged: (isOn) =>
                        commands.setWritesFile(writesFile: isOn),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Align(
              alignment: .centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: GetInfoMeasures.noteWidth * textScaleOf(context),
                ),
                child: MutedDetail(note),
              ),
            ),
          ],
        ),
      );
}
