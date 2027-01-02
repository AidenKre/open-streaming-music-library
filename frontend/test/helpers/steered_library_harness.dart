import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/misc.dart' show Override;

import 'activity_fakes.dart';
import 'fake_session_service.dart';
import 'library_harness.dart';
import 'steered_reads.dart';

/// A [LibraryHarness] for a page of the library: its reads can be held up or
/// fail, and the download manager, the session and what the device can play are
/// faked too.
abstract class SteeredLibraryHarness extends LibraryHarness {
  SteeredLibraryHarness({required super.offline, required CodecSupport codecs})
    : _codecs = codecs;

  final CodecSupport _codecs;
  final downloads = FakeDownloadManager();
  final session = FakeSessionService();
  late final reads = SteeredReads(db);

  @override
  List<Override> get overrides => [
    downloadManagerProvider.overrideWithValue(downloads),
    sessionServiceProvider.overrideWithValue(session),
    browseRepositoryProvider.overrideWithValue(reads),
    codecSupportProvider.overrideWithValue(_codecs),
  ];
}
