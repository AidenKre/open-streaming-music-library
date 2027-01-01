import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/ui/design/notice_sign.dart';

NoticeSeverity noticeSeverityOf(ActivitySeverity severity) =>
    switch (severity) {
      .info => .info,
      .warning => .warning,
      .error => .error,
    };
