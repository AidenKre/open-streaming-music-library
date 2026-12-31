import 'package:frontend/features/stats/viewmodel/ranking_commands.dart';
import 'package:frontend/features/stats/viewmodel/ranking_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The ranking that [destination] names, starting on its period.
class RankingViewModel extends ViewModel<RankingState>
    implements RankingCommands {
  RankingViewModel(this.destination);

  final OpenRanking destination;

  @override
  RankingState build() => throw UnimplementedError();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final rankingStateProvider = NotifierProvider.autoDispose
    .family<RankingViewModel, RankingState, OpenRanking>(RankingViewModel.new);

final rankingCommandsProvider = Provider.autoDispose
    .family<RankingCommands, OpenRanking>(
      (ref, destination) =>
          ref.watch(rankingStateProvider(destination).notifier),
    );
