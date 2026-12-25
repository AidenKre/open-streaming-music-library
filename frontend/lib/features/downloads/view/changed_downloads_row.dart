import 'package:flutter/widgets.dart';

/// The key of the row that opens the sheet of the changed downloads.
const changedDownloadsRowKey = ValueKey('downloads.changed');

/// '3 downloads changed on the server', with Review, which opens their sheet.
class ChangedDownloadsRow extends StatelessWidget {
  const ChangedDownloadsRow({required this.count})
    : super(key: changedDownloadsRowKey);

  /// At least 1.
  final int count;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
