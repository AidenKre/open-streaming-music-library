import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/models/bit_depth_text.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/sample_rate_text.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';

/// 'Info': what is known of the audio and the files of a track, a line each.
///
/// 'Size' is that of the file on the server; the size of a download stands with
/// 'On this device'. A size and a bit depth that are not known have no line.
class GetInfoFactsSection extends StatelessWidget {
  const GetInfoFactsSection(this.facts, {super.key, required this.measures});

  final GetInfoFacts facts;

  final GetInfoMeasures measures;

  static const _unknown = 'Unknown';

  @override
  Widget build(BuildContext context) {
    // Between two values that do not fit beside their labels.
    final gap = context.osml.space(.xs);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const Section('Info'),
        SizedBox(height: context.osml.space(.xxs)),
        for (final (label, value) in _lines)
          Padding(
            padding: EdgeInsets.only(
              left: context.osml.space(.xxs),
              top: gap,
              bottom: gap,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: measures.factHeight - 2 * gap,
              ),
              child: ValueLine(label: label, value: value),
            ),
          ),
      ],
    );
  }

  List<(String, String)> get _lines => [
    ('Codec', facts.codec ?? _unknown),
    ('Bitrate', _known(facts.bitrateKbps, (kbps) => '$kbps kbps')),
    ('Sample rate', _known(facts.sampleRateHz, formatSampleRate)),
    if (facts.bitDepth case final bits?) ('Bit depth', formatBitDepth(bits)),
    ('Duration', _known(facts.length, formatTrackTime)),
    ('Channels', _known(facts.channels, _channelsText)),
    if (facts.serverBytes case final bytes?)
      ('Size', formatBytesBriefly(bytes)),
    ('On this device', _deviceText),
    ('Path', facts.path),
  ];

  static String _known<T extends Object>(
    T? value,
    String Function(T value) textOf,
  ) => value == null ? _unknown : textOf(value);

  static String _channelsText(int channels) => switch (channels) {
    1 => '1 (mono)',
    2 => '2 (stereo)',
    _ => '$channels',
  };

  String get _deviceText {
    if (facts.isDownloadDamaged) {
      return 'Downloaded, but the file looks damaged';
    }
    if (!facts.isOnDevice) return 'Streamed, not downloaded';
    return joinKnownFacts([
      'Downloaded',
      facts.deviceQuality,
      if (facts.deviceBytes case final bytes?) formatBytesBriefly(bytes),
    ])!;
  }
}
