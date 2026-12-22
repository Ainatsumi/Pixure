import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_storage.dart';
import 'operation_cancellation.dart';
import 'pixiv_source.dart';

class DownloadRecord {
  const DownloadRecord(
    this.id,
    this.title,
    this.author,
    this.folder,
    this.scope,
    this.date,
  );
  final String id, title, author, folder, scope, date;
  Json toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'folder': folder,
    'scope': scope,
    'date': date,
  };
  factory DownloadRecord.fromJson(Json row) => DownloadRecord(
    row['id'] as String,
    row['title'] as String,
    row['author'] as String,
    row['folder'] as String,
    row['scope'] as String,
    row['date'] as String,
  );
  bool matches(String query) => '$id $title $author $folder'
      .toLowerCase()
      .contains(query.trim().toLowerCase());
}

enum DownloadState {
  paused,
  waiting,
  running,
  pausing,
  cancelling,
  failed,
  saved,
}

class DownloadTask {
  DownloadTask(this.work, this.directory, this.pageIndex);
  final PixivWork work;
  String? directory;
  final int? pageIndex;
  DownloadState state = DownloadState.waiting;
  PixivDownloadProgress progress = (done: 0, total: 0, folder: null);
  String? savedFolder;
  Object? error;
  String? owner;
  bool saveCopy = false;
  String nameTemplate = '';
  bool recordHistory = false;
  bool needsLogin = false;
  bool userPaused = false;

  String get scope => pageIndex == null ? '全部' : '第 ${pageIndex! + 1} 页';
  String get label => switch (state) {
    DownloadState.paused => needsLogin ? '等待验证账号' : '待继续',
    DownloadState.waiting => '排队中',
    DownloadState.running => '正在下载',
    DownloadState.pausing => '正在暂停',
    DownloadState.cancelling => '正在取消',
    DownloadState.failed => '下载失败',
    DownloadState.saved => '原图已保存',
  };

  Map<String, Object?> toJson() => {
    'id': work.id,
    'title': work.title,
    'author': work.author,
    'template': nameTemplate,
    'record': recordHistory,
    'pageCount': work.pageCount,
    'directory': directory,
    'pageIndex': pageIndex,
    'owner': owner,
    'needsLogin': needsLogin,
    'userPaused': userPaused,
    'saveCopy': saveCopy,
  };

  factory DownloadTask.restore(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final count = json['pageCount'] as int;
    final page = json['pageIndex'] as int?;
    final directory = json['directory'] as String?;
    if (!RegExp(r'^[0-9]+$').hasMatch(id) ||
        count < 1 ||
        (page != null && (page < 0 || page >= count)) ||
        (directory != null && !Directory(directory).isAbsolute)) {
      throw const FormatException();
    }
    // The bridge refreshes page metadata by ID before each transfer.
    return DownloadTask(
        PixivWork(
          id: id,
          title: json['title'] as String,
          pageCount: count,
          author: json['author'] as String? ?? '',
          width: 0,
          height: 0,
          cover: (url: '', fallback: ''),
        ),
        directory,
        page,
      )
      ..nameTemplate = json['template'] as String? ?? ''
      ..recordHistory = json['record'] == true
      ..state = DownloadState.paused
      ..owner = json['owner'] as String?
      ..saveCopy = json['saveCopy'] == true
      ..needsLogin = json['needsLogin'] == true
      ..userPaused = json['userPaused'] == true;
  }
}

class DownloadQueue extends ChangeNotifier {
  DownloadQueue(this.source, {this.file});
  final PixivSource source;
  final File? file;
  final tasks = <DownloadTask>[];
  final history = <DownloadRecord>[];
  String template = '';
  bool historyError = false;
  File get _archive => File('${file!.path}.history.json');

  void setTemplate(String value) {
    template = value;
    _saveHistory();
  }

  void clearHistory() {
    history.clear();
    _saveHistory();
  }

  void _saveHistory() {
    if (file != null) {
      final data = jsonEncode({'template': template, 'items': history});
      _writes = _writes.then((_) async {
        try {
          await replaceStateFile(_archive, data);
          historyError = false;
        } catch (_) {
          historyError = true;
        }
        if (!_closed) notifyListeners();
      });
    }
    if (!_closed) notifyListeners();
  }

  DownloadTask? current;
  OperationCancellation? _activeCancellation;
  String? systemDirectory;
  VoidCallback? onLoginRequired;
  bool saveFailed = false;
  bool _blocked = false;
  String? account;
  bool signedIn = false;

  void pauseForLogin() {
    if (_closed || _blocked) return;
    _blocked = true;
    for (final t in tasks.where(
      (t) => t.state == DownloadState.waiting || t == current,
    )) {
      t.owner ??= account;
      t.needsLogin = true;
      if (t != current) t.state = DownloadState.paused;
    }
    _save();
    notifyListeners();
  }

  void clearBlock() {
    _blocked = false;
  }

  bool resumeAccount(String verified) {
    if (_closed || verified.isEmpty) return false;
    account = verified;
    signedIn = true;
    _blocked = false;
    var matched = true;
    for (final t in tasks.where((t) => t.needsLogin && t != current)) {
      if (t.owner != null && t.owner != verified) {
        matched = false;
        continue;
      }
      t.owner = verified;
      t.needsLogin = false;
      t.state = t.userPaused ? DownloadState.paused : DownloadState.waiting;
      t.error = null;
    }
    _save();
    _advance();
    return matched;
  }

  bool _closed = false;
  Future<void> _writes = Future.value();

  static Future<DownloadQueue> load(PixivSource source, {File? storage}) async {
    final file = storage ?? appStateFile('downloads.json');
    final queue = DownloadQueue(source, file: file);
    try {
      if (await file.exists()) {
        for (final item in jsonDecode(await file.readAsString()) as List) {
          try {
            queue.tasks.add(DownloadTask.restore(item as Map<String, dynamic>));
          } catch (_) {
            queue.saveFailed = true;
          }
        }
      }
    } catch (_) {
      queue.saveFailed = true;
    }
    try {
      if (await queue._archive.exists()) {
        final archive = jsonDecode(await queue._archive.readAsString()) as Json;
        queue.template = archive['template'] as String;
        queue.history.addAll(
          (archive['items'] as List).cast<Json>().map(DownloadRecord.fromJson),
        );
      }
    } catch (_) {
      queue.historyError = true;
    }
    return queue;
  }

  void _save() {
    final target = file;
    if (target == null) return;
    final data = jsonEncode(
      tasks
          .where(
            (t) =>
                t.state != DownloadState.saved &&
                t.state != DownloadState.cancelling,
          )
          .toList(),
    );
    _writes = _writes.then((_) async {
      try {
        await replaceStateFile(target, data);
        saveFailed = false;
      } catch (_) {
        saveFailed = true;
      }
      if (!_closed) notifyListeners();
    });
  }

  Future<void> get flushed => _writes;

  static String? _destinationKey(String? value) {
    if (value == null) return null;
    final windows = Platform.isWindows;
    final path = Uri.file(value, windows: windows)
        .normalizePath()
        .toFilePath(windows: windows)
        .replaceFirst(RegExp(r'[/\\]+$'), '');
    return windows ? path.toLowerCase() : path;
  }

  bool _overlap(
    PixivWork work,
    String? directory,
    int? pageIndex, {
    DownloadTask? except,
  }) => tasks.any(
    (t) =>
        !identical(t, except) &&
        t.work.id == work.id &&
        _destinationKey(t.directory ?? systemDirectory) ==
            _destinationKey(directory ?? systemDirectory) &&
        (t.pageIndex == pageIndex ||
            t.pageIndex == null ||
            pageIndex == null) &&
        t.state != DownloadState.saved,
  );

  bool add(
    PixivWork work,
    String? directory,
    int? pageIndex, {
    bool record = true,
  }) {
    if (!_enqueue(work, directory, pageIndex, record: record)) return false;
    _save();
    _advance();
    return true;
  }

  bool _enqueue(
    PixivWork work,
    String? directory,
    int? pageIndex, {
    required bool record,
  }) {
    if (_closed || _overlap(work, directory, pageIndex)) return false;
    tasks.add(
      DownloadTask(work, directory, pageIndex)
        ..nameTemplate = template
        ..recordHistory = record && !work.privateWork
        ..owner = account
        ..needsLogin = _blocked
        ..state = _blocked ? DownloadState.paused : DownloadState.waiting,
    );
    return true;
  }

  int addBatch(
    Iterable<PixivWork> works,
    String? directory, {
    required bool record,
  }) {
    var count = 0;
    for (final work in works) {
      if (!work.animated && _enqueue(work, directory, null, record: record)) {
        count++;
      }
    }
    if (count > 0) {
      _save();
      _advance();
    }
    return count;
  }

  void pause(DownloadTask task) {
    if (_closed || !tasks.contains(task)) return;
    if (task.state == DownloadState.waiting) {
      task.userPaused = true;
      task.state = DownloadState.paused;
    } else if (task == current && task.state == DownloadState.running) {
      task.userPaused = true;
      task.state = DownloadState.pausing;
      _activeCancellation?.cancel();
    } else {
      return;
    }
    _save();
    notifyListeners();
  }

  void cancel(DownloadTask task) {
    if (_closed || !tasks.contains(task) || task.state == DownloadState.saved) {
      return;
    }
    if (task == current) {
      task.state = DownloadState.cancelling;
      _activeCancellation?.cancel();
    } else {
      tasks.remove(task);
    }
    _save();
    notifyListeners();
  }

  bool relocate(DownloadTask task, String directory) {
    if (_closed ||
        !tasks.contains(task) ||
        (task.state != DownloadState.failed &&
            task.state != DownloadState.paused) ||
        _overlap(task.work, directory, task.pageIndex, except: task)) {
      return false;
    }
    if (_destinationKey(directory) !=
        _destinationKey(task.directory ?? systemDirectory)) {
      task.directory = directory;
      task.progress = (done: 0, total: 0, folder: null);
      task.error = null;
      task.savedFolder = null;
      task.saveCopy = false;
      _save();
      notifyListeners();
    }
    return true;
  }

  void retry(DownloadTask task) {
    if (_closed ||
        !tasks.contains(task) ||
        (task.state != DownloadState.failed &&
            task.state != DownloadState.paused)) {
      return;
    }
    if (task.needsLogin) return;
    task.userPaused = false;
    if (_blocked) {
      task.needsLogin = true;
      task.state = DownloadState.paused;
      task.error = null;
      _save();
      notifyListeners();
      return;
    }
    tasks.remove(task);
    tasks.add(task);
    task.state = DownloadState.waiting;
    task.error = null;
    _save();
    _advance();
  }

  void remove(DownloadTask task) {
    if (task == current || !tasks.remove(task)) return;
    _save();
    notifyListeners();
  }

  void _advance() {
    if (_closed) return;
    if (current == null) {
      final next = tasks
          .where((t) => t.state == DownloadState.waiting)
          .firstOrNull;
      if (next != null) {
        current = next;
        next.state = DownloadState.running;
        final cancellation = _activeCancellation = OperationCancellation();
        unawaited(_run(next, cancellation));
      }
    }
    notifyListeners();
  }

  Future<void> _run(
    DownloadTask task,
    OperationCancellation cancellation,
  ) async {
    await _writes;
    if (_closed) return;
    const stopped = PixivException('下载已停止。', code: 'cancelled');
    try {
      if (cancellation.cancelled) throw stopped;
      if ((signedIn || task.owner != null) && account == null) {
        final owner = await Future.any([
          source.accountId(),
          cancellation.whenCancelled.then<String>((_) => throw stopped),
        ]);
        if (!_closed && !cancellation.cancelled) account = owner;
      }
      if (_closed) return;
      if (cancellation.cancelled) throw stopped;
      if (_blocked || (task.owner != null && task.owner != account)) {
        task.needsLogin = true;
        task.state = DownloadState.paused;
        return;
      }
      task.owner ??= account;
      if (task.owner != null) _save();
      final result = await source.download(
        task.work,
        directory: task.directory,
        pageIndex: task.pageIndex,
        saveCopy: task.saveCopy,
        nameTemplate: task.nameTemplate,
        cancellation: cancellation,
        onProgress: (progress) {
          if (_closed || current != task) return;
          task.progress = progress;
          notifyListeners();
        },
      );
      task.savedFolder = result.folder;
      // A stop requested after the final file was committed must never delete it.
      if (task.state == DownloadState.cancelling) {
        tasks.remove(task);
      } else {
        task.state = DownloadState.saved;
        if (task.recordHistory && result.allowHistory) {
          history.insert(
            0,
            DownloadRecord(
              task.work.id,
              task.work.title,
              task.work.author,
              task.savedFolder!,
              task.scope,
              DateTime.now().toIso8601String(),
            ),
          );
          _saveHistory();
        }
      }
    } catch (error) {
      if (cancellation.cancelled) {
        if (task.state == DownloadState.cancelling) {
          tasks.remove(task);
        } else {
          task.error = null;
          task.state = DownloadState.paused;
        }
      } else if (!_closed && error is PixivException && error.requiresLogin) {
        final first = !_blocked;
        pauseForLogin();
        task.needsLogin = true;
        task.state = DownloadState.paused;
        if (first) onLoginRequired?.call();
      } else {
        task.error = error;
        task.state = DownloadState.failed;
      }
    } finally {
      if (!_closed) {
        if (task.state != DownloadState.paused) task.needsLogin = false;
        current = null;
        _activeCancellation = null;
        _save();
        _advance();
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    _activeCancellation?.cancel();
    super.dispose();
  }
}
