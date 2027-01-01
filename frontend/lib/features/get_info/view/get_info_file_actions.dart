import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

const _label = 'Convert...';

/// Convert, right of the sentence that says what it does.
class ConvertBesideSentence extends StatelessWidget {
  const ConvertBesideSentence({super.key, required this.onConvert});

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
      child: const _ConvertSentence(),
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
  const ConvertBelowSentence({super.key, required this.onConvert});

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
        child: const _ConvertSentence(),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Button(label: _label, onTap: onConvert),
      ),
    ],
  );
}

class _ConvertSentence extends StatelessWidget {
  const _ConvertSentence();

  @override
  Widget build(BuildContext context) =>
      const _MutedDetail('Convert this track to another format.');
}

/// Whether a save rewrites the file on the server too, with what that means. It
/// can be turned while the page is edited and no save runs.
class FileWriteSwitch extends StatelessWidget {
  const FileWriteSwitch(this.state, this.commands, {super.key});

  final GetInfoState state;
  final GetInfoCommands commands;

  @override
  Widget build(BuildContext context) => Padding(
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
                    masterFileSwitchName,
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
                label: masterFileSwitchName,
                isOn: state.writesFile,
                enabled: state.isEditing && !state.isSaving,
                onChanged: (isOn) => commands.setWritesFile(writesFile: isOn),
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
            child: const _MutedDetail(
              'Rewrites the tags in the master file on the server; it may move '
              'the file.',
            ),
          ),
        ),
      ],
    ),
  );
}

class _MutedDetail extends StatelessWidget {
  const _MutedDetail(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Text(
      text,
      style: context.osml
          .type(.detail)
          .copyWith(color: context.osml.color(.textMuted)),
    ),
  );
}
