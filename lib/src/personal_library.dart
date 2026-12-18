import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_storage.dart';
import 'pixiv_source.dart';

typedef SavedReading = ({PixivWork work, int page});

class ReadingData {
  final later = <String, SavedReading>{};
  int visits = 0;
  int animations = 0;
  int _today = 0;
  String _date = '';
  static String get _now => DateTime.now().toIso8601String().split('T').first;
  int get today => _date == _now ? _today : 0;

  void _visit(bool animated) {
    _today = today + 1;
    _date = _now;
    visits++;
    if (animated) animations++;
  }

  Json toJson() => {
    'visits': visits,
    'animations': animations,
    'date': _date,
    'today': _today,
    'later': [
      for (final item in later.values)
        {'work': item.work.toHistoryJson(), 'page': item.page},
    ],
  };

  ReadingData();

  ReadingData.fromJson(Json data) {
    visits = data['visits'] as int;
    animations = data['animations'] as int;
    _today = data['today'] as int;
    _date = data['date'] as String;
    for (final row in data['later'] as List) {
      final work = PixivWork.fromJson(row['work'] as Json);
      if (work.privateWork || work.pageCount < 1) continue;
      later[work.id] = (
        work: work,
        page: (row['page'] as int).clamp(0, work.pageCount - 1),
      );
    }
  }
}

/// All accounts share one serialized writer, but never share reading lists.
class PersonalLibrary extends ChangeNotifier {
  PersonalLibrary([this._file]);
  final File? _file;
  final _accounts = <String, ReadingData>{};
  Future<void> _writes = Future.value();
  String? _owner;
  String? get owner => _owner;
  ReadingData? get current => _accounts[_owner];
  bool resolving = false;
  bool unreadable = false;
  int _generation = 0;
  int _cleared = 0;
  Future<void> ready = Future.value();

  static Future<PersonalLibrary> load(File file) async {
    final library = PersonalLibrary(file);
    try {
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString()) as Json;
        for (final item in data.entries) {
          library._accounts[item.key] = ReadingData.fromJson(
            item.value as Json,
          );
        }
      }
    } catch (_) {
      library.unreadable = true;
    }
    return library;
  }

  void select(String? value) {
    _generation++;
    _apply(value);
  }

  void _apply(String? value) {
    resolving = false;
    _owner = value;
    if (value != null) _accounts.putIfAbsent(value, ReadingData.new);
    notifyListeners();
  }

  void identify(PixivSource source) {
    final request = ++_generation;
    _owner = null;
    resolving = true;
    ready = () async {
      try {
        final id = await source.accountId();
        if (request == _generation) _apply(id);
      } catch (_) {
        if (request == _generation) _apply(null);
      }
    }();
    notifyListeners();
  }

  Future<void> toggle(PixivWork work, int page) async {
    final data = current;
    if (data == null || work.privateWork) return;
    final before = data.later.remove(work.id);
    if (before == null) data.later[work.id] = (work: work, page: page);
    notifyListeners();
    try {
      await _save();
    } on FileSystemException {
      if (before == null) {
        data.later.remove(work.id);
      } else {
        data.later[work.id] = before;
      }
      notifyListeners();
      rethrow;
    }
  }

  Future<void> viewed(PixivWork work, int page, {required bool opened}) async {
    if (work.privateWork) return;
    final generation = _generation;
    final cleared = _cleared;
    if (resolving) {
      await ready;
      if (_generation != generation || cleared != _cleared) return;
    }
    final data = current;
    if (data == null) return;
    if (opened) data._visit(work.animated);
    if (data.later.containsKey(work.id)) {
      data.later[work.id] = (work: work, page: page);
    } else if (!opened) {
      return;
    }
    notifyListeners();
    await _save();
  }

  Future<void> clearActivity() {
    _cleared++;
    for (final data in _accounts.values) {
      data.visits = data.animations = data._today = 0;
      data.later.updateAll((_, item) => (work: item.work, page: 0));
    }
    notifyListeners();
    return _save();
  }

  Future<void> _save() {
    final file = _file;
    if (file == null) return Future.value();
    if (unreadable) {
      return Future.error(const FileSystemException('个人中心数据无法读取'));
    }
    final text = jsonEncode(_accounts);
    final write = _writes.then((_) => replaceStateFile(file, text));
    _writes = write.catchError((Object _) {});
    return write;
  }
}
