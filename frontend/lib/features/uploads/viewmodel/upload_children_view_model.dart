import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/features/uploads/viewmodel/upload_children_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// How the read of the list stands.
enum _Listing { loading, listed, failed, gone }

/// The page of an archive's files. It lives as long as its page is open on some
/// tab, and its reads end with it.
class UploadChildrenViewModel extends ViewModel<UploadChildrenState>
    implements UploadChildrenCommands {
  UploadChildrenViewModel(this.opened);

  final OpenUploadChildren opened;

  late UploadZipChildren _reader;
  var _listing = _Listing.loading;
  bool _isReadingNext = false;
  bool _hasNextFailed = false;

  /// How often the list was read from its start. Such a read overtakes that of
  /// a next page.
  int _reads = 0;

  _Reading get _reading => ref.read(_readingProvider(opened));

  /// It watches nothing, so it is built once.
  @override
  UploadChildrenState build() {
    final reader = _reader = ref.read(newUploadZipChildrenProvider)()
      ..isShown = _isShown;
    ref.onDispose(() => reader.close(opened.itemUuid));
    keepWhileOpen(ref, opened);
    // Another tab or page no longer lies over this one.
    listenForArrivals(ref, opened, onShownAgain);
    ref.listen(appIsInFrontProvider, (_, _) {
      if (_isShown()) onShownAgain();
    });
    ref.listen(_readingProvider(opened), (_, _) => _show());
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(_read());
    });
    return _currentState();
  }

  /// Whether the app is in front with this page on top of the shown tab.
  bool _isShown() =>
      ref.read(appIsInFrontProvider) &&
      ref.read(navigationProvider).pages.lastOrNull == opened;

  UploadChildrenState _currentState() {
    final reading = _reading;
    final isListed = _listing == _Listing.listed;
    final archive = _reader.snapshot;
    ErrorStatus failure(String message) => ErrorStatus(
      message: message,
      reason: reading.offReason,
      canRetry: reading.canUseServer,
    );
    return UploadChildrenState(
      archiveName: reading.archiveName,
      status: switch (_listing) {
        _Listing.loading => const LoadingStatus(),
        _Listing.listed => const ReadyStatus(),
        _Listing.failed => failure(archiveFilesFailedMessage),
        _Listing.gone => const ErrorStatus(
          message: archiveFileListGoneText,
          canRetry: false,
        ),
      },
      files: [
        if (isListed)
          for (final file in archive.children) _entryOf(file),
      ],
      nextPage: !isListed || !_reader.hasMore
          ? null
          : _hasNextFailed
          ? failure(archiveFilesPageFailedMessage)
          : const LoadingStatus(),
      countsText: isListed && !_reader.hasMore ? archive.countsText : null,
      canUseServer: reading.canUseServer,
      offReason: reading.offReason,
    );
  }

  static UploadChildEntry _entryOf(UploadChildRow file) => UploadChildEntry(
    id: file.itemUuid,
    name: file.displayName,
    state: file.state,
    statusText: file.statusText,
    detailText: file.detailText,
    needsAttention: file.needsAttention,
    offersReview: file.offersReviewTags,
  );

  void _show() {
    if (ref.mounted) state = _currentState();
  }

  /// Reads the list from its start, as far as it is listed. Files that are
  /// listed stay until the answer, and when there is none.
  Future<void> _read() async {
    final number = ++_reads;
    final read = _listing == _Listing.listed ? _reader.refresh : _reader.open;
    try {
      await read(
        opened.batchUuid,
        opened.itemUuid,
        onRefreshed: (_) => _show(),
      );
      _listing = _Listing.listed;
      _hasNextFailed = false;
    } on ListSuperseded {
      return;
    } catch (error) {
      if (!ref.mounted || number != _reads) return;
      if (!_endsForgotten(error) && _listing == _Listing.loading) {
        _listing = _Listing.failed;
      }
    }
    _show();
  }

  /// Logs the failed read's [error]. True when the server forgot the upload,
  /// so the list is gone for good.
  bool _endsForgotten(Object error) {
    // The type only: a message can name a file.
    developer.log('${error.runtimeType}', name: 'Uploads');
    if (!isBatchForgotten(error)) return false;
    _listing = _Listing.gone;
    _reader.close(opened.itemUuid);
    return true;
  }

  /// Reads until more files are listed than now: a read from the start can
  /// overtake or join that of the next page.
  Future<void> _readNext() async {
    if (_isReadingNext) return;
    _isReadingNext = true;
    _hasNextFailed = false;
    _show();
    final listed = _reader.snapshot.children.length;
    while (ref.mounted &&
        _listing == _Listing.listed &&
        _reader.hasMore &&
        _reader.snapshot.children.length <= listed) {
      final number = _reads;
      try {
        await _reader.loadMore();
      } catch (error) {
        if (number != _reads) continue;
        if (ref.mounted && !_endsForgotten(error)) _hasNextFailed = true;
        break;
      }
    }
    _isReadingNext = false;
    _show();
  }

  @override
  void loadMore() {
    if (state.nextPage is LoadingStatus) unawaited(_readNext());
  }

  @override
  void pressTryAgain() {
    if (!_reading.canUseServer) return;
    if (_listing == _Listing.failed) {
      _listing = _Listing.loading;
      _show();
      unawaited(_read());
    } else if (state.nextPage is ErrorStatus) {
      unawaited(_readNext());
    }
  }

  @override
  void onShownAgain() {
    if (_listing == _Listing.listed) unawaited(_read());
  }

  @override
  void pressReview(String itemUuid) {
    final isOffered = state.files.any(
      (file) => file.id == itemUuid && file.offersReview,
    );
    if (!isOffered || !_reading.canUseServer) return;
    ref
        .read(effectsCommandsProvider)
        .open(OpenUploadReview(batchUuid: opened.batchUuid, startAt: itemUuid));
  }
}

/// What the app knows now beside the files of an archive.
typedef _Reading = ({
  String? archiveName,
  bool canUseServer,
  String? offReason,
});

final _readingProvider = Provider.autoDispose
    .family<_Reading, OpenUploadChildren>((ref, opened) {
      final overview = ref.watch(uploadsOverviewProvider);
      return (
        archiveName: ref.watch(_archiveNameProvider(opened.itemUuid)).value,
        canUseServer: overview?.serverActionsEnabled ?? false,
        offReason: overview?.actionsOffText,
      );
    });

final _archiveNameProvider = FutureProvider.autoDispose.family<String?, String>(
  (ref, itemUuid) async =>
      (await ref.watch(findUploadProvider)(itemUuid))?.displayName,
  retry: (_, _) => null,
);

final uploadChildrenStateProvider = NotifierProvider.autoDispose
    .family<UploadChildrenViewModel, UploadChildrenState, OpenUploadChildren>(
      UploadChildrenViewModel.new,
    );

final uploadChildrenCommandsProvider = Provider.autoDispose
    .family<UploadChildrenCommands, OpenUploadChildren>(
      (ref, opened) => ref.watch(uploadChildrenStateProvider(opened).notifier),
    );
