// The Settings page shows the registered sections and their rows in the order
// they are listed.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/lastfm/lastfm_service.dart';
import 'package:frontend/ui/settings/settings_registry.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

void main() {
  late ProviderContainer c;
  setUp(() => c = ProviderContainer());
  tearDown(() => c.dispose());

  test('the sections in display order, each with rows', () {
    final sections = c.read(settingsSectionsProvider);
    expect(
      [for (final s in sections) (s.id, s.title, s.rows.length)],
      [
        ('playback', 'Playback quality', 1),
        ('downloads', 'Downloads', 1),
        ('notifications', 'Notifications', 1),
        ('home', 'Home', 2),
        ('library_tools', 'Library tools', 4),
        ('sync_storage', 'Sync & storage', 4),
        ('connection', 'Connection', 2),
        ('about', 'About', 1),
      ],
    );
  });

  test('the Library tools rows in display order', () {
    final libraryTools = c
        .read(settingsSectionsProvider)
        .singleWhere((s) => s.id == 'library_tools');
    expect(
      [for (final row in libraryTools.rows) row.isAvailable],
      [
        null, // Conversions
        libraryToolsAdvertisedProvider,
        duplicateReviewAdvertisedProvider,
        lastfmIntegrationsEntryProvider,
      ],
    );
  });

  test('the diagnostics rows in display order', () {
    expect(
      [for (final row in c.read(diagnosticsRowsProvider)) row.id],
      ['history', 'sign_in_storage', 'uploads', 'storage_cleanup'],
    );
  });
}
