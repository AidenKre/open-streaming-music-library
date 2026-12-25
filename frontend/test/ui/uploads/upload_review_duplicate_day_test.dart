import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/uploads/upload_duplicate_banners.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';

import '../../helpers/duplicate_check_fixtures.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/test_container.dart';
import '../fake_uploads_controls.dart';

/// The review of one file.
class _Review implements UploadReview {
  _Review(this._item);

  final UploadItem _item;

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async => [_item];

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async =>
      const MetadataEdit.empty();

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  _openPageTests();
}

void _openPageTests() {
  test('a review that stays open names the day of another upload once that day '
      'is over', () async {
    final sent = DateTime(2026, 11, 9, 14, 2).millisecondsSinceEpoch;
    final clock = FakeClock(startUtcMs: sent);
    final container = testContainer(
      clock: clock,
      overrides: [
        appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
        uploadsOverviewProvider.overrideWithValue(
          fakeUploadsOverview(const []),
        ),
        uploadReviewIntentsProvider.overrideWithValue(
          (_) => const Stream.empty(),
        ),
        uploadReviewProvider.overrideWithValue(
          _Review(
            reviewItem(
              'i-2',
              batchUuid: 'b-2',
              check: duplicateCheckJson(
                matches: [
                  stagedMatchJson(
                    'i-1',
                    filename: 'x.flac',
                    batchCreatedAt: sent ~/ 1000,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    final review = container.read(uploadReviewControllerFactoryProvider)();
    addTearDown(review.dispose);
    await review.start('b-2');
    String headline() => review.current!.duplicates.banners.single.headline;

    expect(headline(), 'Same audio as x.flac in your upload from 2:02 PM');
    clock.advance(const Duration(days: 3));
    expect(
      headline(),
      'Same audio as x.flac in your upload from 9 Nov 2026, 2:02 PM',
    );
  });
}
