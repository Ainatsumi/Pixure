import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'local_library.dart';
import 'pixiv_source.dart';

class PythonPixiv implements PixivSource, LocalLibrary {
  Future<Process>? _starting;
  final _pending = <int, _Pending>{};
  final _images = <PixivImageRef, Future<String>>{};
  var _lastId = 0;
  var _closed = false;

  @override
  Future<List<LocalImage>> scanFolder(String path) async {
    final result = await _request(
      'localScan',
      arguments: {'directory': path},
      timeout: null,
    ) as List;
    return result.cast<Json>().map(LocalImage.fromJson).toList();
  }

  @override
  Future<String> localPreview(LocalImage image, int maxEdge) async {
    return await _request(
      'localPreview',
      arguments: {'path': image.path, 'maxEdge': maxEdge},
    ) as String;
  }

  @override
  Future<String> downloadRoot() async {
    final hello = await _request('hello') as Json;
    if (hello['version'] != 1) {
      throw const PixivException('Pixure 与 Python 桥接版本不匹配。');
    }
    return hello['downloadRoot'] as String;
  }

  @override
  Future<PixivLoginStatus> loginStatus() async =>
      PixivLoginStatus.fromWire(await _request('authStatus'));

  @override
  Future<PixivLoginStatus> login() async =>
      PixivLoginStatus.fromWire(await _request('login', timeout: null));

  ArtistProfile _profile(Json data) => (
    artist: PixivArtist.fromJson(data),
    bio: data['bio'] as String,
    owner: data['owner'] as String?,
    followed: data['followed'] as bool,
  );

  @override
  Future<ArtistProfile> profile(String author) async => _profile(
    await _request('profile', arguments: {'author': author}) as Json,
  );

  @override
  Future<ArtistProfile> setFollow(
    ArtistProfile profile,
    PixivVisibility? visibility,
  ) async => _profile(
    await _request(
      'setFollow',
      arguments: {
        'author': profile.artist.id,
        'owner': profile.owner,
        'visibility': visibility?.name,
      },
    ) as Json,
  );

  @override
  Future<SimilarBatch> similar(String work, List<String>? remaining) async {
    final result = await _request(
      'similar',
      arguments: {'work': work, 'remaining': remaining},
    ) as Json;
    return (
      works: (result['items'] as List)
          .cast<Json>()
          .map(PixivWork.fromJson)
          .toList(),
      remaining: (result['remaining'] as List).cast<String>(),
    );
  }

  @override
  Future<List<String>> searchTags({String? word}) async {
    final result = await _request(
      'searchTags',
      arguments: {'word': ?word},
      timeout: const Duration(seconds: 16),
    );
    return (result as List).cast<String>();
  }

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
  }) async {
    final result = await _request(
      'works',
      arguments: {
        'query': query,
        'page': page,
        'kind': kind.wireName,
        if (kind == PixivFeedKind.search)
          'filters': {
            'type': filters.type.name,
            'exactTag': filters.exactTag,
            'oldest': filters.oldest,
            'safe': filters.safe,
            'excludeAI': filters.excludeAI,
            'minWidth': filters.minWidth,
            'start': filters.start?.toIso8601String().split('T').first,
            'end': filters.end?.toIso8601String().split('T').first,
          },
      },
    ) as Json;
    return (
      works: (result['items'] as List)
          .cast<Json>()
          .map(PixivWork.fromJson)
          .toList(),
      more: result['more'] as bool,
    );
  }

  @override
  Future<PixivWork> artwork(String reference) async {
    final result =
        await _request('artwork', arguments: {'reference': reference}) as Json;
    return PixivWork.fromJson(result);
  }

  @override
  Future<PixivPersonalBatch> personal(
    PixivFeedKind kind,
    PixivVisibility visibility,
    int page, {
    String? expectedOwner,
  }) async {
    final result = await _request(
      'personal',
      arguments: {
        'kind': kind.name,
        'visibility': visibility.name,
        'page': page,
        'expectedOwner': expectedOwner,
      },
    ) as Json;
    final items = (result['items'] as List).cast<Json>();
    return (
      owner: result['owner'] as String,
      page: result['page'] as int,
      entries: kind == PixivFeedKind.following
          ? items.map(PixivArtist.fromJson).toList()
          : items.map(PixivWork.fromJson).toList(),
      more: result['more'] as bool,
    );
  }

  @override
  Future<PixivArtwork> details(PixivWork work) async {
    final result = await _request(
      'detail',
      arguments: {'work': work.id, 'title': work.title, 'author': work.author},
    ) as Json;
    return (
      work: PixivWork.fromJson(result['work'] as Json),
      pages: (result['pages'] as List)
          .cast<Json>()
          .map(PixivWork.fromJson)
          .toList(),
    );
  }

  PixivBookmark _bookmarkFromWire(Json result) {
    final scope = result['visibility'] as String?;
    return (
      owner: result['owner'] as String,
      id: result['id'] as String?,
      visibility: scope == null ? null : PixivVisibility.values.byName(scope),
    );
  }

  @override
  Future<PixivBookmark> bookmark(PixivWork work) async => _bookmarkFromWire(
    await _request('bookmark', arguments: {'work': work.id}) as Json,
  );

  @override
  Future<PixivBookmark> setBookmark(
    PixivWork work,
    PixivBookmark expected,
    PixivVisibility? visibility,
  ) async => _bookmarkFromWire(
    await _request(
      'setBookmark',
      arguments: {
        'work': work.id,
        'owner': expected.owner,
        'bookmark': expected.id,
        'visibility': visibility?.name,
      },
    ) as Json,
  );

  @override
  Future<String> accountId() async => await _request('accountId') as String;

  @override
  Future<String> image(PixivImageRef image, {bool refresh = false}) {
    if (refresh) _images.removeWhere((key, _) => key.url == image.url);
    final prior = _images.remove(image);
    if (prior != null) {
      _images[image] = prior;
      return prior;
    }
    if (_images.length >= 1000) {
      _images.remove(_images.keys.first);
    }
    late Future<String> load;
    load =
        _request(
          'image',
          arguments: {
            'url': image.url,
            'fallback': image.fallback,
            'refresh': refresh,
          },
        ).then((result) => result as String).catchError((
          Object error,
          StackTrace trace,
        ) {
          if (identical(_images[image], load)) {
            _images.remove(image);
          }
          Error.throwWithStackTrace(error, trace);
        });
    _images[image] = load;
    return load;
  }

  @override
  Future<String> download(
    PixivWork work, {
    String? directory,
    int? pageIndex,
    bool saveCopy = false,
    required DownloadProgress onProgress,
  }) async {
    return await _request(
      'download',
      arguments: {
        'work': work.id,
        'directory': directory,
        'pageIndex': pageIndex,
        'saveCopy': saveCopy,
      },
      timeout: null,
      onProgress: onProgress,
    ) as String;
  }

  Future<Object?> _request(
    String operation, {
    Json arguments = const {},
    Duration? timeout = const Duration(minutes: 2),
    DownloadProgress? onProgress,
  }) async {
    if (_closed) throw const PixivException('Pixure 已关闭。');
    final starting = _starting ??= _start();
    late final Process process;
    try {
      process = await starting;
    } catch (_) {
      if (identical(_starting, starting)) _starting = null;
      rethrow;
    }
    if (_closed) throw const PixivException('Pixure 已关闭。');
    final id = ++_lastId;
    final pending = _Pending(onProgress);
    _pending[id] = pending;
    try {
      process.stdin.writeln(
        jsonEncode({'id': id, 'op': operation, ...arguments}),
      );
    } catch (_) {
      _pending.remove(id);
      throw const PixivException('Python 桥接已断开，请重试。');
    }
    if (timeout == null) return pending.completer.future;
    return pending.completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw const PixivException('等待 Pixiv 响应超时，请重试。');
      },
    );
  }

  Future<Process> _start() async {
    final environment = Platform.environment;
    final sibling = File(Platform.resolvedExecutable).parent.path;
    final script = [
      if (environment['PIXURE_BRIDGE_SCRIPT'] case final String value)
        File(value),
      File('$sibling/data/python/pixiv_bridge.py'),
      File('bridge/pixiv_bridge.py'),
      File('pixure_flutter/bridge/pixiv_bridge.py'),
    ].where((file) => file.existsSync()).firstOrNull;
    if (script == null) throw const PixivException('找不到 Pixure 的 Python 桥接脚本。');

    final explicit = environment['PIXURE_PYTHON'];
    final desktopRuntime = File(
      '${environment['USERPROFILE']}/.dsh/dsh-runtimes/'
      'dsh-primary-runtime/dependencies/python/python.exe',
    );
    final candidates = <(String, List<String>)>[
      if (explicit != null && explicit.isNotEmpty)
        (explicit, [])
      else ...[
        if (desktopRuntime.existsSync()) (desktopRuntime.path, []),
        ('py.exe', ['-3']),
        ('python.exe', []),
      ],
    ];
    for (final (executable, flags) in candidates) {
      try {
        final process = await Process.start(executable, [
          ...flags,
          '-X',
          'utf8',
          '-u',
          script.absolute.path,
        ]);
        _listen(process);
        return process;
      } on ProcessException {
        // Continue trying the launchers installed on this machine.
      }
    }
    throw const PixivException(
      '找不到 Python。请安装 Python 和 Pillow，或指定 PIXURE_PYTHON。',
    );
  }

  void _listen(Process process) {
    String diagnostic = '';
    final errors = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) => diagnostic = line);
    final output = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach(_onLine);
    unawaited(process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    unawaited(
      () async {
        try {
          await Future.wait<Object?>([process.exitCode, output, errors]);
        } finally {
          _starting = null;
          final missingPillow = diagnostic.contains("No module named 'PIL'");
          _failPending(
            PixivException(
              missingPillow
                  ? 'Python 缺少 Pillow，请先安装项目依赖。'
                  : 'Python 桥接已退出，请重试。',
            ),
          );
        }
      }().catchError((Object _) {}),
    );
  }

  void _onLine(String line) {
    final message = jsonDecode(line) as Json;
    final id = message['id'];
    final pending = _pending[id];
    if (pending == null) return;
    if (message['progress'] is String) {
      pending.progress?.call((
        done: message['done'] as int? ?? 0,
        total: message['total'] as int? ?? 0,
        folder: message['folder'] as String?,
      ));
      return;
    }
    _pending.remove(id);
    if (message['error'] case final String failure) {
      pending.completer.completeError(
        PixivException(failure, code: message['code'] as String?),
      );
    } else {
      pending.completer.complete(message['result']);
    }
  }

  void _failPending(PixivException error) {
    for (final pending in _pending.values) {
      pending.completer.completeError(error);
    }
    _pending.clear();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _failPending(const PixivException('Pixure 已关闭。'));
    final starting = _starting;
    if (starting != null) {
      unawaited(
        starting.then((process) async {
          try {
            await process.stdin.close();
          } on IOException {
            // An already exited bridge has closed the pipe.
          }
        }, onError: (Object _) {}),
      );
    }
  }
}

class _Pending {
  _Pending(this.progress);

  final DownloadProgress? progress;
  final completer = Completer<Object?>();
}
