import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';

/// The name of the setting, and of the question that changes it.
const downloadQualityName = 'Download quality';

/// What a quality is asked for.
sealed class QualityPurpose extends ValueEqual {
  const QualityPurpose();
}

/// For all downloads that name no quality of their own, from now on.
final class SetDefaultQuality extends QualityPurpose {
  const SetDefaultQuality();

  @override
  List<Object?> get fields => const [];
}

/// For one download of [scope], which starts with the choice.
final class DownloadInQuality extends QualityPurpose {
  const DownloadInQuality(this.scope);

  final LibraryScope scope;

  @override
  List<Object?> get fields => [scope];
}

/// How a question for a quality ended.
enum QualityAnswer {
  cancelled,

  /// The default is stored; or each track of the download is queued, loads or
  /// is on the device, and a toast has said so.
  done,

  /// A toast has said so already.
  failed,
}

/// The open question for a quality.
final class DownloadQualityPrompt extends ValueEqual {
  DownloadQualityPrompt({
    required this.purpose,
    required List<QualityChoice> choices,
    required this.chosen,
  }) : choices = List.unmodifiable(choices);

  final QualityPurpose purpose;

  /// From the highest quality to the lowest.
  final List<QualityChoice> choices;

  /// The [QualityChoice.quality] in use where the default is set; null for one
  /// download, which has none until it starts.
  final String? chosen;

  @override
  List<Object?> get fields => [purpose, choices, chosen];
}

/// One quality to choose, as a person reads it.
final class QualityChoice extends ValueEqual {
  const QualityChoice({
    required this.quality,
    required this.label,
    required this.usage,
    required this.compactUsage,
    required this.mark,
  });

  /// What the commands take. Never shown.
  final String quality;

  /// '192 kbps'.
  final String label;

  /// What it uses: 'AAC · about 86 MB an hour'.
  final String usage;

  /// [usage] in fewer words, for a compact layout.
  final String compactUsage;

  /// 'In use' or 'Default' at the quality that is set, else null.
  final String? mark;

  @override
  List<Object?> get fields => [quality, label, usage, compactUsage, mark];
}
