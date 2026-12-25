import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/deletion/deletion_text.dart';

void main() {
  _wordTests();
}

void _wordTests() {
  test('a review without Refresh never names it, and says the rest as '
      'before', () {
    for (final verdict in PreviewVerdict.values) {
      final text = previewVerdictText(verdict, offersRefresh: false);
      expect(text.toLowerCase(), isNot(contains('refresh')));
      expect(text, isNotEmpty);
    }
    expect(
      previewVerdictText(PreviewVerdict.conflict, offersRefresh: false),
      'This track changed since you selected it.',
    );
    expect(
      previewVerdictText(PreviewVerdict.busy, offersRefresh: false),
      previewVerdictText(PreviewVerdict.busy),
    );
    for (final needsRefresh in [true, false]) {
      expect(
        notConfirmableText(needsRefresh: needsRefresh, offersRefresh: false),
        "This track can't be deleted as it is.",
      );
    }
  });
}
