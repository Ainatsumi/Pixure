import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'bridge_runtime.dart';
import 'local_library.dart';
import 'loading_performance.dart';
import 'network_route.dart';
import 'operation_cancellation.dart';
import 'preview_cache.dart';
import 'pixiv_source.dart';
import 'update_source.dart';

class PythonPixiv
    implements
        PixivSource,
        AccountSwitcher,
        LocalLibrary,
        DuplicateSource,
        PreviewCacheSource,
        UgoiraSource,
        RuntimeDiagnosticsSource,
        NetworkSettingsSource,
        UpdateSource {
  PythonPixiv({BridgeRuntime? runtime}) : _runtime = runtime ?? BridgeRuntime();

  final BridgeRuntime _runtime;
  RuntimeReport? _runtimeReport;
  Process? _active;
  Future<Process>? _starting;
  final _pending = <int, _Pending>{};
  final _images = <(PixivImageRef, bool), _ImageFlight>{};
  var _lastId = 0;
  var _closed = false;

  @override
  Future<List<List<String>>> duplicates(
    String first,
    String second,
    OperationCancellation cancellation,
  ) async {
    final result = await _request(
      'duplicates',
      arguments: {'first': first, 'second': second},
      timeout: null,
      cancellation: cancellation,
    ) as List;
    return result.map((group) => (group as List).cast<String>()).toList();
  }

  @override
  Future<void> scanFolder(
    String path, {
    required void Function(List<LocalImage>) onBatch,
    required OperationCancellation cancellation,
  }) async {
    await _request(
      'localScan',
      arguments: {'directory': path},
      timeout: null,
      cancellation: cancellation,
      onBatch: (items) =>
          onBatch(items.cast<Json>().map(LocalImage.fromJson).toList()),
    );
  }

  @override
  Future<String> localPreview(
    LocalImage image,
    int? maxEdge, {
    OperationCancellation? cancellation,
  }) async {
    return await _request(
      'localPreview',
      arguments: {'path': image.path, 'maxEdge': maxEdge},
      cancellation: cancellation,
    ) as String;
  }

  @override
  Future<PreviewCacheState> previewCache({String? clear, int? limit}) async {
    final result = await _request(
      clear != null
          ? 'cacheClear'
          : limit != null
          ? 'cacheLimit'
          : 'cacheStats',
      arguments: {'category': ?clear, 'bytes': ?limit},
    ) as Json;

    return (
      bytes: (result['bytes'] as Map).cast<String, int>(),
      limit: result['limit'] as int,
      count: result['count'] as int,
      skipped: result['skipped'] as int? ?? 0,
    );
  }

  @override
  Future<NetworkRoute> networkRoute() async =>
      NetworkRoute.fromWire(await _request('networkGet') as Json);

  @override
  Future<NetworkRoute> saveNetworkRoute(NetworkRoute route) async =>
      NetworkRoute.fromWire(
        await _request('networkSet', arguments: {'route': route.toWire()})
            as Json,
      );

  @override
  Future<List<NetworkCheck>> checkNetwork(
    NetworkRoute route,
    OperationCancellation cancellation,
  ) async => NetworkCheck.read(
    await _request(
      'networkProbe',
      arguments: {'route': route.toWire()},
      timeout: const Duration(seconds: 30),
      cancellation: cancellation,
    ),
  );

  @override
  Future<UpdateCheck> checkUpdates(
    String current,
    bool includePreviews,
    OperationCancellation cancellation,
  ) async => UpdateCheck.fromWire(
    await _request(
      'updateCheck',
      arguments: {'current': current, 'previews': includePreviews},
      timeout: const Duration(seconds: 26),
      cancellation: cancellation,
    ) as Json,
  );

  @override
  Future<UpdateVerification> verifyUpdate(
    String tag,
    String localZip,
    OperationCancellation cancellation,
  ) async {
    final result = await _request(
      'updateVerify',
      arguments: {'tag': tag, 'path': localZip},
      timeout: const Duration(seconds: 45),
      cancellation: cancellation,
    ) as Json;
    return (files: result['files'] as int, sha256: result['sha256'] as String);
  }

  @override
  Future<String> downloadRoot() async {
    final hello = await _request('hello') as Json;
    if (hello['version'] != BridgeRuntime.version) {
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

  @override
  Future<PixivLoginStatus> switchAccount() async =>
      PixivLoginStatus.fromWire(await _request('switchAccount', timeout: null));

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
  Future<List<String>> searchTags({
    String? word,
    OperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'searchTags',
      arguments: {'word': ?word},
      timeout: const Duration(seconds: 16),
      cancellation: cancellation,
    );
    return (result as List).cast<String>();
  }

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
    OperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'works',
      cancellation: cancellation,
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
  Future<PixivWork> artwork(
    String reference, {
    OperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'artwork',
      arguments: {'reference': reference},
      cancellation: cancellation,
    ) as Json;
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
  Future<PixivArtwork> details(
    PixivWork work, {
    OperationCancellation? cancellation,
  }) async {
    final result = await _request(
      'detail',
      arguments: {'work': work.id, 'title': work.title, 'author': work.author},
      cancellation: cancellation,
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
  Future<({String path, List<int> delays})> animation(
    String id,
    OperationCancellation cancellation, {
    bool refresh = false,
  }) async {
    final data = await _request(
      'ugoira',
      arguments: {'work': id, 'refresh': refresh},
      cancellation: cancellation,
    ) as Json;
    return (
      path: data['path'] as String,
      delays: (data['delays'] as List).cast<int>(),
    );
  }

  @override
  Future<String> accountId() async => await _request('accountId') as String;

  @override
  Future<String> image(
    PixivImageRef image, {
    bool refresh = false,
    bool foreground = false,
    OperationCancellation? cancellation,
  }) {
    if (cancellation?.cancelled == true) {
      return Future.error(_imageCancelled);
    }
    final key = (image, refresh);
    if (_images[key] case final shared?) {
      return shared.listen(cancellation, foreground);
    }
    late final _ImageFlight flight;
    void forget() {
      if (identical(_images[key], flight)) _images.remove(key);
    }

    flight = _ImageFlight(foreground, forget);
    _images[key] = flight;
    flight.result =
        _request(
          'image',
          arguments: {
            'url': image.url,
            'fallback': image.fallback,
            'refresh': refresh,
            'foreground': foreground,
          },
          cancellation: flight.stop,
          onPromote: (promote) {
            flight.promote = promote;
            if (flight.foreground && !foreground) promote();
          },
          foreground: () => flight.foreground,
        ).then((value) => value as String).whenComplete(() {
          flight.done = true;
          forget();
        });
    return flight.listen(cancellation, foreground);
  }

  @override
  Future<DownloadResult> download(
    PixivWork work, {
    String? directory,
    int? pageIndex,
    bool saveCopy = false,
    String nameTemplate = '',
    OperationCancellation? cancellation,
    required DownloadProgress onProgress,
  }) async {
    final result = await _request(
      'download',
      arguments: {
        'includeRating': true,
        'work': work.id,
        'directory': directory,
        'pageIndex': pageIndex,
        'saveCopy': saveCopy,
        if (nameTemplate.isNotEmpty)
          'naming': {
            'template': nameTemplate,
            'title': work.title,
            'author': work.author,
          },
      },
      timeout: null,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    // Older bridges cannot confirm the final rating.
    if (result is String) return (folder: result, allowHistory: false);
    final data = result as Json;
    return (
      folder: data['folder'] as String,
      allowHistory: data['allowHistory'] == true,
    );
  }

  Future<Object?> _request(
    String operation, {
    Json arguments = const {},
    Duration? timeout = const Duration(minutes: 2),
    DownloadProgress? onProgress,
    void Function(List<dynamic>)? onBatch,
    OperationCancellation? cancellation,
    void Function(void Function())? onPromote,
    bool Function()? foreground,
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
    if (cancellation?.cancelled == true) {
      throw const PixivException('操作已取消。', code: 'cancelled');
    }
    final id = ++_lastId;
    final pending = _Pending(operation, onProgress, onBatch, foreground);
    _pending[id] = pending;
    try {
      process.stdin.writeln(
        jsonEncode({'id': id, 'op': operation, ...arguments}),
      );
    } catch (_) {
      _pending.remove(id);
      throw const PixivException('Python 桥接已断开，请重试。');
    }
    void signal(String op) {
      if (_closed || !identical(_pending[id], pending)) return;
      try {
        process.stdin.writeln(jsonEncode({'id': id, 'op': op}));
      } on IOException {
        // Bridge shutdown also settles any pending work.
      }
    }

    if (cancellation != null) {
      unawaited(cancellation.whenCancelled.then((_) => signal('cancel')));
    }
    onPromote?.call(() => signal('promote'));
    if (timeout == null) return pending.completer.future;
    return pending.completer.future.timeout(
      timeout,
      onTimeout: () {
        if (cancellation != null) signal('cancel');
        _pending.remove(id);
        throw const PixivException('等待 Pixiv 响应超时，请重试。');
      },
    );
  }

  @override
  Future<RuntimeReport> checkRuntime() async {
    try {
      final hello =
          await _request('hello', timeout: const Duration(seconds: 5)) as Json;
      final checks = hello['checks'];
      final detected = _runtimeReport!;
      return (
        python: detected.python,
        pillow: detected.pillow,
        edge: checks is Map ? checks['edge'] as bool? : detected.edge,
        bridge: true,
        issue: null,
      );
    } catch (error) {
      return (
        python: null,
        pillow: null,
        edge: null,
        bridge: false,
        issue: error.toString(),
      );
    }
  }

  Future<Process> _start() async {
    final connection = await _runtime.connect();
    final process = _active = connection.process;
    _runtimeReport = connection.report;
    unawaited(_listen(connection));
    return process;
  }

  Future<void> _listen(BridgeConnection connection) async {
    final process = connection.process;
    Future<void> read() async {
      try {
        while (await connection.lines.moveNext()) {
          _onLine(connection.lines.current);
        }
      } catch (_) {
        process.kill();
      } finally {
        await connection.lines.cancel();
      }
    }

    try {
      await Future.wait<Object?>([process.exitCode, read(), connection.errors]);
    } catch (_) {
      // The same cleanup applies to closed pipes.
    } finally {
      if (identical(_active, process)) {
        _active = null;
        _starting = null;
        _failPending(const PixivException('Python 桥接已退出，请重试。'));
      }
    }
  }

  void _onLine(String line) {
    final message = jsonDecode(line) as Json;
    final id = message['id'];
    final pending = _pending[id];
    if (pending == null) return;
    if (message['batch'] case final List items) {
      pending.batch?.call(items);
      return;
    }
    if (message['progress'] is String) {
      pending.progress?.call((
        done: message['done'] as int? ?? 0,
        total: message['total'] as int? ?? 0,
        folder: message['folder'] as String?,
      ));
      return;
    }
    _pending.remove(id);
    if (message['code'] != 'cancelled') {
      LoadingPerformance.current.bridge(
        pending.operation,
        message['timing'],
        foreground: pending.foreground?.call() ?? false,
      );
    }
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
  _Pending(this.operation, this.progress, this.batch, this.foreground);

  final String operation;
  final bool Function()? foreground;
  final DownloadProgress? progress;
  final void Function(List<dynamic>)? batch;
  final completer = Completer<Object?>();
}

const _imageCancelled = PixivException('已取消过时的预览。', code: 'cancelled');

class _ImageFlight {
  _ImageFlight(this.foreground, this.forget);
  final void Function() forget;
  final stop = OperationCancellation();
  late final Future<String> result;
  void Function()? promote;
  bool foreground, done = false;
  var _listeners = 0;

  Future<String> listen(OperationCancellation? consumer, bool urgent) async {
    if (urgent && !foreground) {
      foreground = true;
      promote?.call();
    }
    _listeners++;
    try {
      if (consumer == null) return await result;
      return await Future.any([
        result,
        consumer.whenCancelled.then<String>((_) => throw _imageCancelled),
      ]);
    } finally {
      _listeners--;
      if (_listeners == 0 && !done) {
        forget();
        stop.cancel();
      }
    }
  }
}
