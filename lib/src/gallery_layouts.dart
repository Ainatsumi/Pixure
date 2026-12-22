import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_storage.dart';

enum GallerySource { pixiv, local }

enum GalleryOption {
  collapsed,
  compact,
  manualPaging,
  hideTitles,
  hideFeature,
  hideInfo,
  preloadAdjacent,
  previewUpdates,
}

class GalleryLayouts extends ChangeNotifier {
  final _options = <GalleryOption>{};
  int _accent = 0;
  String? _downloadDirectory;
  String? get downloadDirectory => _downloadDirectory;

  Future<void> setDownloadDirectory(String? value) {
    _downloadDirectory = value;
    notifyListeners();
    return _save();
  }

  int get accent => _accent;
  bool enabled(GalleryOption option) => _options.contains(option);

  Future<void> change(GalleryOption option) {
    if (!_options.remove(option)) _options.add(option);
    notifyListeners();
    return _save();
  }

  Future<void> setAccent(int value) {
    _accent = value;
    notifyListeners();
    return _save();
  }

  GalleryLayouts() : _file = null;
  GalleryLayouts._persistent(this._file);

  final File? _file;
  final _masonry = {GallerySource.pixiv: true, GallerySource.local: false};
  Future<void> _writing = Future.value();

  static Future<GalleryLayouts> load({File? storage}) async {
    final file = storage ?? appStateFile('layouts.json');
    final layouts = GalleryLayouts._persistent(file);
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map<String, dynamic>) {
        if (data['accent'] case final int accent
            when accent >= 0 && accent < 3) {
          layouts._accent = accent;
        }
        if (data['downloadDirectory'] case final String path
            when Directory(path).isAbsolute) {
          layouts._downloadDirectory = path;
        }
        for (final option in GalleryOption.values) {
          if (data[option.name] == true) layouts._options.add(option);
        }
        for (final source in GallerySource.values) {
          if (data[source.name] case final bool masonry) {
            layouts._masonry[source] = masonry;
          }
        }
      }
    } on FileSystemException {
      // The defaults also apply on first launch.
    } on FormatException {
      // A damaged preference file can be overwritten by the next change.
    }
    return layouts;
  }

  bool masonry(GallerySource source) => _masonry[source]!;

  Future<void> toggle(GallerySource source) {
    _masonry[source] = !masonry(source);
    return _save();
  }

  Future<void> _save() {
    final file = _file;
    if (file == null) return Future.value();
    final data = jsonEncode({
      ..._masonry.map((source, value) => MapEntry(source.name, value)),
      'accent': _accent,
      if (_downloadDirectory != null) 'downloadDirectory': _downloadDirectory,
      for (final option in _options) option.name: true,
    });
    final write = _writing.then((_) => replaceStateFile(file, data));
    _writing = write.catchError((Object _) {});
    return write;
  }
}
