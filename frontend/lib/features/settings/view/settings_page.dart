import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/followed_sections.dart';
import 'package:frontend/features/settings/view/settings_results.dart';
import 'package:frontend/features/settings/view/settings_sections.dart';
import 'package:frontend/features/settings/view/settings_wide_body.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The Settings page: every section with its rows, a field that searches them,
/// and the names of the sections, which lead to them.
Widget openSettings() => const _SettingsPage();

const _title = 'Settings';

/// The margins of a page that is not wide.
const _side = 16.0;

class _SettingsPage extends ConsumerWidget {
  const _SettingsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(settingsStateProvider);
    final commands = ref.watch(settingsCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (_, page) => FollowedSections(
          shown: state._searched.isEmpty
              ? [for (final section in state.sections) section.section]
              : null,
          onShowAll: () => commands.search(''),
          builder: (_, places) => PageTemplate(
            layout.atLeast(.wide)
                ? _wide(state, commands, places, width: page.maxWidth)
                : _narrow(state, commands, places),
          ),
        ),
      ),
    );
  }

  PageSpec _narrow(
    SettingsState state,
    SettingsCommands commands,
    SectionPlaces places,
  ) {
    final searched = state._searched;
    return PageSpec(
      title: const PageTitle(_title, isBesideExit: true),
      exit: .back,
      tonerPatch: const TonerPatch.corner(.topRight),
      tools: PageTools(
        search: _searchField(state, commands),
        sort: searched.isEmpty ? _SectionStrip(places) : null,
        stays: true,
      ),
      slimHead: const PageSlimHead(title: _title),
      listValue: searched,
      returnsToPlace: searched.isEmpty,
      body: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: _side),
          sliver: SliverToBoxAdapter(
            child: searched.isEmpty
                // The first heading has empty room of its own above it.
                ? PulledUp(
                    by: 8,
                    child: SettingsSections(
                      state.sections,
                      isInTwoColumns: false,
                      keyOf: places.keyOf,
                      commands: commands,
                    ),
                  )
                : _results(state, commands),
          ),
        ),
      ],
    );
  }

  PageSpec _wide(
    SettingsState state,
    SettingsCommands commands,
    SectionPlaces places, {
    required double width,
  }) {
    final isSearch = state._searched.isNotEmpty;
    final (atFoot, beside) = _splitForWide(state.sections);
    return PageSpec(
      listValue: state._searched,
      returnsToPlace: !isSearch,
      body: [
        SettingsWideBody(
          pageWidth: width,
          search: _searchField(state, commands),
          places: places,
          serverRows: isSearch || atFoot.isEmpty
              ? null
              : SettingsRows(atFoot, commands: commands),
          rows: ({required isInTwoColumns}) => isSearch
              ? _results(state, commands)
              : SettingsSections(
                  beside,
                  isInTwoColumns: isInTwoColumns,
                  keyOf: places.keyOf,
                  commands: commands,
                ),
        ),
      ],
    );
  }

  Widget _results(SettingsState state, SettingsCommands commands) =>
      SettingsResults(
        state.sections,
        searched: state._searched,
        commands: commands,
      );

  Widget _searchField(SettingsState state, SettingsCommands commands) =>
      TextField(
        hint: 'Search settings',
        text: state.searchText,
        onChanged: commands.search,
        sign: .search,
        hasClearButton: true,
        action: .search,
        autocorrect: false,
      );
}

extension on SettingsState {
  /// Empty when every row is shown.
  String get _searched => searchText.trim();
}

/// The rows of Server & account, and the sections beside them.
(List<SettingsRowState>, List<SettingsSectionState>) _splitForWide(
  List<SettingsSectionState> sections,
) {
  bool isServer(SettingsSectionState section) =>
      section.section == .serverAndAccount;
  return (
    [for (final section in sections.where(isServer)) ...section.rows],
    [...sections.where((section) => !isServer(section))],
  );
}

/// The names of the sections in a row up to both edges of the page.
class _SectionStrip extends StatelessWidget {
  const _SectionStrip(this.places);

  final SectionPlaces places;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, line) {
      final width = line.maxWidth + 2 * _side;
      return OverflowBox(
        fit: .deferToChild,
        minWidth: width,
        maxWidth: width,
        child: TabStrip(
          tabs: [
            for (final section in places.names)
              StripTab(section, label: section.title),
          ],
          chosen: places.marked,
          look: .small,
          margin: 13,
          onChosen: places.goTo,
        ),
      );
    },
  );
}
