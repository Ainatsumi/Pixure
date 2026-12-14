import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_storage.dart';
import 'pixiv_source.dart';

enum DownloadState { paused, waiting, running, failed, saved }

class DownloadTask {
  DownloadTask(this.work, this.directory, this.pageIndex);
  final PixivWork work;
  final String? directory;
  final int? pageIndex;
  DownloadState state = DownloadState.waiting;
  PixivDownloadProgress progress = (done: 0, total: 0, folder: null);
  String? savedFolder;
  Object? error;

  String get scope => pageIndex == null ? '全部' : '第 ${pageIndex! + 1} 页';
  String get label => switch (state) {
    DownloadState.paused => '待继续',
    DownloadState.waiting => '排队中',
    DownloadState.running => '正在下载',
    DownloadState.failed => '下载失败',
    DownloadState.saved => '原图已保存',
  };

  Map<String, Object?> toJson() => {
    'id': work.id,
    'title': work.title,
    'pageCount': work.pageCount,
    'directory': directory,
    'pageIndex': pageIndex,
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
        author: '',
        width: 0,
        height: 0,
        cover: (url: '', fallback: ''),
      ),
      directory,
      page,
    )..state = DownloadState.paused;
  }
}

class DownloadQueue extends ChangeNotifier {
  DownloadQueue(this.source, {this.file});
  final PixivSource source;
  final File? file;
  final tasks = <DownloadTask>[];
  DownloadTask? current;
  VoidCallback? onLoginRequired;
  bool saveFailed = false;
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
    return queue;
  }

  void _save() {
    final target = file;
    if (target == null) return;
    final data = jsonEncode(
      tasks.where((t) => t.state != DownloadState.saved).toList(),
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

  bool add(PixivWork work, String? directory, int? pageIndex) {
    if (_closed ||
        tasks.any(
          (t) =>
              t.work.id == work.id &&
              t.directory == directory &&
              t.pageIndex == pageIndex &&
              t.state != DownloadState.saved,
        )) {
      return false;
    }
    tasks.add(DownloadTask(work, directory, pageIndex));
    _save();
    _advance();
    return true;
  }

  void retry(DownloadTask task) {
    if (_closed ||
        !tasks.contains(task) ||
        (task.state != DownloadState.failed &&
            task.state != DownloadState.paused)) {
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
        unawaited(_run(next));
      }
    }
    notifyListeners();
  }

  Future<void> _run(DownloadTask task) async {
    await _writes;
    if (_closed) return;
    try {
      task.savedFolder = await source.download(
        task.work,
        directory: task.directory,
        pageIndex: task.pageIndex,
        onProgress: (progress) {
          if (_closed || current != task) return;
          task.progress = progress;
          notifyListeners();
        },
      );
      task.state = DownloadState.saved;
    } catch (error) {
      if (!_closed && error is PixivException && error.requiresLogin) {
        onLoginRequired?.call();
      }
      task.error = error;
      task.state = DownloadState.failed;
    }
    if (_closed) return;
    current = null;
    _save();
    _advance();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
