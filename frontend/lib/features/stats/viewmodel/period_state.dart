import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/stats_period.dart';

/// What the sync line, the frames, the period buttons and the picker over a
/// page of a period show.
abstract interface class PeriodState {
  SyncLine get syncLine;

  /// What the page may lack; null when nothing is known to be missing.
  String? get note;

  StatsFrame get frame;

  /// Null for all time, which has no other period.
  StatsPeriod? get period;

  /// 'Since March 2024', shown for all time; null when not known.
  String? get since;

  /// Null while it is closed.
  StatsPicker? get picker;
}
