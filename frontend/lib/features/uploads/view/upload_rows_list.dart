import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/shimmer.dart';

/// The [count] files under [filter], as a sliver. Only the rows on the screen
/// are read.
class UploadRowsList extends StatelessWidget {
  const UploadRowsList({
    super.key,
    required this.filter,
    required this.count,
    required this.measures,
  });

  final UploadFilter filter;
  final int count;
  final UploadsMeasures measures;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: EdgeInsets.only(left: measures.left, right: measures.listRight),
    sliver: SliverList.builder(
      itemCount: count,
      itemBuilder: (_, index) =>
          _Slot((filter: filter, index: index), isWide: measures.isWide),
    ),
  );
}

/// What stands at [place] of the list.
class _Slot extends ConsumerWidget {
  const _Slot(this.place, {required this.isWide});

  final UploadRowPlace place;
  final bool isWide;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      switch (ref.watch(uploadRowProvider(place))) {
        UploadRowLoading() => SizedBox(
          height: isWide ? 62.5 : 50.5,
          child: RowShimmer(seed: place.index),
        ),
        UploadRowUnreadable() when _followsUnreadable(ref) =>
          const SizedBox.shrink(),
        UploadRowUnreadable() => StatusLine.failed(
          uploadRowsUnreadableText,
          action: (
            label: 'Try again',
            onTap: ref.watch(uploadsCommandsProvider).pressTryAgain,
          ),
        ),
        // The focus of one file's button must not go to that of the next.
        final UploadRowReady row => _FileRow(
          row,
          place: place,
          key: ValueKey(row.id),
        ),
      };

  /// Rows are read many at once, so one that failed is mostly not alone.
  bool _followsUnreadable(WidgetRef ref) =>
      place.index > 0 &&
      ref.watch(
        uploadRowProvider((
          filter: place.filter,
          index: place.index - 1,
        )).select((slot) => slot is UploadRowUnreadable),
      );
}

class _FileRow extends ConsumerWidget {
  const _FileRow(this.row, {super.key, required this.place});

  final UploadRowReady row;
  final UploadRowPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.watch(uploadsCommandsProvider);
    final sent = row.isSending ? ref.watch(uploadSentProvider(place)) : null;
    return JobRow(
      title: row.name,
      details: [
        row.statusText,
        ?(sent?.sizeText ?? row.sizeText),
        ?row.detailText,
      ],
      status: _statusOf(row),
      progress: sent == null ? null : (part: sent.fraction),
      buttons: [
        for (final UploadRowButton(:action, :isOn) in row.buttons)
          _button(
            action,
            isOn: isOn,
            onTap: () => commands.pressRowAction(row.id, action),
          ),
      ],
    );
  }

  Button _button(
    UploadRowAction action, {
    required bool isOn,
    required VoidCallback onTap,
  }) {
    final name = row.name;
    final (label, spoken) = switch (action) {
      .reviewTags => ('Review tags', 'Review tags for $name'),
      .retry => ('Retry', 'Retry $name'),
      .reselectFile => ('Reselect file', 'Reselect $name'),
      .showFiles => ('Show files', 'Show files in $name'),
      .uploadAnyway => ('Upload anyway', 'Upload $name anyway'),
      .showFile => ('Show file', 'Show $name in its folder'),
      .cancel => ('Cancel', 'Cancel $name'),
      .dismiss => ('Dismiss', 'Dismiss $name'),
    };
    return Button(
      label: label,
      spokenLabel: spoken,
      kind: action == .reviewTags ? .primary : .outlined,
      size: .low,
      enabled: isOn,
      onTap: onTap,
    );
  }

  /// Null while nothing is decided about the file, and once it is cancelled.
  static JobStatus? _statusOf(UploadRowReady row) => switch (row.state) {
    .imported || .expanded => .done,
    .reviewReady => row.needsAttention ? .incomplete : .done,
    .duplicate => .skipped,
    .failed || .rejected => .failed,
    .duplicateConflict => .incomplete,
    .sourceChanged => .incomplete,
    .needsReselect => .incomplete,
    .expired => .incomplete,
    .onOtherDevice => row.needsAttention ? .incomplete : null,
    .allocating ||
    .allocated ||
    .transferring ||
    .receiving ||
    .validating ||
    .reviewSubmitted ||
    .committing ||
    .cancelled ||
    .cancelling ||
    .unknown => null,
  };
}
