import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_edit_buttons.dart';
import 'package:frontend/features/get_info/view/get_info_facts_section.dart';
import 'package:frontend/features/get_info/view/get_info_file_actions.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// A Get info page: the [tags], which can be edited, and the [facts] of what it
/// is opened for. On a wide layout the tags stand left of the facts, else above
/// them.
///
/// The page is view-only until Edit is pressed. Then Save stands in the place
/// of Edit, and the save can rewrite the files on the server too.
class GetInfoLayout extends StatefulWidget {
  const GetInfoLayout({
    super.key,
    required this.state,
    required this.commands,
    required this.lineBelowTitle,
    required this.tags,
    required this.facts,
    required this.convertSentence,
    required this.editedCount,
    required this.fileCount,
  });

  final GetInfoEditState state;
  final GetInfoCommands commands;

  /// What the page is of; null while that is not known.
  final String? lineBelowTitle;

  /// Shown only where the state has tags.
  final Widget tags;

  final List<FactLine> facts;
  final String convertSentence;

  /// How many tracks an edit changes.
  final int editedCount;

  /// How many files on the server a save can rewrite.
  final int fileCount;

  @override
  State<GetInfoLayout> createState() => _GetInfoLayoutState();
}

class _GetInfoLayoutState extends State<GetInfoLayout> {
  /// With it the field that is typed in keeps its caret and the focus when the
  /// layout changes.
  final _tagsKey = GlobalKey();

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => PageTemplate(_specOf(context, layout)),
    ),
  );

  PageSpec _specOf(BuildContext context, OsmlLayout layout) {
    final GetInfoLayout(:state, :commands, :lineBelowTitle) = widget;
    final measures = GetInfoMeasures.of(layout);
    final isWide = measures == .wide;
    final buttons = GetInfoEditButtons(state, commands);
    final tags = state.tags.isEmpty
        ? null
        : KeyedSubtree(key: _tagsKey, child: widget.tags);
    final areInFirstLine = !isWide && buttons.fitFirstLine(context, layout);
    return PageSpec(
      title: PageTitle('Get Info', lineBelow: isWide ? null : lineBelowTitle),
      tonerPatch: isWide ? const TonerPatch(slide: Size(6, 3)) : null,
      exit: .back,
      // While this is given the page cannot be left by a swipe.
      onBack: state.isSaving || state.hasUnsavedChanges
          ? commands.pressBack
          : null,
      headerButtons: areInFirstLine ? _besideBell(context, buttons) : const [],
      actions: isWide || areInFirstLine ? const [] : buttons.all,
      body: [
        if (isWide)
          _inMargins(measures, _WideHead(lineBelowTitle ?? '', buttons)),
        PageState(
          status: state.status,
          // A failed read is watched and comes back by itself: there is
          // nothing to press.
          onAction: (_) {},
          onTryAgain: () {},
          slivers: [
            _inMargins(
              measures,
              isWide
                  ? _WideColumns(tags, widget)
                  : _CompactColumn(tags, widget),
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

/// What the page is of, with the buttons at the right end of its line.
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
  const _WideColumns(this.tags, this.page);

  /// Null while there is no tag.
  final Widget? tags;
  final GetInfoLayout page;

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
            GetInfoFactsSection(page.facts, measures: .wide),
            if (page.state.offersConvert)
              Padding(
                padding: const EdgeInsets.only(
                  top: GetInfoMeasures.aboveConvert,
                ),
                child: ConvertBesideSentence(
                  page.convertSentence,
                  onConvert: page.commands.pressConvert,
                ),
              ),
            if (page.state.offersEdit && page.fileCount > 0)
              Padding(
                padding: const EdgeInsets.only(
                  top: GetInfoMeasures.aboveSwitch,
                ),
                child: FileWriteSwitch(
                  page.state,
                  page.commands,
                  files: page.fileCount,
                  tracks: page.editedCount,
                ),
              ),
          ],
        ),
      ),
      if (tags == null) const Spacer(flex: 612),
    ],
  );
}

class _CompactColumn extends StatelessWidget {
  const _CompactColumn(this.tags, this.page);

  /// Null while there is no tag.
  final Widget? tags;
  final GetInfoLayout page;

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
            GetInfoFactsSection(page.facts, measures: .compact),
          ],
        ),
      ),
      if (page.state.offersConvert)
        Padding(
          padding: const EdgeInsets.only(top: GetInfoMeasures.aboveConvert),
          child: ConvertBelowSentence(
            page.convertSentence,
            onConvert: page.commands.pressConvert,
          ),
        ),
      if (page.state.isEditing && page.fileCount > 0)
        Padding(
          padding: const EdgeInsets.only(top: GetInfoMeasures.aboveSwitch),
          child: FileWriteSwitch(
            page.state,
            page.commands,
            files: page.fileCount,
            tracks: page.editedCount,
          ),
        ),
      const SizedBox(height: 16),
    ],
  );
}
