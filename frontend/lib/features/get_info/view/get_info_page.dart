import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_edit_buttons.dart';
import 'package:frontend/features/get_info/view/get_info_facts_section.dart';
import 'package:frontend/features/get_info/view/get_info_file_actions.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// What is known of [track]: its tags, which can be edited here, and the facts
/// of its files. On a wide layout the tags stand left of the facts, else above
/// them.
///
/// The page is view-only until Edit is pressed. Then Save stands in the place
/// of Edit, and the save can rewrite the file on the server too. The page must
/// be in a tab: a yes to 'Discard your changes?' closes it there.
class GetInfoPage extends ConsumerStatefulWidget {
  const GetInfoPage({super.key, required this.track});

  final TrackScope track;

  @override
  ConsumerState<GetInfoPage> createState() => _GetInfoPageState();
}

class _GetInfoPageState extends ConsumerState<GetInfoPage> {
  /// With it the field that is typed in keeps its caret and the focus when the
  /// layout changes.
  final _tagsKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(getInfoStateProvider(widget.track));
    final commands = ref.watch(getInfoCommandsProvider(widget.track));
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) =>
            PageTemplate(_specOf(context, layout, state, commands)),
      ),
    );
  }

  PageSpec _specOf(
    BuildContext context,
    OsmlLayout layout,
    GetInfoState state,
    GetInfoCommands commands,
  ) {
    final measures = GetInfoMeasures.of(layout);
    final isWide = measures == .wide;
    final buttons = GetInfoEditButtons(state, commands);
    final tags = state.tags.isEmpty
        ? null
        : _TagsSection(widget.track, state, commands, key: _tagsKey);
    final areInFirstLine = !isWide && buttons.fitFirstLine(context, layout);
    return PageSpec(
      title: PageTitle('Get Info', lineBelow: isWide ? null : state.title),
      tonerPatch: isWide ? const TonerPatch(slide: Size(6, 3)) : null,
      exit: .back,
      // While this is given the page cannot be left by a swipe.
      onBack: state.isSaving || state.hasUnsavedChanges
          ? commands.pressBack
          : null,
      headerButtons: areInFirstLine ? _besideBell(context, buttons) : const [],
      actions: isWide || areInFirstLine ? const [] : buttons.all,
      body: [
        if (isWide) _inMargins(measures, _WideHead(state.title, buttons)),
        PageState(
          status: state.status,
          // The state has no action and never fails.
          onAction: (_) {},
          onTryAgain: () {},
          slivers: [
            _inMargins(
              measures,
              isWide
                  ? _WideColumns(tags, state, commands)
                  : _CompactColumn(tags, state, commands),
            ),
          ],
        ),
      ],
    );
  }

  /// The bell leaves them no more room than their labels need.
  static List<Widget> _besideBell(
    BuildContext context,
    GetInfoEditButtons buttons,
  ) => PageFrameScope.bellOf(context) == null
      ? buttons.atLeastWide(cancel: 100, edit: 88)
      : buttons.all;

  static Widget _inMargins(GetInfoMeasures measures, Widget child) =>
      SliverPadding(
        padding: EdgeInsets.only(left: measures.left, right: measures.right),
        sliver: SliverToBoxAdapter(child: child),
      );
}

/// The title of the track, with the buttons at the right end of its line.
class _WideHead extends StatelessWidget {
  const _WideHead(this.title, this.buttons);

  final String title;
  final GetInfoEditButtons buttons;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: .start,
    spacing: context.osml.space(.md),
    children: [
      Expanded(
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: .centerLeft,
          child: Text(
            title,
            style: context.osml
                .type(.body)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        ),
      ),
      for (final button in buttons.atLeastWide(cancel: 120, edit: 112))
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 44),
          child: button,
        ),
    ],
  );
}

class _WideColumns extends StatelessWidget {
  const _WideColumns(this.tags, this.state, this.commands);

  /// Null while there is no tag.
  final Widget? tags;
  final GetInfoState state;
  final GetInfoCommands commands;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: .start,
    children: [
      if (tags case final tags?) ...[
        Expanded(flex: 552, child: tags),
        const SizedBox(width: 60),
      ],
      Expanded(
        flex: 556,
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            GetInfoFactsSection(state.facts, measures: .wide),
            if (state.offersConvert)
              Padding(
                padding: const EdgeInsets.only(
                  top: GetInfoMeasures.aboveConvert,
                ),
                child: ConvertBesideSentence(onConvert: commands.pressConvert),
              ),
            if (state.offersEdit)
              Padding(
                padding: const EdgeInsets.only(
                  top: GetInfoMeasures.aboveSwitch,
                ),
                child: FileWriteSwitch(state, commands),
              ),
          ],
        ),
      ),
      if (tags == null) const Spacer(flex: 612),
    ],
  );
}

class _CompactColumn extends StatelessWidget {
  const _CompactColumn(this.tags, this.state, this.commands);

  /// Null while there is no tag.
  final Widget? tags;
  final GetInfoState state;
  final GetInfoCommands commands;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      PulledUp(
        by: GetInfoMeasures.raisedHeading,
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            ?tags,
            GetInfoFactsSection(state.facts, measures: .compact),
          ],
        ),
      ),
      if (state.offersConvert)
        Padding(
          padding: const EdgeInsets.only(top: GetInfoMeasures.aboveConvert),
          child: ConvertBelowSentence(onConvert: commands.pressConvert),
        ),
      if (state.isEditing)
        Padding(
          padding: const EdgeInsets.only(top: GetInfoMeasures.aboveSwitch),
          child: FileWriteSwitch(state, commands),
        ),
      const SizedBox(height: 16),
    ],
  );
}

class _TagsSection extends StatelessWidget {
  const _TagsSection(this.track, this.state, this.commands, {super.key});

  final TrackScope track;
  final GetInfoState state;
  final GetInfoCommands commands;

  static const _compactLines = TagLayout([
    TagLine(['title']),
    TagLine(['artist']),
    TagLine(['album_artist']),
    TagLine(['album']),
    TagLine(['genre']),
    TagLine(['year', 'date']),
    TagLine(['track_number', 'disc_number']),
  ]);

  static const _wideLines = TagLayout([
    TagLine(['title']),
    TagLine(['artist', 'album_artist']),
    TagLine(['album', 'genre']),
    TagLine(['year', 'date']),
    TagLine(['track_number', 'disc_number']),
  ]);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Section('Metadata'),
      const SizedBox(height: 8),
      TagForm(
        subject: track.track.uuidId,
        fields: state.tags,
        stored: state.stored,
        edit: state.edit,
        onChanged: commands.changeTag,
        compact: _compactLines,
        wide: _wideLines,
        suggestions: state.suggestions,
        isReadOnly: !state.isEditing || state.isSaving,
      ),
    ],
  );
}
