import 'dart:developer' as developer;

import 'package:frontend/features/uploads/viewmodel/upload_row_buttons.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// The row at a place of the list. Only the pages of the rows that are drawn
/// are read, and a change of one row tells no other.
final uploadRowProvider = Provider.autoDispose
    .family<UploadRowSlot, UploadRowPlace>((ref, place) {
      final page = ref.watch(uploadRowsPageProvider(_pageOf(place)));
      final overview = ref.watch(uploadsOverviewProvider);
      if (page.hasError) return const UploadRowUnreadable();
      final upload = _uploadAt(page, place);
      if (upload == null || overview == null) return const UploadRowLoading();
      final row = overview.rowFor(upload);
      return UploadRowReady(
        id: row.itemUuid,
        name: row.displayName,
        state: upload.state,
        statusText: row.statusText,
        detailText: row.detailText,
        sizeText: row.sizeText,
        isSending: row.sending,
        needsAttention: row.needsAttention,
        buttons: uploadRowButtons(
          upload,
          overview,
          hasFileManager: ref.watch(capabilitiesProvider).fileManager != null,
        ),
      );
    });

/// How much of the row at a place has been sent, to be watched only by what
/// draws a row that is sending.
final uploadSentProvider = Provider.autoDispose
    .family<UploadSent, UploadRowPlace>((ref, place) {
      final page = ref.watch(uploadRowsPageProvider(_pageOf(place)));
      final overview = ref.watch(uploadsOverviewProvider);
      final upload = _uploadAt(page, place);
      if (upload == null || overview == null) {
        return const UploadSent(sizeText: null, fraction: null);
      }
      final row = overview.rowFor(
        upload,
        progressBytes: ref.watch(_sentBytesProvider(upload.itemUuid)),
      );
      return UploadSent(sizeText: row.sizeText, fraction: row.fraction);
    });

final _sentBytesProvider = Provider.autoDispose.family<int?, String>(
  (ref, itemUuid) =>
      liveValue(ref, ref.watch(uploadManagerProvider).progressOf(itemUuid)),
);

typedef _RowsPage = ({UploadFilter filter, int number});

_RowsPage _pageOf(UploadRowPlace place) =>
    (filter: place.filter, number: place.index ~/ uploadsListPageSize);

UploadIntentRecord? _uploadAt(
  AsyncValue<List<UploadIntentRecord>> page,
  UploadRowPlace place,
) => page.value?.elementAtOrNull(place.index % uploadsListPageSize);

/// The rows of one page of the list, live. A read that failed is not made
/// again before the person asks for it.
final uploadRowsPageProvider = StreamProvider.autoDispose
    .family<List<UploadIntentRecord>, _RowsPage>(
      (ref, page) => ref
          .watch(uploadsListReadsProvider)
          .watchPage(
            offset: page.number * uploadsListPageSize,
            limit: uploadsListPageSize,
            filter: page.filter,
          )
          .handleError((Object error, StackTrace stack) {
            developer.log('${error.runtimeType}', name: 'Uploads');
            Error.throwWithStackTrace(error, stack);
          }),
      retry: (_, _) => null,
    );
