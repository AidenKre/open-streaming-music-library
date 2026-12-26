import 'package:frontend/features/suggestions/viewmodel/suggestion_picks.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// A pick with what the app knows of it now.
typedef SuggestedTrack = ({
  TrackUI track,
  TrackMarks marks,

  /// Why it does not play now; null when it does.
  String? playOffReason,
});

/// What has been read of one rail; see `RailRows`.
typedef SuggestionRailReading = ({
  SuggestionRail rail,
  List<SuggestedTrack>? tracks,
  int pickRound,
  bool isEmptiedByFilter,
  bool hasFailed,
});

/// The rails to show, from the top.
typedef SuggestionsReading = ({
  /// What the commands act on. It can be ahead of the rest.
  SuggestionPicks picks,
  bool alwaysShowsRowMenu,
  List<SuggestionRailReading> rails,
});

/// The one provider the view model watches, so that no change reaches it while
/// the rails are not drawn (see `keepForSession`).
final suggestionsReadingProvider = Provider.autoDispose<SuggestionsReading>((
  ref,
) {
  final picks = ref.watch(suggestionPicksProvider);
  final marks = watchTrackMarks(ref, [
    for (final rail in SuggestionRail.values) ...?picks[rail]?.tracks,
  ]);
  final codecs = ref.watch(codecSupportProvider);
  final onlyDownloadsPlay = ref.watch(streamsUnavailableNowProvider);
  final isOffline = ref.watch(offlineModeProvider);
  SuggestedTrack read(TrackUI track) => (
    track: track,
    marks: marks[track.uuidId]!,
    playOffReason: playOffReasonOf(
      codecs.availabilityOf([track], offline: onlyDownloadsPlay),
      isOffline: isOffline,
    ),
  );
  return (
    picks: picks,
    alwaysShowsRowMenu: ref
        .watch(capabilitiesProvider)
        .showsRowMenuButtonAlways,
    rails: [
      for (final rail in SuggestionRail.values)
        if (picks[rail] case final shown?)
          (
            rail: rail,
            tracks: shown.tracks?.map(read).toList(growable: false),
            pickRound: shown.pickRound,
            isEmptiedByFilter: shown.isEmptiedByFilter,
            hasFailed: shown.hasFailed,
          ),
    ],
  );
});
