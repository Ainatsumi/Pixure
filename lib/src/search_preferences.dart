import 'dart:convert';
import 'dart:io';

import 'app_storage.dart';
import 'pixiv_source.dart';

class SearchPreferences {
  SearchPreferences([this._file]);
  final File? _file;
  final history = <String>[];
  final blocked = <String>{};
  bool online = false;
  Future<void> _writing = Future.value();

  static Future<SearchPreferences> load({File? file}) async {
    final storage = file ?? appStateFile('search.json');
    final prefs = SearchPreferences(storage);
    try {
      final data = jsonDecode(await storage.readAsString());
      if (data is Map) {
        if (data['history'] case final List words) {
          prefs.history.addAll(words.whereType<String>().toSet().take(30));
        }
        if (data['blocked'] case final List tags) {
          prefs.blocked.addAll(tags.whereType<String>());
        }
        prefs.online = data['online'] == true;
      }
    } on FileSystemException {
      // First launch.
    } on FormatException {
      // Ignore unreadable preferences.
    }
    return prefs;
  }

  bool hidden(Object? entry) =>
      entry is PixivWork &&
      blocked.isNotEmpty &&
      entry.tags.any((tag) => blocked.contains(tag.trim().toLowerCase()));

  Future<void> record(String word) {
    history.remove(word);
    history.insert(0, word);
    if (history.length > 30) history.removeLast();
    return save();
  }

  Future<void> save() {
    final file = _file;
    if (file == null) return Future.value();
    final data = jsonEncode({
      'history': history,
      'blocked': blocked.toList(),
      'online': online,
    });
    final write = _writing.then((_) => replaceStateFile(file, data));
    _writing = write.catchError((Object _) {});
    return write;
  }
}
