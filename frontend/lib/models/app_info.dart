// Client mirror of the backend `GET /app/info` bootstrap blob. The home for
// app-global facts, cached client-side and consulted to decide what a user
// may edit.

import 'package:frontend/models/feature_blocks.dart';

class FieldDescriptor {
  final String key;
  final String label;

  /// Open string set (text/int/year/enum/bool) so a new type doesn't force a
  /// refactor of the form switch.
  final String valueType;
  final bool editable;

  const FieldDescriptor({
    required this.key,
    required this.label,
    required this.valueType,
    this.editable = true,
  });

  factory FieldDescriptor.fromJson(Map<String, dynamic> json) {
    return FieldDescriptor(
      key: json['key'] as String,
      label: json['label'] as String,
      valueType: json['valueType'] as String,
      editable: json['editable'] as bool? ?? true,
    );
  }
}

class EntityInfo {
  final List<FieldDescriptor> fields;

  /// Non-mutation operations (e.g. a future master-type conversion). Empty
  /// for now; kept so later features extend the blob, not add endpoints.
  final List<String> actions;

  const EntityInfo({this.fields = const [], this.actions = const []});

  factory EntityInfo.fromJson(Map<String, dynamic> json) {
    final rawFields = (json['fields'] as List<dynamic>? ?? const []);
    final rawActions = (json['actions'] as List<dynamic>? ?? const []);
    return EntityInfo(
      fields: rawFields
          .map(
            (f) =>
                FieldDescriptor.fromJson(Map<String, dynamic>.from(f as Map)),
          )
          .toList(),
      actions: rawActions.map((a) => a as String).toList(),
    );
  }
}

/// Whether a *source* codec (as stored in `trackmetadata.codec`, i.e.
/// ffprobe's `codec_name`) is lossless. Null for a codec this client doesn't
/// recognise -- callers fall back to a generic warning rather than guessing.
///
/// Targets carry their own server-advertised [ConversionTargetInfo.isLossless];
/// this is the one client-side home for classifying an arbitrary source
/// codec, so a new codec is one edit here.
bool? isLosslessCodec(String? codec) {
  if (codec == null) return null;
  final c = codec.toLowerCase();
  if (c.startsWith('pcm_')) return true;
  if (_losslessCodecs.contains(c)) return true;
  if (_lossyCodecs.contains(c)) return false;
  return null;
}

/// Whether a stale download's audio matches the current master, so only its
/// tags or artwork changed on the server: the same codec (any case) and
/// either a lossless codec (a lossless master can't be re-encoded to its own
/// codec -- the server rejects that as a no-op -- so its audio is unchanged
/// whatever the bitrates say) or bitrates within 1 kbps. The tolerance is
/// needed because the server's `X-Audio-Bitrate-Kbps` header (stored as the
/// downloaded bitrate) is the TRUNCATED master bitrate, so 899.7 kbps
/// downloads as 899. An unknown codec never matches; an unknown bitrate
/// matches only for a lossless codec.
bool isDownloadedAudioUnchanged({
  required String? downloadedCodec,
  required String? codec,
  required double? downloadedBitrateKbps,
  required double? bitrateKbps,
}) =>
    downloadedCodec != null &&
    codec != null &&
    downloadedCodec.toLowerCase() == codec.toLowerCase() &&
    ((isLosslessCodec(codec) ?? false) ||
        (downloadedBitrateKbps != null &&
            bitrateKbps != null &&
            (downloadedBitrateKbps - bitrateKbps).abs() <= 1));

const _losslessCodecs = {'flac', 'alac', 'wav', 'pcm', 'wavpack', 'ape'};
const _lossyCodecs = {'aac', 'mp3', 'opus', 'vorbis'};

class ConversionTargetInfo {
  final String codec;
  final bool isLossless;

  const ConversionTargetInfo({required this.codec, required this.isLossless});

  factory ConversionTargetInfo.fromJson(Map<String, dynamic> json) {
    return ConversionTargetInfo(
      codec: json['codec'] as String,
      isLossless: json['is_lossless'] as bool,
    );
  }
}

class ConversionCapabilities {
  final List<ConversionTargetInfo> targets;
  final List<int> bitratePresets;

  const ConversionCapabilities({
    this.targets = const [],
    this.bitratePresets = const [],
  });

  /// Every target this build supports, minus the hard no-op (a lossless
  /// target that's the same codec as [sourceCodec]). Lossy same-codec stays
  /// in the list: the client warns, and the server refuses it when the
  /// target bitrate is at or above the source's minus 8 kbps (the person
  /// then reads the server's sentence).
  List<ConversionTargetInfo> allowedFor(String? sourceCodec) {
    if (sourceCodec == null) return targets;
    return targets
        .where((t) => !(t.isLossless && t.codec == sourceCodec))
        .toList();
  }

  factory ConversionCapabilities.fromJson(Map<String, dynamic> json) {
    final rawTargets = (json['targets'] as List<dynamic>? ?? const []);
    final rawPresets = (json['bitrate_presets'] as List<dynamic>? ?? const []);
    return ConversionCapabilities(
      targets: rawTargets
          .map(
            (t) => ConversionTargetInfo.fromJson(
              Map<String, dynamic>.from(t as Map),
            ),
          )
          .toList(),
      bitratePresets: rawPresets.map((p) => p as int).toList(),
    );
  }
}

class AppInfo {
  final Map<String, EntityInfo> entities;
  final ConversionCapabilities conversion;

  const AppInfo({
    this.entities = const {},
    this.conversion = const ConversionCapabilities(),
    this.features = const FeatureBlocks(),
    this.fromCache = false,
    this.isBuiltInDefault = false,
  });

  /// True when this came from the prefs-cached blob or the built-in default,
  /// false when parsed from a server response on this read. Shows features in
  /// the UI; never enables a network action by itself.
  final bool fromCache;

  /// True for the client's built-in fallback (no live answer, no usable
  /// cache): nothing is known about the server's features, so an absent
  /// block means unknown, not "not offered".
  final bool isBuiltInDefault;

  /// This blob marked as cache-sourced.
  AppInfo asCached() => AppInfo(
    entities: entities,
    conversion: conversion,
    features: features,
    fromCache: true,
    isBuiltInDefault: isBuiltInDefault,
  );

  /// This blob marked as the built-in fallback (also cache-sourced).
  AppInfo asBuiltInDefault() => AppInfo(
    entities: entities,
    conversion: conversion,
    features: features,
    fromCache: true,
    isBuiltInDefault: true,
  );

  /// The typed feature blocks; an absent block means unsupported.
  final FeatureBlocks features;

  EntityInfo? entity(String name) => entities[name];

  /// Whether the server supports history sync (version 1 or later).
  bool get supportsHistory => features.history != null;

  /// Each part reads on its own: an entity or the conversion block that does
  /// not match the schema (a server of another version) is left out, and the
  /// rest of the blob, the feature blocks included, still reads.
  factory AppInfo.fromJson(Map<String, dynamic> json) {
    final entities = <String, EntityInfo>{};
    final rawEntities = json['entities'];
    if (rawEntities is Map) {
      for (final entry in rawEntities.entries) {
        try {
          entities[entry.key as String] = EntityInfo.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
        } on TypeError {
          continue;
        }
      }
    }
    var conversion = const ConversionCapabilities();
    final rawConversion = json['conversion'];
    if (rawConversion is Map) {
      try {
        conversion = ConversionCapabilities.fromJson(
          Map<String, dynamic>.from(rawConversion),
        );
      } on TypeError {
        conversion = const ConversionCapabilities();
      }
    }
    return AppInfo(
      entities: entities,
      conversion: conversion,
      features: FeatureBlocks.fromJson(json),
    );
  }
}
