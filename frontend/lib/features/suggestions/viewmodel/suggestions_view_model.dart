import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_commands.dart';
import 'package:frontend/features/suggestions/viewmodel/suggestions_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:riverpod/riverpod.dart';

/// The suggestion rails of Home. They live as long as the session.
class SuggestionsViewModel extends ViewModel<SuggestionsState>
    implements SuggestionsCommands {
  @override
  SuggestionsState build() => throw UnimplementedError();

  @override
  void setHomeVisible(bool visible) => throw UnimplementedError();

  @override
  void setDownloadedOnly(bool value) => throw UnimplementedError();

  @override
  void takeNewPicks() => throw UnimplementedError();

  @override
  void retry() => throw UnimplementedError();

  @override
  void tapRow(SuggestionRail rail, String id) => throw UnimplementedError();

  @override
  void longPressRow(SuggestionRail rail, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void rightClickRow(SuggestionRail rail, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void pressRowMore(SuggestionRail rail, String id, Rect anchor) =>
      throw UnimplementedError();

  @override
  void pressRowAction(SuggestionRail rail, String id, ItemActionKind action) =>
      throw UnimplementedError();
}

final suggestionsStateProvider =
    NotifierProvider.autoDispose<SuggestionsViewModel, SuggestionsState>(
      SuggestionsViewModel.new,
    );

final suggestionsCommandsProvider = Provider.autoDispose<SuggestionsCommands>(
  (ref) => ref.watch(suggestionsStateProvider.notifier),
);
