import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart' show UploadRow;
import 'package:frontend/ui/uploads/upload_explained.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';

/// The files of one unpacked ZIP. Borrows the Uploads page's [controls]
/// (which owns and disposes it). Closing the page ends the reads of its list.
class UploadChildrenPage extends StatefulWidget {
  const UploadChildrenPage({
    super.key,
    required this.controls,
    required this.parent,
  });
  final UploadsControls controls;
  final UploadRow parent;

  @override
  State<UploadChildrenPage> createState() => _UploadChildrenPageState();
}

class _UploadChildrenPageState extends State<UploadChildrenPage> {
  UploadsControls get controls => widget.controls;
  UploadRow get parent => widget.parent;

  @override
  void dispose() {
    controls.closeChildren(parent.itemUuid);
    super.dispose();
  }

  /// The review may have changed the archive's files: read them again while
  /// this page is still open.
  void _reviewed() {
    if (!mounted) return;
    unawaited(
      controls.loadChildren(parent.batchUuid, parent.itemUuid, quiet: true),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        parent.displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
    body: ListenableBuilder(
      listenable: controls,
      builder: (context, _) => switch (controls.childrenOf(parent.itemUuid)) {
        ChildListLoaded(:final children) => _Files(
          zip: children,
          controls: controls,
          parent: parent,
          onReviewed: _reviewed,
        ),
        ChildListFailed() => _failed(),
        ChildListGone(:final text) => Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(text, textAlign: TextAlign.center),
          ),
        ),
        // Not asked for yet (a single frame: Show files asks first).
        ChildListLoading() || null => _loading(),
      },
    ),
  );

  Widget _loading() {
    // Behind a paused network the load can wait a long time: say why.
    final overview = controls.overview;
    final why = overview?.serverActionsEnabled == false
        ? overview!.actionsOffText
        : null;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          if (why != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(why, textAlign: TextAlign.center),
            ),
        ],
      ),
    );
  }

  Widget _failed() {
    final overview = controls.overview;
    final canRetry = overview?.serverActionsEnabled ?? false;
    final retry = TextButton(
      onPressed: canRetry
          ? () => controls.loadChildren(parent.batchUuid, parent.itemUuid)
          : null,
      child: const Text('Try again'),
    );
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text("Couldn't load the files in this archive."),
            overview == null ? retry : explainedWhenOff(overview, retry),
          ],
        ),
      ),
    );
  }
}

class _Files extends StatelessWidget {
  const _Files({
    required this.zip,
    required this.controls,
    required this.parent,
    required this.onReviewed,
  });
  final ZipChildren zip;
  final UploadsControls controls;
  final UploadRow parent;
  final VoidCallback onReviewed;

  Future<void> _review(BuildContext context, UploadChildRow child) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => UploadReviewPage(
          batchUuid: parent.batchUuid,
          startAt: child.itemUuid,
        ),
      ),
    );
    onReviewed();
  }

  Widget _reviewButton(BuildContext context, UploadChildRow child) {
    final button = TextButton(
      onPressed: controls.overview?.serverActionsEnabled == true
          ? () => _review(context, child)
          : null,
      child: Text(
        'Review tags',
        semanticsLabel: 'Review tags for ${child.displayName}',
      ),
    );
    final overview = controls.overview;
    return overview == null ? button : explainedWhenOff(overview, button);
  }

  /// The next server page could not be read: say so, and ask again only
  /// when the person taps Try again.
  Widget _moreFailedRow() {
    final overview = controls.overview;
    final retry = TextButton(
      onPressed: overview?.serverActionsEnabled ?? false
          ? () => controls.loadMoreChildren(parent.itemUuid, retry: true)
          : null,
      child: const Text('Try again'),
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          const Text("Couldn't load more files."),
          overview == null ? retry : explainedWhenOff(overview, retry),
        ],
      ),
    );
  }

  /// How many rows before its end the list asks for the next server page.
  static const _nearEnd = 20;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final more = controls.childrenHaveMore(parent.itemUuid);
    final moreFailed = more && controls.childrenLoadFailed(parent.itemUuid);
    final count = zip.children.length;
    return ListView.builder(
      itemCount: count + 1 + (more ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == 0) {
          // The counts cover every file only once every page is read.
          return more
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    zip.countsText,
                    style: theme.textTheme.bodyMedium,
                  ),
                );
        }
        if (more && !moreFailed && i >= count - _nearEnd) {
          unawaited(controls.loadMoreChildren(parent.itemUuid));
        }
        if (i > count && moreFailed) return _moreFailedRow();
        if (i > count) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final child = zip.children[i - 1];
        return Padding(
          key: ValueKey('upload-child-${child.itemUuid}'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: child.displayName,
                child: Text(
                  child.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge,
                ),
              ),
              Text(child.statusText, style: theme.textTheme.bodySmall),
              if (child.detailText != null)
                Text(
                  child.detailText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: child.needsAttention
                        ? theme.colorScheme.error
                        : null,
                  ),
                ),
              if (child.offersReviewTags)
                Align(
                  alignment: Alignment.centerLeft,
                  child: _reviewButton(context, child),
                ),
            ],
          ),
        );
      },
    );
  }
}
