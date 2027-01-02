import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/scenarios/fakes/uploads_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Uploads page with its real view models over uploads in memory.
///
/// - `uploads`: a list with files that are sent, wait, are to be reviewed, have
///   failed and are done, shot 'Uploads'. For 'To review' that chip is chosen.
///   For 'One sent' a file has arrived, for 'Dismissed' a finished one leaves
///   the list, and for 'Left out' two files are picked, one of which cannot be
///   read. For 'All sent' nothing is left to upload.
/// - `uploads_states`: a file in every state.
/// - `uploads_cancel`: the question whether to cancel a folder, whose number
///   follows a file that arrives meanwhile, and the list after the answer.
/// - `uploads_offline`: the first list without a network.
/// - `uploads_busy`: the first list while the server has too much to do.
/// - `uploads_elsewhere`: files that another device sends.
/// - `uploads_empty`: without any upload.
/// - `uploads_unreadable`: a list that cannot be read, and then can.
/// - `uploads_folder`: a folder that is added: while it is read, the question
///   what to upload, and the upload after the answer.
/// - `uploads_zip`: the files of an unpacked ZIP, which cannot be read at
///   first and then can.
List<Scenario> uploadsScenarios() => const [
  Scenario(name: 'uploads', open: _run),
  Scenario(name: 'uploads_states', open: _states),
  Scenario(name: 'uploads_cancel', open: _cancel),
  Scenario(name: 'uploads_offline', open: _offline),
  Scenario(name: 'uploads_busy', open: _busy),
  Scenario(name: 'uploads_elsewhere', open: _elsewhere),
  Scenario(name: 'uploads_empty', open: _empty),
  Scenario(name: 'uploads_unreadable', open: _unreadable),
  Scenario(name: 'uploads_folder', open: _folder),
  Scenario(name: 'uploads_zip', open: _zip),
];

/// The files of the approved pages.
final List<UploadIntentRecord> _files = [
  uploadedFile('Still Air.flac', .transferring, megabytes: 18),
  uploadedFile('Open Light.flac', .transferring, megabytes: 24),
  uploadedFile('Lantern Bus.flac', .allocated, megabytes: 30),
  uploadedFile('Late Rain.mp3', .reviewReady, megabytes: 5.4),
  uploadedFile(
    'Winter Gate.flac',
    .failed,
    megabytes: 41,
    errorCode: 'storage_limit_exceeded',
  ),
  uploadedFile('Low Hour.flac', .imported, megabytes: 29),
  uploadedFile('Copper Sky.flac', .duplicate, megabytes: 26, runId: 'picked'),
];

const _sent = {'Still Air.flac': 5.3, 'Open Light.flac': 19.0};

ScenarioScreen _screen(
  ScenarioUploads uploads, {
  required String label,
  Widget home = const UploadsPage(),
  List<Override> overrides = const [],
  List<ScenarioStep> Function(WidgetRef Function() ref)? then,
}) {
  late WidgetRef ref;
  return ScenarioScreen(
    home: home,
    overrides: [...uploads.overrides, ...overrides],
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      ScenarioStep(label: label, action: 'open'),
      ...?then?.call(() => ref),
    ],
  );
}

ScenarioScreen _run() {
  final uploads = ScenarioUploads(files: _files, sentMegabytes: _sent);
  return _screen(
    uploads,
    label: 'Uploads',
    then: (ref) {
      UploadsCommands commands() => ref().read(uploadsCommandsProvider);
      return [
        ScenarioStep(
          label: 'To review',
          action: 'choose the files to review',
          run: () async => commands().chooseFilter(.toReview),
        ),
        ScenarioStep(
          label: 'One sent',
          action: 'end an upload',
          run: () async {
            commands().chooseFilter(.all);
            uploads.move('Still Air.flac', .reviewReady);
          },
        ),
        ScenarioStep(
          label: 'Dismissed',
          action: 'dismiss a finished file',
          run: () async => commands().pressRowAction('Low Hour.flac', .dismiss),
        ),
        ScenarioStep(
          label: 'Left out',
          action: 'add two files',
          run: () async {
            uploads.picked = UploadSelection(
              sources: [
                FileUploadSource(
                  path: '/music/Slow Tide.flac',
                  displayName: 'Slow Tide.flac',
                  length: 22000000,
                ),
              ],
              unavailable: const ['North Pier.flac'],
            );
            ref().read(uploadAddingCommandsProvider).pressAddFiles();
          },
        ),
        ScenarioStep(
          label: 'All sent',
          action: 'end the other uploads',
          run: () async {
            for (final name in const [
              'Slow Tide.flac',
              'Open Light.flac',
              'Lantern Bus.flac',
            ]) {
              uploads.move(name, .imported);
            }
          },
        ),
      ];
    },
  );
}

ScenarioScreen _states() => _screen(
  ScenarioUploads(
    files: [
      for (final state in UploadItemState.values)
        uploadedFile('${state.name}.flac', state, megabytes: 20),
    ],
  ),
  label: 'Every state',
);

ScenarioScreen _cancel() {
  final uploads = ScenarioUploads(
    files: [
      for (final file in _files)
        uploadedFile(
          file.displayName,
          file.state,
          megabytes: 20,
          runId: 'folder',
        ),
    ],
    runs: [uploadedFolder('folder', label: 'New Music', count: 7)],
    sentMegabytes: _sent,
  );
  return _screen(
    uploads,
    label: 'Folder',
    then: (ref) {
      UploadRunsCommands commands() => ref().read(uploadRunsCommandsProvider);
      return [
        ScenarioStep(
          label: 'Asked',
          action: 'cancel the folder',
          run: () async => commands().pressCancelRun('folder'),
        ),
        ScenarioStep(
          label: 'One less',
          action: 'end an upload',
          run: () async => uploads.move('Still Air.flac', .reviewReady),
        ),
        ScenarioStep(
          label: 'Cancelled',
          action: 'answer yes',
          run: () async => commands().confirmCancelRun(),
        ),
      ];
    },
  );
}

ScenarioScreen _offline() =>
    _screen(ScenarioUploads(files: _files, isOffline: true), label: 'Offline');

ScenarioScreen _busy() => _screen(
  ScenarioUploads(
    files: _files,
    sentMegabytes: _sent,
    usage: const UploadUsage(
      limit: SizeLimitUnknown(),
      waitingToCheck: 3,
      backgroundPaused: true,
      // 14 March 2027, noon UTC.
      reviewExpiresAt: 1805025600,
    ),
  ),
  label: 'Server busy',
);

ScenarioScreen _elsewhere() => _screen(
  ScenarioUploads(
    files: [
      uploadedFile(
        'Still Air.flac',
        .receiving,
        megabytes: 18,
        isPickedHere: false,
      ),
      uploadedFile(
        'Open Light.flac',
        .onOtherDevice,
        megabytes: 24,
        isPickedHere: false,
      ),
      uploadedFile('Lantern Bus.flac', .onOtherDevice, isPickedHere: false),
    ],
    sendingElsewhere: const {'Still Air.flac', 'Open Light.flac'},
  ),
  label: 'Another device',
);

ScenarioScreen _empty() => _screen(ScenarioUploads(), label: 'Empty');

ScenarioScreen _unreadable() {
  final uploads = ScenarioUploads(files: _files, isUnreadable: true);
  return _screen(
    uploads,
    label: 'Not read',
    then: (ref) => [
      ScenarioStep(
        label: 'Read',
        action: 'try again',
        run: () async {
          uploads.isUnreadable = false;
          ref().read(uploadsCommandsProvider).pressTryAgain();
        },
      ),
    ],
  );
}

ScenarioScreen _folder() {
  final uploads = ScenarioUploads(
    folder: '/music/New Music',
    walk: FolderWalkResult.named(
      '/music/New Music',
      const ['Still Air.flac', 'Open Light.flac'],
      bytesFound: 42000000,
      otherFiles: 3,
      unreadableFolders: 1,
    ),
  );
  return _screen(
    uploads,
    label: 'No uploads',
    // A phone picks no folder.
    overrides: [
      capabilitiesProvider.overrideWithValue(
        const Capabilities(platform: .macOS),
      ),
    ],
    then: (ref) {
      UploadAddingCommands commands() =>
          ref().read(uploadAddingCommandsProvider);
      return [
        ScenarioStep(
          label: 'Reading',
          action: 'add a folder',
          run: () async {
            uploads.reading = Completer();
            commands().pressAddFolder();
          },
        ),
        ScenarioStep(
          label: 'Asked',
          action: 'end the read',
          run: () async => uploads.reading!.complete(),
        ),
        ScenarioStep(
          label: 'Uploading',
          action: 'upload the folder',
          run: () async => commands().confirmFolder(),
        ),
      ];
    },
  );
}

const _archive = OpenUploadChildren(
  batchUuid: 'batch of Jazz.zip',
  itemUuid: 'Jazz.zip',
);

UploadItem _member(String name, UploadItemState state) => UploadItem(
  itemUuid: name,
  batchUuid: _archive.batchUuid,
  parentItemUuid: _archive.itemUuid,
  filename: name,
  selectionIndex: 0,
  rawState: state.wireName,
  expectedBytes: null,
  reviewVersion: 0,
  error: null,
  duplicateCheck: null,
);

ScenarioScreen _zip() {
  final uploads = ScenarioUploads(
    files: [uploadedFile('Jazz.zip', .expanded, megabytes: 90)],
    archive: [
      _member('Late Rain.mp3', .reviewReady),
      _member('Low Hour.flac', .imported),
      _member('Copper Sky.flac', .duplicate),
    ],
    isArchiveUnreadable: true,
  );
  return _screen(
    uploads,
    label: 'Not read',
    home: const UploadChildrenPage(_archive),
    then: (ref) => [
      ScenarioStep(
        label: 'Files',
        action: 'try again',
        run: () async => ref()
            .read(uploadChildrenCommandsProvider(_archive))
            .pressTryAgain(),
      ),
    ],
  );
}
