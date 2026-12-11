import 'dart:convert';
import 'dart:io';

enum GallerySource { pixiv, local }

class GalleryLayouts {
  GalleryLayouts() : _file = null;
  GalleryLayouts._persistent(this._file);

  final File? _file;
  final _masonry = {GallerySource.pixiv: true, GallerySource.local: false};
  Future<void> _writing = Future.value();

  static Future<GalleryLayouts> load() async {
    final environment = Platform.environment;
    final customHome = environment['IMAGE_ORGANIZER_HOME'];
    final localData = environment['LOCALAPPDATA'];
    final home = customHome != null && customHome.isNotEmpty
        ? customHome
        : localData != null
        ? '$localData/ImageOrganizer'
        : '${Directory.systemTemp.path}/Pixure';
    final file = File('$home/pixure_flutter/layouts.json');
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
    final write = _writing.then((_) async {
      await file.parent.create(recursive: true);
      final staging = await file.parent.createTemp('.layouts-');
      final saved = File('${staging.path}/layouts.json');
      try {
        await saved.writeAsString(data, flush: true);
        await saved.rename(file.path);
      } finally {
        if (await saved.exists()) await saved.delete();
        await staging.delete();
      }
    });
    _writing = write.catchError((Object _) {});
    return write;
  }
}
