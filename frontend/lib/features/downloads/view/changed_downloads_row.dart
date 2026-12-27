import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/view/changed_downloads_sheet.dart';
import 'package:frontend/features/downloads/view/text_beside_button.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_route.dart';

/// The key of the button that opens the sheet of the changed downloads.
const reviewChangedDownloadsKey = ValueKey('downloads.changed.review');

/// '3 downloads changed on the server', with Review, which opens their sheet.
class ChangedDownloadsRow extends StatelessWidget {
  const ChangedDownloadsRow({super.key, required this.count});

  /// At least 1.
  final int count;

  @override
  Widget build(BuildContext context) => TextBesideButton(
    text: Text(
      '${countText(count, '1 download', 'downloads')} changed on the server',
      style: context.osml
          .type(.body)
          .copyWith(
            color: context.osml.color(.text),
            fontWeight: FontWeight.w600,
          ),
    ),
    button: Button(
      key: reviewChangedDownloadsKey,
      label: 'Review',
      size: .low,
      onTap: () => showPanel<void>(
        context,
        builder: (_) => const ChangedDownloadsSheet(),
      ),
    ),
  );
}
