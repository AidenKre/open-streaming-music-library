import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@visibleForTesting
const backupChannel = MethodChannel('aiden_music/backup');

/// Keeps [folder] and what is in it out of iCloud and computer backups. Only
/// iPhone and iPad are asked. Never throws: a failure is logged.
Future<void> excludeFromBackup(Directory folder) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return;
  try {
    final done = await backupChannel.invokeMethod<bool>(
      'excludeFromBackup',
      folder.path,
    );
    if (done != true) _logFailure('refused');
  } catch (e) {
    _logFailure('${e.runtimeType}');
  }
}

void _logFailure(String reason) => developer.log(
  'folder not kept out of backup: $reason',
  name: 'BackupExclusion',
);
