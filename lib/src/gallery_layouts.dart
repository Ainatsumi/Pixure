import 'dart:convert';
import 'dart:io';

import 'app_storage.dart';

enum GallerySource { pixiv, local }

class GalleryLayouts {
  GalleryLayouts() : _file = null;
  GalleryLayouts._persistent(this._file);

  final File? _file;
  final _masonry = {GallerySource.pixiv: true, GallerySource.local: false};
  Future<void> _writing = Future.value();

  static Future<GalleryLayouts> load() async {
    final file = appStateFile('layouts.json');
    final layouts = GalleryLayouts._persistent(file);
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map<String, dynamic>) {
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
    final file = _file;
    if (file == null) return Future.value();
    final data = jsonEncode(
      _masonry.map((source, value) => MapEntry(source.name, value)),
    );
    final write = _writing.then((_) => replaceStateFile(file, data));
    _writing = write.catchError((Object _) {});
    return write;
  }
}
