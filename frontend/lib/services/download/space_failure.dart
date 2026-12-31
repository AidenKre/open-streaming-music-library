import 'dart:io';

import 'package:flutter/foundation.dart';

/// `ENOSPC`, the full-device error on Android, iOS, macOS and Linux.
const Set<int> posixNoSpaceCodes = {28};

/// The error codes a full device gives on [platform]. Windows reports its own
/// codes: `ERROR_HANDLE_DISK_FULL` and `ERROR_DISK_FULL`.
Set<int> noSpaceCodesFor(TargetPlatform platform) =>
    platform == TargetPlatform.windows ? const {39, 112} : posixNoSpaceCodes;

/// Whether [error] is the file system refusing a write for lack of space.
bool isOutOfSpace(Object error, Set<int> codes) =>
    codes.contains(switch (error) {
      FileSystemException(:final osError) => osError?.errorCode,
      OSError(:final errorCode) => errorCode,
      _ => null,
    });
