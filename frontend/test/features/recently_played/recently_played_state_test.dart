import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';

const _ready = ReadyStatus();
const _loading = LoadingStatus();
const _empty = EmptyStatus(message: 'No recently played items');
const _failed = ErrorStatus(message: 'It failed.', canRetry: true);

RecentlyPlayedState _state(
  List<LoadStatus> statuses, {
  bool isDownloadedOnly = false,
  SyncLine syncLine = const NoSyncLine(),
}) => RecentlyPlayedState(
  isDownloadedOnly: isDownloadedOnly,
  lists: [
    for (final (index, status) in statuses.indexed)
      PlayedList(
        kind: MediaKind.values[index],
        status: status,
        rows: const [],
        failedUpdate: null,
        moreStatus: _ready,
      ),
  ],
  alwaysShowsRowMenu: false,
  canPlay: false,
  playOffReason: null,
  isBusy: false,
  syncLine: syncLine,
  canRefresh: true,
);

void main() {
  for (final (statuses, whole) in const [
    ([_failed, _loading, _empty, _ready], _ready),
    ([_failed, _empty, _loading], _loading),
    ([_empty, _failed, _empty], _failed),
    ([_empty, _empty], _empty),
  ]) {
    test('lists that are ${statuses.map((s) => s.runtimeType).join(', ')} are '
        '${whole.runtimeType} as one', () {
      expect(_state(statuses).status, whole);
    });
  }

  test('only another filter sends the place to its top', () {
    final value = _state([_ready]).listValue;
    expect(_state([_loading], syncLine: const SyncingLine()).listValue, value);
    expect(_state([_ready], isDownloadedOnly: true).listValue, isNot(value));
  });
}
