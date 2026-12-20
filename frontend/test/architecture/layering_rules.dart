// The import rules between the app's layers, as a scan of a lib/ tree.
import 'dart:io';

/// A feature `<f>` is `features/<f>/`. Its view-model files are
/// `features/<f>/viewmodel/**` and `features/<f>/<f>_viewmodel.dart`; its
/// public files are `<f>.dart` and `<f>_viewmodel.dart`. "In-app targets" are
/// files of this app; `dart:` and other packages are never judged.
enum LayeringRule {
  /// Covers every file under `features/` that is not a view-model file. Its
  /// in-app targets are only `models/`, `ui/design/`, `ui/common/` and
  /// `features/`. That includes another feature's `<g>_viewmodel.dart`, for its
  /// interfaces and state providers; [publicFiles] bounds what else of it.
  views,

  /// Covers the view-model files. No target under `ui/`, not `main.dart`, and
  /// under `features/` only its own view-model files and another feature's
  /// `<g>_viewmodel.dart`. It exports only view-model files and `models/`, so
  /// that importing one never hands a view the layers below.
  viewModels,

  /// Covers `ui/design/`. Its in-app targets are only `ui/design/`.
  design,

  /// Covers every file under `features/`. A target in another feature is one
  /// of that feature's two public files.
  publicFiles,

  /// Covers every file under `features/`. No target under `ui/shell/`.
  shell,
}

/// One forbidden target of an import or export. Both paths are lib-relative.
typedef LayeringViolation = ({String file, String target});

/// `files` are the lib-relative files the rule covers.
typedef LayeringScan = ({
  List<String> files,
  List<LayeringViolation> violations,
});

/// Applies [rule] to the Dart files under [lib] (generated `.g.dart` files left
/// out). Every URI of an import or export counts, relative or
/// `package:frontend/`, conditional ones too. A folder that is not there
/// scans as empty.
LayeringScan scanLayering(LayeringRule rule, Directory lib) {
  final files = <String>[];
  final violations = <LayeringViolation>[];
  final folder = Directory(
    '${lib.path}/${rule == LayeringRule.design ? 'ui/design' : 'features'}',
  );
  if (folder.existsSync()) {
    for (final file in folder.listSync(recursive: true).whereType<File>()) {
      final path = file.path.substring(lib.path.length + 1);
      if (!path.endsWith('.dart') ||
          path.endsWith('.g.dart') ||
          !_covers(rule, path)) {
        continue;
      }
      files.add(path);
      for (final (:target, :export) in _targets(
        path,
        file.readAsStringSync(),
      )) {
        if (!_allows(rule, path, target, export: export)) {
          violations.add((file: path, target: target));
        }
      }
    }
  }
  return (files: files, violations: violations);
}

final _viewModelFile = RegExp(
  r'^features/([^/]+)/(viewmodel/|\1_viewmodel\.dart$)',
);

bool _covers(LayeringRule rule, String path) => switch (rule) {
  LayeringRule.views => !_viewModelFile.hasMatch(path),
  LayeringRule.viewModels => _viewModelFile.hasMatch(path),
  _ => true,
};

/// The `<f>` of `features/<f>/...`, or null for any other path.
String? _featureOf(String path) =>
    RegExp(r'^features/([^/]+)/').firstMatch(path)?.group(1);

bool _allows(
  LayeringRule rule,
  String file,
  String target, {
  required bool export,
}) {
  final feature = _featureOf(target);
  final ownFeature = feature != null && feature == _featureOf(file);
  final publicViewModel =
      target == 'features/$feature/${feature}_viewmodel.dart';
  return switch (rule) {
    LayeringRule.views => const [
      'models/',
      'ui/design/',
      'ui/common/',
      'features/',
    ].any(target.startsWith),
    LayeringRule.viewModels =>
      (!export ||
              _viewModelFile.hasMatch(target) ||
              target.startsWith('models/')) &&
          (target.startsWith('features/')
              ? publicViewModel || ownFeature && _viewModelFile.hasMatch(target)
              : !target.startsWith('ui/') && target != 'main.dart'),
    LayeringRule.design => target.startsWith('ui/design/'),
    LayeringRule.publicFiles =>
      feature == null ||
          ownFeature ||
          publicViewModel ||
          target == 'features/$feature/$feature.dart',
    LayeringRule.shell => !target.startsWith('ui/shell/'),
  };
}

// Strings are matched too, so that a `//` inside one is not taken as a comment.
final _stringOrComment = RegExp(
  r'''('[^'\n]*'|"[^"\n]*")|//[^\n]*|/\*[\s\S]*?\*/''',
);
final _directive = RegExp(
  r'''^\s*(import|export)\s+(['"][^;]*);''',
  multiLine: true,
);
// The `== 'value'` of a condition, which is a string but not a URI.
final _conditionValue = RegExp(r'''==\s*(['"])[^'"]*\1''');
final _quoted = RegExp(r'''['"]([^'"]+)['"]''');

/// The lib-relative targets of the imports and exports in [source], a file at
/// lib-relative [path]; `dart:` and other packages are dropped.
Iterable<({String target, bool export})> _targets(
  String path,
  String source,
) sync* {
  const own = 'package:frontend/';
  final code = source.replaceAllMapped(_stringOrComment, (m) => m[1] ?? ' ');
  for (final directive in _directive.allMatches(code)) {
    final export = directive[1] == 'export';
    final body = directive[2]!.replaceAll(_conditionValue, '');
    for (final match in _quoted.allMatches(body)) {
      final uri = match[1]!;
      if (uri.startsWith(own)) {
        yield (target: uri.substring(own.length), export: export);
      } else if (!uri.contains(':')) {
        final target = Uri.parse('/$path').resolve(uri).path.substring(1);
        yield (target: target, export: export);
      }
    }
  }
}
