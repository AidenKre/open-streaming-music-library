import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/suggestions/viewmodel/build_suggestions_state.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestion_picks.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_commands.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_reading.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// The suggestion rails of Home. They live as long as the session.
class SuggestionsViewModel extends ViewModel<SuggestionsState>
    implements SuggestionsCommands {
  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late SuggestionsReading _reading;

  SuggestionPicks get _picks => _reading.picks;

  @override
  SuggestionsState build() {
    keepForSession(ref);
    _reading = ref.watch(suggestionsReadingProvider);
    return _currentState();
  }

  SuggestionsState _currentState() =>
      buildSuggestionsState(_reading, isBusy: _runner.busy);

  @override
  void setHomeVisible(bool visible) => _picks.setHomeVisible(visible);

  @override
  void setDownloadedOnly(bool value) => _picks.setDownloadedOnly(value);

  @override
  void takeNewPicks() => _picks.takeNewPicks();

  @override
  void retry() => _picks.retry();

  /// Null when [rail] shows no row [id].
  SuggestedTrack? _find(SuggestionRail rail, String id) => _reading.rails
      .where((shown) => shown.rail == rail)
      .expand((shown) => shown.tracks ?? const <SuggestedTrack>[])
      .where((shown) => shown.track.uuidId == id)
      .firstOrNull;

  @override
  void tapRow(SuggestionRail rail, String id) {
    final found = _find(rail, id);
    final rows = _picks[rail];
    if (found == null || !found.marks.canPlay || rows == null) return;
    unawaited(
      _runner.run(
        (actions) =>
            rows.startFrom(id, () => actions.playSuggestedTrack(found.track)),
      ),
    );
  }

  @override
  void longPressRow(SuggestionRail rail, String id, Rect anchor) =>
      _openRowMenu(rail, id, anchor);

  @override
  void rightClickRow(SuggestionRail rail, String id, Rect anchor) =>
      _openRowMenu(rail, id, anchor);

  @override
  void pressRowMore(SuggestionRail rail, String id, Rect anchor) =>
      _openRowMenu(rail, id, anchor);

  void _openRowMenu(SuggestionRail rail, String id, Rect anchor) {
    if (_find(rail, id) case final found?) {
      final subject = LibraryItemSubject(
        TrackScope(found.track),
        downloadedOnly: _picks.isDownloadedOnly,
      );
      ref.read(effectsCommandsProvider).open(OpenItemMenu(subject, anchor));
    }
  }

  @override
  void pressRowAction(SuggestionRail rail, String id, ItemActionKind action) {
    final found = _find(rail, id);
    if (found == null || !found.marks.canPlay) return;
    final isDownloadedOnly = _picks.isDownloadedOnly;
    if (action.enqueue case final enqueue?) {
      unawaited(
        _runner.run(
          (actions) => enqueue(
            actions,
            TrackScope(found.track),
            downloadedOnly: isDownloadedOnly,
          ),
        ),
      );
    }
  }
}

final suggestionsStateProvider =
    NotifierProvider.autoDispose<SuggestionsViewModel, SuggestionsState>(
      SuggestionsViewModel.new,
    );

final suggestionsCommandsProvider = Provider.autoDispose<SuggestionsCommands>(
  (ref) => ref.watch(suggestionsStateProvider.notifier),
);
