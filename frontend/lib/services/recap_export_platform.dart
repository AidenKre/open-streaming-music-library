/// The platform side of saving and sharing a recap export. This interface
/// is the one seam tests fake. Model code: nothing from `ui/`.
library;

import 'dart:io';
import 'dart:ui' show Rect;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:path_provider/path_provider.dart' as pp;
import 'package:share_plus/share_plus.dart';

/// The kinds of file a recap exports.
enum RecapExportType {
  png('png', 'image/png', 'PNG image', 'public.png'),
  json('json', 'application/json', 'JSON', 'public.json');

  const RecapExportType(this.extension, this.mimeType, this.label, this.uti);

  final String extension;
  final String mimeType;
  final String label;

  /// The Apple uniform type identifier.
  final String uti;
}

/// What the OS share sheet reported.
enum RecapShareStatus {
  /// The user chose a share target.
  shared,

  /// The user closed the sheet without choosing one.
  dismissed,

  /// The sheet was shown but the platform cannot tell what the user did.
  unknown,
}

/// The platform's save panel, share sheet and temporary directory.
abstract interface class RecapExportPlatform {
  /// The platform has a save panel.
  bool get canSave;

  /// The platform's share sheet can share a file.
  bool get canShare;

  /// The save panel itself asks the user before replacing an existing file.
  bool get confirmsReplace;

  /// The directory temporary export files are written under.
  Future<Directory> temporaryDirectory();

  /// Shows the save panel; the chosen path, or null when cancelled.
  Future<String?> chooseSaveLocation({
    required String suggestedName,
    required RecapExportType type,
  });

  /// Opens the share sheet for the file at [path]. [origin] is where the
  /// sheet points from (global coordinates), where the platform needs one.
  Future<RecapShareStatus> share({
    required String path,
    required RecapExportType type,
    Rect? origin,
  });
}

/// The platform's save panel (`file_selector`) and share sheet
/// (`share_plus`). The plugin calls are injectable for tests.
class NativeRecapExportPlatform implements RecapExportPlatform {
  NativeRecapExportPlatform({
    required Capabilities capabilities,
    Future<fs.FileSaveLocation?> Function({
      String? suggestedName,
      List<fs.XTypeGroup> acceptedTypeGroups,
    })?
    getSaveLocation,
    Future<ShareResult> Function(ShareParams params)? share,
    Future<Directory> Function()? temporaryDirectory,
    Future<Directory> Function()? applicationCacheDirectory,
  }) : _capabilities = capabilities,
       _getSaveLocation = getSaveLocation ?? fs.getSaveLocation,
       _share = share ?? SharePlus.instance.share,
       _temporaryDirectory = temporaryDirectory ?? pp.getTemporaryDirectory,
       _applicationCacheDirectory =
           applicationCacheDirectory ?? pp.getApplicationCacheDirectory;

  final Capabilities _capabilities;
  final Future<fs.FileSaveLocation?> Function({
    String? suggestedName,
    List<fs.XTypeGroup> acceptedTypeGroups,
  })
  _getSaveLocation;
  final Future<ShareResult> Function(ShareParams params) _share;
  final Future<Directory> Function() _temporaryDirectory;
  final Future<Directory> Function() _applicationCacheDirectory;

  @override
  bool get canSave => _capabilities.canSaveThroughPanel;

  @override
  bool get canShare => _capabilities.canShareFiles;

  @override
  bool get confirmsReplace => _capabilities.savePanelConfirmsReplace;

  @override
  Future<Directory> temporaryDirectory() =>
      _capabilities.temporaryFolderIsPrivate
      ? _temporaryDirectory()
      : _applicationCacheDirectory();

  @override
  Future<String?> chooseSaveLocation({
    required String suggestedName,
    required RecapExportType type,
  }) async {
    final location = await _getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [
        fs.XTypeGroup(
          label: type.label,
          extensions: [type.extension],
          mimeTypes: [type.mimeType],
          uniformTypeIdentifiers: [type.uti],
        ),
      ],
    );
    return location?.path;
  }

  @override
  Future<RecapShareStatus> share({
    required String path,
    required RecapExportType type,
    Rect? origin,
  }) async {
    final result = await _share(
      ShareParams(
        files: [XFile(path, mimeType: type.mimeType)],
        sharePositionOrigin: origin,
      ),
    );
    return switch (result.status) {
      ShareResultStatus.success => RecapShareStatus.shared,
      ShareResultStatus.dismissed => RecapShareStatus.dismissed,
      // share_plus: shown, outcome unknown.
      ShareResultStatus.unavailable => RecapShareStatus.unknown,
    };
  }
}

final recapExportPlatformProvider = Provider<RecapExportPlatform>(
  (ref) =>
      NativeRecapExportPlatform(capabilities: ref.read(capabilitiesProvider)),
);
