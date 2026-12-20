// The import rules between the app's layers, as a scan of a lib/ tree.
import 'dart:io';

/// A feature `<f>` is `features/<f>/`. Its view-model files are
/// `features/<f>/viewmodel/**` and `features/<f>/<f>_viewmodel.dart`; its
/// public files are `<f>.dart` and `<f>_viewmodel.dart`. "In-app targets" are
/// files of this app; `dart:` and other packages are never judged.
enum LayeringRule {
  /// Covers every file under `features/` that is not a view-model file. Its
  /// in-app targets are only `models/`, `ui/design/`, `ui/common/` and
  /// `features/`.
  views,

  /// Covers the view-model files. No target under `ui/`, not `main.dart`, and
  /// under `features/` only its own view-model files and another feature's
  /// `<g>_viewmodel.dart`.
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
LayeringScan scanLayering(LayeringRule rule, Directory lib) =>
    throw UnimplementedError();
