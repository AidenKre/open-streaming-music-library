import 'package:frontend/features/search/viewmodel/search_commands.dart';
import 'package:frontend/features/search/viewmodel/search_state.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:riverpod/riverpod.dart';

/// A page with all matches, as `OpenSeeAll` opens it: [downloadedOnly] is where
/// its Downloaded filter starts.
typedef SearchSeeAllPage = ({SearchSeeAll search, bool downloadedOnly});

final searchSeeAllStateProvider = Provider.autoDispose
    .family<SearchSeeAllState, SearchSeeAllPage>(
      (ref, page) => throw UnimplementedError(),
    );

final searchSeeAllCommandsProvider = Provider.autoDispose
    .family<SearchSeeAllCommands, SearchSeeAllPage>(
      (ref, page) => throw UnimplementedError(),
    );
