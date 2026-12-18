import 'dart:convert';
import 'dart:io';

import 'app_storage.dart';
import 'pixiv_source.dart';
import 'personal_library.dart';

typedef PixivVisit = ({PixivWork work, int page});

class PixivHistory {
  PixivHistory() : _file = null;
  PixivHistory._persistent(this._file);

  PersonalLibrary library = PersonalLibrary();

  static const _limit = 100;
  static final _workId = RegExp(r'^[1-9][0-9]{0,15}$');
  final File? _file;
  List<PixivVisit> _entries = const [];
  Future<void> _writing = Future.value();

  List<PixivVisit> get entries => _entries;

  static Future<PixivHistory> load({File? file}) async {
    final storage = file ?? appStateFile('pixiv-history.json');
    final history = PixivHistory._persistent(storage);
    history.library = await PersonalLibrary.load(
      file == null
          ? appStateFile('personal.json')
          : File('${storage.path}.personal'),
    );
    try {
      final data = jsonDecode(await storage.readAsString());
      if (data is List) {
        final visits = <String, PixivVisit>{};
        for (final row in data.whereType<Json>()) {
          if (row['work'] case final Json value
              when row['page'] is int &&
                  value['id'] is String &&
                  _workId.hasMatch(value['id'] as String)) {
            try {
              final work = PixivWork.fromJson(value);
              if (work.privateWork || work.pageCount < 1) continue;
              final page = (row['page'] as int).clamp(0, work.pageCount - 1);
              visits.putIfAbsent(work.id, () => (work: work, page: page));
              if (visits.length == _limit) break;
            } on TypeError {
              continue;
            }
          }
        }
        history._entries = List.unmodifiable(visits.values);
      }
    } on FileSystemException {
      // History starts empty on first launch.
    } on FormatException {
      // Start empty if a previous history file is unreadable.
    }
    return history;
  }

  int? lastPage(String workId) =>
      _entries.where((visit) => visit.work.id == workId).firstOrNull?.page;

  Future<void> record(PixivWork work, int page) {
    if (work.privateWork) return Future.value();
    _entries = List.unmodifiable([
      (work: work, page: page),
      ..._entries.where((visit) => visit.work.id != work.id).take(_limit - 1),
    ]);
    return _save(_entries);
  }

  Future<void> clear() async {
    final previous = _entries;
    final cleared = List<PixivVisit>.unmodifiable(const []);
    _entries = cleared;
    try {
      await _save(cleared);
    } on FileSystemException {
      if (identical(_entries, cleared)) _entries = previous;
      rethrow;
    }
  }

  Future<void> _save(List<PixivVisit> entries) {
    final file = _file;
    if (file == null) return Future.value();
    final data = jsonEncode([
      for (final visit in entries)
        {'work': visit.work.toHistoryJson(), 'page': visit.page},
    ]);
    final write = _writing.then((_) => replaceStateFile(file, data));
    _writing = write.catchError((Object _) {});
    return write;
  }
}
