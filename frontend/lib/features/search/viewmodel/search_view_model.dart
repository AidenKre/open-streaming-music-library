import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_state.dart';
import 'package:riverpod/riverpod.dart';

final searchStateProvider = Provider<SearchState>(
  (ref) => throw UnimplementedError(),
);

final searchCommandsProvider = Provider<SearchCommands>(
  (ref) => throw UnimplementedError(),
);
