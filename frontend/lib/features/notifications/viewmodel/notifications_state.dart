import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/count_text.dart';

final class NotificationsState extends ValueEqual {
  NotificationsState({
    required this.isPopupOpen,
    required List<NotificationRow> rows,
    required this.banner,
    required List<NotificationRow> moreBanners,
  }) : rows = List.unmodifiable(rows),
       moreBanners = List.unmodifiable(moreBanners);

  final bool isPopupOpen;

  /// All that the pop-up lists, whether it is open or not: the most severe
  /// first, those of one severity in the order in which they came, and what is
  /// over at the end.
  final List<NotificationRow> rows;

  /// The first of [rows] whose banner is not closed; null when there is none.
  final NotificationRow? banner;

  /// The others whose banner is not closed, in the order of [rows]. One line
  /// stands for them all: '+ 2 more notifications'.
  final List<NotificationRow> moreBanners;

  /// The number on the bell; null when there is none to show.
  int? get bellCount => rows.isEmpty ? null : rows.length;

  /// How many of [rows] there are, as a sentence.
  String get attentionText => rows.isEmpty
      ? 'Nothing needs your attention'
      : countText(rows.length, '1 needs your attention', 'need your attention');

  @override
  List<Object?> get fields => [isPopupOpen, rows, banner, moreBanners];
}

/// One notification, as the pop-up and its banner show it.
final class NotificationRow extends ValueEqual {
  const NotificationRow({
    required this.id,
    required this.severity,
    required this.title,
    required this.detail,
    required this.progress,
    required this.isOver,
    required this.leadsSomewhere,
  });

  /// What the commands take. Never shown.
  final String id;
  final ActivitySeverity severity;
  final String title;

  /// A sentence below the title.
  final String? detail;

  /// 0 to 1; null when unknown.
  final double? progress;

  /// Whether the work has ended or the condition no longer holds. [title] says
  /// so then.
  final bool isOver;

  /// Whether pressing its row in the pop-up goes anywhere.
  final bool leadsSomewhere;

  @override
  List<Object?> get fields => [
    id,
    severity,
    title,
    detail,
    progress,
    isOver,
    leadsSomewhere,
  ];
}
