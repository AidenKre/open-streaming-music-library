import 'package:flutter/foundation.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/ui/home/home_sections.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';

/// Scripted Home suggestion rails for shell tests: both rails are ready at
/// once, without the real suggestion queries. [tracks] fill the Rediscover
/// rail; the other rail is empty. Every visibility change the shell forwards
/// is kept in [visible].
///
/// Tears down: nothing itself. Give each mounted shell its own instance and
/// register `ref.onDispose(fake.dispose)` in the provider override.
class FakeHomeSuggestionsControls extends ChangeNotifier
    implements HomeSuggestionsControls {
  FakeHomeSuggestionsControls({List<TrackUI> tracks = const []})
    : _tracks = tracks;

  final List<TrackUI> _tracks;

  /// Each `setHomeVisible` call, in order.
  final visible = <bool>[];

  @override
  void setHomeVisible(bool v) => visible.add(v);
  @override
  SuggestionRailState stateOf(SuggestionRail rail) => SuggestionRailReady(
    tracks: rail == SuggestionRail.rediscover ? _tracks : const [],
    emptiedByFilter: false,
    resetToken: 0,
    showNotice: false,
  );
  @override
  void setRailEngagement(SuggestionRail rail, RailEngagement e) {}
  @override
  void refreshRail(SuggestionRail rail) {}
  @override
  void retry(SuggestionRail rail) {}
  @override
  Future<PlaybackOutcome> playTrack(TrackUI track) async => const Accepted(1);
}
