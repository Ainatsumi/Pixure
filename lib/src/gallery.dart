import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';

import 'bookmark_action.dart';
import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'gallery_layouts.dart';
import 'local_library.dart';
import 'pixiv_history.dart';
import 'pixiv_source.dart';
import 'viewer.dart';

class GalleryHome extends StatefulWidget {
  const GalleryHome({
    required this.source,
    required this.localLibrary,
    required this.layouts,
    this.history,
    super.key,
  }) : _discovery = null,
       _sharedSession = null,
       _returnLabel = null;

  const GalleryHome._related(
    this._discovery,
    this._sharedSession,
    this._returnLabel, {
    required this.source,
    required this.localLibrary,
    required this.layouts,
  }) : history = null;

  final PixivSource source;
  final LocalLibrary localLibrary;
  final GalleryLayouts layouts;
  final PixivHistory? history;
  final PixivDiscovery? _discovery;
  final _GallerySession? _sharedSession;
  final String? _returnLabel;

  @override
  State<GalleryHome> createState() => _GalleryHomeState();
}

class _PixivFeed {
  _PixivFeed(
    this.kind,
    this.title, {
    this.query = '',
    this.visibility = PixivVisibility.public,
  });

  final PixivFeedKind kind;
  final String title;
  final String query;
  final PixivVisibility visibility;
  var scroll = ScrollController(keepScrollOffset: false);
  List<GalleryEntry> entries = [];
  GalleryEntry? selected;
  ({int page, Object error})? failure;
  var page = 0;
  var loading = false;
  var more = false;
  var bookmarkRevision = 0;
  var bookmarkOffsetsChanged = false;
}

typedef _DownloadRequest = ({
  PixivWork work,
  String? directory,
  int? pageIndex,
});
typedef _DownloadTask = ({
  _DownloadRequest request,
  PixivDownloadProgress progress,
  String? savedFolder,
  Object? error,
});
typedef _BookmarkChange = ({
  PixivWork work,
  PixivBookmark before,
  PixivBookmark after,
});

class _GallerySession extends ChangeNotifier {
  _GallerySession(this.history);

  final PixivHistory history;
  final download = ValueNotifier<_DownloadTask?>(null);
  String? directory;
  PixivLoginStatus? loginStatus;
  var loginCheckId = 0;
  var loginRequired = false;
  var loggingIn = false;
  String? personalOwner;
  var personalVerified = false;
  _BookmarkChange? bookmarkChange;
  var _disposed = false;

  void update(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  void setDownload(_DownloadTask? task) {
    if (!_disposed) download.value = task;
  }

  @override
  void dispose() {
    _disposed = true;
    download.dispose();
    super.dispose();
  }
}

class _GalleryHomeState extends State<GalleryHome> {
  static const _desktop = MethodChannel('pixure/desktop');
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _localScroll = ScrollController();
  late final _session =
      widget._sharedSession ??
      _GallerySession(widget.history ?? PixivHistory());
  final _rankings = {
    for (final kind in PixivFeedKind.values)
      if (kind.rankingLabel case final label?)
        kind: _PixivFeed(kind, 'Pixiv $label'),
  };
  final _history = _PixivFeed(PixivFeedKind.history, '最近浏览');
  List<PixivVisit> _seenHistory = const [];
  late _PixivFeed _beforeHistory;
  var _openedHistory = false;
  var _clearingHistory = false;
  final _personalFeeds = {
    for (final visibility in PixivVisibility.values) ...{
      (PixivFeedKind.bookmarks, visibility): _PixivFeed(
        PixivFeedKind.bookmarks,
        '我的收藏',
        visibility: visibility,
      ),
      (PixivFeedKind.following, visibility): _PixivFeed(
        PixivFeedKind.following,
        '我的关注',
        visibility: visibility,
      ),
    },
  };
  final _personalVisibility = <PixivFeedKind, PixivVisibility>{};
  _BookmarkChange? _seenBookmarkChange;
  late _PixivFeed _ranking = _rankings[PixivFeedKind.daily]!;
  late _PixivFeed _browseFeed = _ranking;
  var _observedLoginCheck = 0;
  late _PixivFeed _feed;
  _PixivFeed? _lastSearch;
  Object? _artworkLookup;
  var _preview = true;
  var _source = GallerySource.pixiv;
  var _openingFolder = false;
  var _localLoading = false;
  var _localRequestId = 0;
  String? _localRoot;
  String? _localError;
  LocalImage? _localSelected;
  List<LocalImage> _localImages = [];
  MaterialPageRoute<void>? _viewerRoute;

  bool get _related => widget._discovery != null;
  bool get _loggingIn => _session.loggingIn;
  bool get _canDownload =>
      !_loggingIn && !_isDownloading(_session.download.value);

  bool _isDownloading(_DownloadTask? task) =>
      task != null && task.savedFolder == null && task.error == null;
  String get _loginLabel {
    if (_session.loggingIn) return '等待登录';
    if (_session.loginRequired &&
        _session.loginStatus != PixivLoginStatus.unknown) {
      return '重新登录 Pixiv';
    }
    return switch (_session.loginStatus) {
      PixivLoginStatus.signedIn => '已登录 Pixiv',
      PixivLoginStatus.signedOut => '登录 Pixiv',
      PixivLoginStatus.unknown => '登录状态未知',
      null => '验证登录中…',
    };
  }

  bool get _isLocal => _source == GallerySource.local;
  bool get _isPersonal => !_isLocal && _feed.kind.isPersonal;
  bool get _isHistory => !_isLocal && identical(_feed, _history);
  bool get _showPersonalContent => !_isPersonal || _session.personalVerified;
  bool get _masonry => widget.layouts.masonry(_source);
  List<GalleryEntry> get _entries => _isLocal
      ? _localImages
      : _showPersonalContent
      ? _feed.entries
      : [];
  GalleryEntry? get _selection => _isLocal
      ? _localSelected
      : _showPersonalContent
      ? _feed.selected
      : null;

  @override
  void initState() {
    super.initState();
    final discovery = widget._discovery;
    _feed = discovery == null
        ? _ranking
        : _PixivFeed(discovery.kind, discovery.title, query: discovery.query);
    _session.addListener(_sessionChanged);
    if (!_related) _syncHistory();
    unawaited(_load(_feed));
    if (widget._sharedSession == null) unawaited(_checkLogin());
  }

  void _sessionChanged() {
    setState(() {
      if (!_related) _syncHistory();
      if (_observedLoginCheck != _session.loginCheckId) {
        _observedLoginCheck = _session.loginCheckId;
        for (final feed in _rankings.values.where(
          (feed) => feed.kind.isAgeRestricted,
        )) {
          _discardRestrictedRanking(feed);
        }
      }
      final change = _session.bookmarkChange;
      if (change == null || identical(change, _seenBookmarkChange)) return;
      _seenBookmarkChange = change;
      if (_related || _session.personalOwner != change.before.owner) return;
      if (change.after.owner != change.before.owner) {
        _resetPersonalFeeds();
        _session.personalVerified = false;
        _session.loginCheckId++;
        return;
      }
      if (change.before.visibility == change.after.visibility) return;
      for (final scope in {
        change.before.visibility,
        change.after.visibility,
      }.nonNulls) {
        final feed = _personalFeeds[(PixivFeedKind.bookmarks, scope)]!;
        feed.bookmarkRevision++;
        if (feed.page == 0) continue;
        feed.bookmarkOffsetsChanged = true;
        feed.entries = [
          if (change.after.visibility == scope) change.work,
          ...feed.entries.where((entry) => entry.id != change.work.id),
        ];
        if (change.after.visibility != scope &&
            feed.selected?.id == change.work.id) {
          feed.selected = null;
        }
      }
    });
  }

  void _discardRestrictedRanking(_PixivFeed feed) {
    feed.entries = [];
    feed.selected = null;
    feed.page = 0;
    feed.more = false;
  }

  void _syncHistory() {
    final visits = _session.history.entries;
    if (identical(visits, _seenHistory)) return;
    _seenHistory = visits;
    final selectedId = _history.selected?.id;
    _history.entries = [for (final visit in visits) visit.work];
    _history.selected = _history.entries
        .where((entry) => entry.id == selectedId)
        .firstOrNull;
  }

  @override
  void dispose() {
    _session.removeListener(_sessionChanged);
    if (widget._sharedSession == null) {
      widget.source.close();
      _session.dispose();
    }
    _search.dispose();
    _searchFocus.dispose();
    for (final feed in _rankings.values) {
      feed.scroll.dispose();
    }
    _history.scroll.dispose();
    _lastSearch?.scroll.dispose();
    for (final feed in _personalFeeds.values) {
      feed.scroll.dispose();
    }
    if (_related) _feed.scroll.dispose();
    _localScroll.dispose();
    super.dispose();
  }

  Future<void> _openFolder() async {
    if (_openingFolder) return;
    setState(() => _openingFolder = true);
    String? folder;
    try {
      folder = await _desktop.invokeMethod<String>('pickFolder');
    } on PlatformException {
      _notice('无法打开文件夹选择器');
    } finally {
      if (mounted) setState(() => _openingFolder = false);
    }
    if (!mounted || folder == null) return;
    _switchSource(GallerySource.local);
    await _scanFolder(folder);
  }

  void _switchSource(GallerySource source) {
    if (source == _source) return;
    setState(() {
      _source = source;
      _artworkLookup = null;
    });
  }

  Future<void> _scanFolder(String folder) async {
    final request = ++_localRequestId;
    setState(() {
      _localRoot = folder;
      _localLoading = true;
      _localError = null;
      _localImages = [];
      _localSelected = null;
    });
    if (_localScroll.hasClients) _localScroll.jumpTo(0);
    try {
      final images = await widget.localLibrary.scanFolder(folder);
      if (mounted && request == _localRequestId) {
        setState(() => _localImages = images);
      }
    } catch (error) {
      if (mounted && request == _localRequestId) {
        setState(() => _localError = error.toString());
      }
    } finally {
      if (mounted && request == _localRequestId) {
        setState(() => _localLoading = false);
      }
    }
  }

  void _refresh() {
    if (_isHistory) return;
    if (!_isLocal) {
      unawaited(_load(_feed));
    } else if (_localRoot case final String folder when !_localLoading) {
      unawaited(_scanFolder(folder));
    }
  }

  Future<void> _toggleLayout() async {
    try {
      final saving = widget.layouts.toggle(_source);
      _session.update(() {});
      await saving;
    } on FileSystemException {
      _notice('无法保存图库布局');
    }
  }

  Future<void> _load(_PixivFeed feed, {int page = 1}) async {
    if (_loggingIn || feed.loading) return;
    final loginCheck = _session.loginCheckId;
    final revision = feed.bookmarkRevision;
    final rebuild = feed.bookmarkOffsetsChanged;
    setState(() {
      feed.loading = true;
      feed.failure = null;
    });
    try {
      final personal = feed.kind.isPersonal
          ? await _loadPersonal(feed, page, rebuild, revision, loginCheck)
          : null;
      if (!mounted ||
          (feed.kind.needsAccount &&
              (loginCheck != _session.loginCheckId ||
                  revision != feed.bookmarkRevision))) {
        return;
      }
      final online = personal == null
          ? await widget.source.works(feed.query, page, kind: feed.kind)
          : null;
      if (!mounted ||
          (feed.kind.needsAccount && loginCheck != _session.loginCheckId)) {
        return;
      }
      final actualPage = personal?.page ?? page;
      final ownerChanged =
          personal != null && _session.personalOwner != personal.owner;
      final unique = <String, GalleryEntry>{
        if (actualPage > 1 && !ownerChanged && !rebuild)
          for (final entry in feed.entries) entry.id: entry,
        for (final entry in personal?.entries ?? online!.works) entry.id: entry,
      };
      setState(() {
        if (ownerChanged) _resetPersonalFeeds();
        feed.entries = unique.values.toList();
        feed.selected = unique[feed.selected?.id];
        feed.more = personal?.more ?? online!.more;
        feed.page = actualPage;
        feed.bookmarkOffsetsChanged = false;
      });
      if (personal != null || feed.kind.isAgeRestricted) {
        _session.update(() {
          if (personal != null) {
            _session.personalOwner = personal.owner;
            _session.personalVerified = true;
          }
          _session.loginRequired = false;
          _session.loginStatus = PixivLoginStatus.signedIn;
        });
      }
    } catch (error) {
      if (!mounted ||
          (feed.kind.needsAccount &&
              (loginCheck != _session.loginCheckId ||
                  revision != feed.bookmarkRevision))) {
        return;
      }
      if ((identical(feed, _feed) ||
              feed.kind.rankingLabel != null ||
              identical(feed, _lastSearch) ||
              feed.kind.isPersonal) &&
          error is PixivException &&
          error.requiresLogin) {
        _requireLogin();
      }
      setState(() {
        if (feed.kind.isAgeRestricted &&
            error is PixivException &&
            error.rankingRestricted) {
          _discardRestrictedRanking(feed);
        }
        feed.failure = (page: page, error: error);
      });
    } finally {
      if (mounted) setState(() => feed.loading = false);
    }
  }

  Future<PixivPersonalBatch> _loadPersonal(
    _PixivFeed feed,
    int page,
    bool rebuild,
    int revision,
    int loginCheck,
  ) async {
    final owner = _session.personalOwner;
    var batch = await widget.source.personal(
      feed.kind,
      feed.visibility,
      rebuild ? 1 : page,
      expectedOwner: owner,
    );
    if (!rebuild || batch.owner != owner) return batch;
    // Mutations move the server's offsets. Reload the prefix before appending.
    final entries = [...batch.entries];
    while (mounted &&
        loginCheck == _session.loginCheckId &&
        revision == feed.bookmarkRevision &&
        batch.page < page &&
        batch.more) {
      batch = await widget.source.personal(
        feed.kind,
        feed.visibility,
        batch.page + 1,
        expectedOwner: owner,
      );
      if (batch.owner != owner) return batch;
      entries.addAll(batch.entries);
    }
    return (
      owner: batch.owner,
      page: batch.page,
      entries: entries,
      more: batch.more,
    );
  }

  void _resetPersonalFeeds() {
    for (final feed in _personalFeeds.values) {
      final previous = feed.scroll;
      feed.scroll = ScrollController(keepScrollOffset: false);
      previous.dispose();
      feed.entries = [];
      feed.selected = null;
      feed.failure = null;
      feed.more = false;
      feed.page = 0;
      feed.bookmarkOffsetsChanged = false;
    }
  }

  void _showFeed(_PixivFeed feed) {
    _search.text = feed.kind == PixivFeedKind.search ? feed.query : '';
    setState(() {
      _feed = feed;
      if (!feed.kind.isPersonal && feed != _history) _browseFeed = feed;
      _artworkLookup = null;
    });
    if (feed.kind.rankingLabel != null &&
        feed.page == 0 &&
        feed.failure == null) {
      unawaited(_load(feed));
    }
  }

  void _showHistory() {
    if (_isHistory) return;
    _openedHistory = true;
    _beforeHistory = _feed;
    _showFeed(_history);
  }

  void _leaveHistory() {
    final prior = _beforeHistory;
    if (prior.kind.isPersonal) {
      _showPersonal(prior.kind, prior.visibility);
    } else {
      _showFeed(prior);
    }
  }

  Future<void> _clearHistory() async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空最近浏览？'),
        content: const Text('浏览记录和续看页码将从这台电脑上移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (!mounted || clear != true) return;
    setState(() => _clearingHistory = true);
    final saving = _session.history.clear();
    _session.update(() {});
    try {
      await saving;
    } on FileSystemException {
      _session.update(() {});
      if (mounted) _notice('无法清空最近浏览，请重试。');
    } finally {
      if (mounted) setState(() => _clearingHistory = false);
    }
  }

  Future<void> _recordVisit(PixivWork work, int page) async {
    final saved = _session.history.record(work, page);
    _session.update(() {});
    try {
      await saved;
    } on FileSystemException {
      if (mounted) _notice('无法保存浏览记录，请检查应用数据目录。');
    }
  }

  void _showPersonal(PixivFeedKind kind, [PixivVisibility? visibility]) {
    final scope =
        visibility ?? _personalVisibility[kind] ?? PixivVisibility.public;
    _personalVisibility[kind] = scope;
    final feed = _personalFeeds[(kind, scope)]!;
    _showFeed(feed);
    if (feed.failure == null &&
        (feed.page == 0 || !_session.personalVerified)) {
      unawaited(_load(feed, page: feed.page == 0 ? 1 : feed.page));
    }
  }

  Future<void> _loginFromMenu() async {
    final feed = _feed;
    if (await _openLogin() &&
        mounted &&
        !_isLocal &&
        feed.kind.needsAccount &&
        identical(_feed, feed)) {
      await _load(
        feed,
        page: feed.page == 0 ? 1 : feed.failure?.page ?? feed.page,
      );
    }
  }

  void _showRanking(_PixivFeed feed) {
    _ranking = feed;
    _showFeed(feed);
  }

  bool _needsLogin(Object error) =>
      error is PixivException &&
      error.requiresLogin &&
      _session.loginStatus != PixivLoginStatus.signedIn;

  Future<void> _retryFeed(_PixivFeed feed) async {
    final failure = feed.failure;
    if (failure == null || feed.loading || _loggingIn) return;
    if (_needsLogin(failure.error) && !await _openLogin()) return;
    if (mounted && feed.failure == failure) {
      await _load(
        feed,
        page: feed.kind.isAgeRestricted && feed.page == 0 ? 1 : failure.page,
      );
    }
  }

  void _submitSearch(String input) {
    final value = input.trim();
    if (RegExp(r'^[0-9]+$').hasMatch(value) ||
        RegExp(
          r'^(?:https?:|www\.|pixiv\.net\b)|://',
          caseSensitive: false,
        ).hasMatch(value)) {
      unawaited(_openArtwork(value));
      return;
    }
    if (value.isEmpty) {
      _showRanking(_ranking);
    } else if (value == _lastSearch?.query) {
      _showFeed(_lastSearch!);
    } else {
      final previous = _lastSearch;
      final feed = _lastSearch = _PixivFeed(
        PixivFeedKind.search,
        '搜索 · $value',
        query: value,
      );
      _showFeed(feed);
      previous?.scroll.dispose();
      unawaited(_load(feed));
    }
  }

  Future<void> _openArtwork(String input) async {
    if (_loggingIn || _isLocal || _viewerRoute != null) return;
    final lookup = Object();
    final feed = _feed;
    setState(() => _artworkLookup = lookup);
    try {
      final work = await widget.source.artwork(input);
      if (mounted && identical(_artworkLookup, lookup)) {
        if (_search.text.trim() == input) _search.text = feed.query;
        _open(work, select: false);
      }
    } catch (error) {
      if (!mounted || !identical(_artworkLookup, lookup)) return;
      final requiresLogin = error is PixivException && error.requiresLogin;
      if (requiresLogin) _requireLogin();
      _notice(
        error.toString(),
        action: error is PixivException && error.code == 'invalid_artwork'
            ? null
            : SnackBarAction(
                label: requiresLogin ? '重新登录' : '重试',
                onPressed: () async {
                  if (!identical(_feed, feed) ||
                      _isLocal ||
                      _viewerRoute != null) {
                    return;
                  }
                  if (_needsLogin(error) && !await _openLogin()) return;
                  if (mounted && identical(_feed, feed)) {
                    await _openArtwork(input);
                  }
                },
              ),
      );
    } finally {
      if (mounted && identical(_artworkLookup, lookup)) {
        setState(() => _artworkLookup = null);
      }
    }
  }

  void _notice(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  Future<void> _reveal(String folder) async {
    try {
      await Process.start('explorer.exe', [folder]);
    } catch (_) {
      _notice('无法打开文件夹：$folder');
    }
  }

  Future<void> _checkLogin() async {
    final request = ++_session.loginCheckId;
    var status = PixivLoginStatus.unknown;
    try {
      status = await widget.source.loginStatus();
    } catch (_) {
      // A failed check leaves the status unknown.
    }
    if (request == _session.loginCheckId) {
      _session.update(() => _session.loginStatus = status);
    }
  }

  void _requireLogin() {
    _session.update(() {
      _session.loginCheckId++;
      _session.loginRequired = true;
      _session.loginStatus = PixivLoginStatus.signedOut;
      _session.personalVerified = false;
    });
  }

  Future<bool> _openLogin() async {
    if (_loggingIn) return false;
    _session.update(() {
      _session.loginCheckId++;
      _session.loggingIn = true;
      _session.personalVerified = false;
    });
    _notice('请在 Edge 登录 Pixiv。登录成功后会自动返回，关窗可取消。');
    try {
      final status = await widget.source.login();
      _session.update(() {
        _session.loginStatus = status;
        if (status == PixivLoginStatus.signedIn) _session.loginRequired = false;
      });
      if (!mounted) return false;
      _notice(switch (status) {
        PixivLoginStatus.signedIn => 'Pixiv 登录已验证',
        PixivLoginStatus.signedOut => '已取消 Pixiv 登录',
        PixivLoginStatus.unknown => '暂时无法验证 Pixiv 登录状态',
      });
      if (status == PixivLoginStatus.signedIn) unawaited(_activateWindow());
      return status == PixivLoginStatus.signedIn;
    } catch (error) {
      _session.update(() => _session.loginStatus = PixivLoginStatus.unknown);
      _notice(error.toString());
      return false;
    } finally {
      _session.update(() => _session.loggingIn = false);
    }
  }

  Future<void> _activateWindow() async {
    try {
      await _desktop.invokeMethod<void>('activate');
    } on MissingPluginException {
      // Other runners can keep their normal activation behavior.
    } on PlatformException {
      // The viewer can still reload when the desktop declines activation.
    }
  }

  Future<void> _download(PixivWork work, {int? pageIndex}) => _runDownload((
    work: work,
    directory: _session.directory,
    pageIndex: pageIndex,
  ));

  Future<void> _runDownload(_DownloadRequest request) async {
    if (!_canDownload) return;
    PixivDownloadProgress latest = (
      done: 0,
      total: request.pageIndex == null ? 0 : 1,
      folder: null,
    );
    void update({String? savedFolder, Object? error}) => _session.setDownload((
      request: request,
      progress: latest,
      savedFolder: savedFolder,
      error: error,
    ));
    update();
    try {
      final location = await widget.source.download(
        request.work,
        directory: request.directory,
        pageIndex: request.pageIndex,
        onProgress: (progress) {
          latest = progress;
          update();
        },
      );
      update(savedFolder: location);
    } catch (error) {
      if (error is PixivException && error.requiresLogin) {
        _requireLogin();
      }
      update(error: error);
    }
  }

  Future<void> _retryDownload(_DownloadTask task) async {
    if (!_canDownload || _session.download.value != task) return;
    if (_needsLogin(task.error!) && !await _openLogin()) return;
    if (mounted && _session.download.value == task) {
      await _runDownload(task.request);
    }
  }

  Widget _downloadStatus() => ListenableBuilder(
    listenable: Listenable.merge([_session, _session.download]),
    builder: (context, _) {
      final task = _session.download.value;
      if (task == null) return const SizedBox.shrink();
      final running = _isDownloading(task);
      final error = task.error;
      final progress = task.progress;
      final folder = task.savedFolder ?? progress.folder;
      final page = task.request.pageIndex;
      final scope = page == null ? '全部' : '第 ${page + 1} 页';
      final count = progress.total > 0
          ? ' · ${progress.done}/${progress.total} 页'
          : '';
      final status = running
          ? '正在下载'
          : error == null
          ? '原图已保存'
          : '下载失败';
      final theme = Theme.of(context);
      return Material(
        color: theme.colorScheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 16, 9),
          child: Row(
            children: [
              Icon(
                error == null
                    ? Icons.download_rounded
                    : Icons.error_outline_rounded,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$status · ${task.request.work.title} · $scope$count',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (error != null)
                      Tooltip(
                        message: error.toString(),
                        child: Text(
                          error.toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    if (folder != null)
                      Tooltip(
                        message: folder,
                        child: Text(
                          folder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (running) ...[
                      const SizedBox(height: 4),
                      LinearProgressIndicator(
                        value: progress.total == 0
                            ? null
                            : progress.done / progress.total,
                      ),
                    ],
                  ],
                ),
              ),
              if (error != null)
                TextButton(
                  onPressed: _canDownload ? () => _retryDownload(task) : null,
                  child: Text(_needsLogin(error) ? '登录后重试下载' : '重试下载'),
                ),
              if (folder != null &&
                  !running &&
                  (error == null || progress.done > 0))
                TextButton(
                  onPressed: () => _reveal(folder),
                  child: const Text('打开文件夹'),
                ),
              if (!running)
                IconButton(
                  onPressed: () => _session.setDownload(null),
                  tooltip: '关闭下载状态',
                  icon: const Icon(Icons.close_rounded),
                ),
            ],
          ),
        ),
      );
    },
  );

  Future<void> _editDirectory() async {
    try {
      final defaultPath = await widget.source.downloadRoot();
      if (!mounted) return;
      final chosen = await showDialog<String>(
        context: context,
        builder: (context) =>
            _DownloadFolderDialog(path: _session.directory ?? defaultPath),
      );
      if (mounted && chosen != null) {
        _session.update(() => _session.directory = chosen);
      }
    } catch (error) {
      _notice(error.toString());
    }
  }

  void _select(GalleryEntry entry) {
    setState(() {
      if (entry is LocalImage) {
        _localSelected = entry;
      } else {
        _feed.selected = entry;
      }
    });
  }

  GalleryPicture _picture(GalleryEntry entry, int maxEdge) {
    return switch (entry) {
      LocalImage() => (
        key: (entry.path, entry.revision, maxEdge),
        load: () => widget.localLibrary.localPreview(entry, maxEdge),
      ),
      PixivWork() => _remotePicture(
        maxEdge <= 480 ? entry.thumbnail : entry.cover,
      ),
      _ => throw ArgumentError.value(entry),
    };
  }

  GalleryPicture _remotePicture(PixivImageRef image) =>
      (key: image, load: () => widget.source.image(image));

  Widget _entryAction(GalleryEntry entry, {int? pageIndex, int pageCount = 1}) {
    if (entry is LocalImage) {
      return FilledButton.icon(
        onPressed: () => _copyEntry(entry),
        icon: const Icon(Icons.content_copy_rounded),
        label: const Text('复制路径'),
      );
    }
    final work = entry as PixivWork;
    return ListenableBuilder(
      listenable: Listenable.merge([_session, _session.download]),
      builder: (context, _) {
        if (pageIndex == null || pageCount == 1) {
          return FilledButton.icon(
            onPressed: _canDownload ? () => _download(work) : null,
            icon: const Icon(Icons.download_rounded),
            label: const Text('下载原图'),
          );
        }
        return MenuAnchor(
          menuChildren: [
            MenuItemButton(
              onPressed: _canDownload
                  ? () => _download(work, pageIndex: pageIndex)
                  : null,
              child: const Text('下载当前页'),
            ),
            MenuItemButton(
              onPressed: _canDownload ? () => _download(work) : null,
              child: const Text('下载全部'),
            ),
          ],
          builder: (context, controller, _) => FilledButton.icon(
            onPressed: !_canDownload || pageCount == 0
                ? null
                : () {
                    if (controller.isOpen) {
                      controller.close();
                    } else {
                      controller.open();
                    }
                  },
            icon: const Icon(Icons.download_rounded),
            label: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('下载原图'),
                SizedBox(width: 4),
                Icon(Icons.arrow_drop_down_rounded),
              ],
            ),
          ),
        );
      },
    );
  }

  void _open(GalleryEntry work, {bool select = true}) {
    if (_artworkLookup != null) setState(() => _artworkLookup = null);
    if (select) _select(work);
    final initialPage = _isHistory
        ? _session.history.lastPage(work.id) ?? 0
        : 0;
    final trackHistory = !_feed.kind.isAgeRestricted;
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(arguments: work),
      builder: (context) => ArtworkViewer(
        work: work,
        initialPage: initialPage,
        onViewed: trackHistory
            ? (work, page) => unawaited(_recordVisit(work, page))
            : null,
        loadPages: () async {
          if (work is PixivWork) {
            try {
              final artwork = await widget.source.details(work);
              return (
                details: artwork.work,
                pictures: artwork.pages
                    .map((page) => _picture(page, 2400))
                    .toList(),
                thumbnails: artwork.pages
                    .map((page) => _picture(page, 160))
                    .toList(),
              );
            } catch (error) {
              if (mounted && error is PixivException && error.requiresLogin) {
                _requireLogin();
              }
              rethrow;
            }
          }
          return (
            details: null,
            pictures: [_picture(work, 2400)],
            thumbnails: <GalleryPicture>[],
          );
        },
        buildAction: (page, count) =>
            _entryAction(work, pageIndex: page, pageCount: count),
        bookmarkAction: work is PixivWork
            ? (details) => BookmarkAction(
                work: details,
                source: widget.source,
                onLogin: _openLogin,
                onChanged: (before, after) => _session.update(
                  () => _session.bookmarkChange = (
                    work: details,
                    before: before,
                    after: after,
                  ),
                ),
              )
            : null,
        status: _downloadStatus(),
        onReauthenticate: work is PixivWork ? _openLogin : null,
        onDiscover: work is PixivWork ? _browseRelated : null,
      ),
    );
    _viewerRoute = route;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (identical(_viewerRoute, route)) _viewerRoute = null;
        _resumeAccountFeedAfterNavigation();
      }),
    );
  }

  void _browseRelated(PixivDiscovery target, {String returnLabel = '返回作品'}) {
    if (_loggingIn) {
      _notice('当前操作完成后可继续浏览。');
      return;
    }
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute(
              builder: (context) => GalleryHome._related(
                target,
                _session,
                returnLabel,
                source: widget.source,
                localLibrary: widget.localLibrary,
                layouts: widget.layouts,
              ),
            ),
          )
          .whenComplete(_resumeAccountFeedAfterNavigation),
    );
  }

  void _resumeAccountFeedAfterNavigation() {
    if (!mounted ||
        _isLocal ||
        _session.loginStatus != PixivLoginStatus.signedIn) {
      return;
    }
    if (_isPersonal && (_feed.page == 0 || !_session.personalVerified)) {
      _showPersonal(_feed.kind, _feed.visibility);
    } else if (_feed.kind.isAgeRestricted &&
        _feed.page == 0 &&
        _feed.failure == null) {
      unawaited(_load(_feed));
    }
  }

  Widget _accountButton() {
    final enabled = !_loggingIn && _artworkLookup == null;
    if (_related) {
      return OutlinedButton.icon(
        onPressed: enabled && !_feed.loading ? _openLogin : null,
        icon: const Icon(Icons.person_outline_rounded),
        label: Text(_loginLabel),
      );
    }
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.bookmark_outline_rounded),
          onPressed: () => _showPersonal(PixivFeedKind.bookmarks),
          child: const Text('我的收藏'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.people_outline_rounded),
          onPressed: () => _showPersonal(PixivFeedKind.following),
          child: const Text('我的关注'),
        ),
        const Divider(height: 1),
        MenuItemButton(
          leadingIcon: const Icon(Icons.login_rounded),
          onPressed: _feed.loading ? null : _loginFromMenu,
          child: const Text('在 Edge 登录'),
        ),
      ],
      builder: (context, controller, _) => OutlinedButton.icon(
        onPressed: enabled ? controller.open : null,
        icon: const Icon(Icons.person_outline_rounded),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_loginLabel),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down_rounded),
          ],
        ),
      ),
    );
  }

  Widget _rankingMenu() => MenuAnchor(
    style: const MenuStyle(
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
    ),
    menuChildren: [
      for (final feed in _rankings.values) ...[
        if (feed.kind == PixivFeedKind.dailyR18) const Divider(height: 1),
        MenuItemButton(
          onPressed: () => _showRanking(feed),
          trailingIcon: identical(feed, _ranking)
              ? const Icon(Icons.check_rounded, size: 18)
              : null,
          child: Text(feed.kind.rankingLabel!),
        ),
      ],
    ],
    builder: (context, controller, child) => OutlinedButton.icon(
      onPressed: _loggingIn
          ? null
          : () => controller.isOpen ? controller.close() : controller.open(),
      label: const Text('榜单'),
      icon: const Icon(Icons.expand_more_rounded),
      iconAlignment: IconAlignment.end,
    ),
  );

  Widget _personalNavigation() => SegmentedButton<PixivFeedKind>(
    key: const ValueKey('pixiv-personal-navigation'),
    segments: const [
      ButtonSegment(value: PixivFeedKind.bookmarks, label: Text('我的收藏')),
      ButtonSegment(value: PixivFeedKind.following, label: Text('我的关注')),
    ],
    selected: _isPersonal ? {_feed.kind} : const {},
    emptySelectionAllowed: true,
    showSelectedIcon: false,
    style: const ButtonStyle(visualDensity: VisualDensity.compact),
    onSelectionChanged: _loggingIn
        ? null
        : (value) {
            if (value.isNotEmpty) _showPersonal(value.single);
          },
  );

  Future<void> _copyEntry(GalleryEntry work) async {
    final local = work is LocalImage;
    try {
      await Clipboard.setData(
        ClipboardData(
          text: work is LocalImage ? work.path : (work as PixivWork).url,
        ),
      );
      _notice(local ? '已复制图片路径' : '已复制作品链接');
    } on PlatformException {
      _notice('无法写入剪贴板');
    }
  }

  Future<void> _workMenu(GalleryEntry work, Offset point) async {
    _select(work);
    final bounds = MediaQuery.sizeOf(context);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        point.dx,
        point.dy,
        bounds.width - point.dx,
        bounds.height - point.dy,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: [
        const PopupMenuItem(value: 'view', child: Text('打开大图')),
        if (work is PixivWork)
          PopupMenuItem(
            value: 'download',
            enabled: _canDownload,
            child: const Text('下载原图'),
          ),
        PopupMenuItem(
          value: 'copy',
          child: Text(work is LocalImage ? '复制路径' : '复制作品链接'),
        ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'view':
        _open(work);
      case 'download':
        await _download(work as PixivWork);
      case 'copy':
        await _copyEntry(work);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = theme.colorScheme;
    return Scaffold(
      body: SafeArea(
        child: CallbackShortcuts(
          bindings: {
            if (!_isLocal && !_related)
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _searchFocus.requestFocus,
            if (_related)
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.of(context).maybePop()
            else
              const SingleActivator(
                LogicalKeyboardKey.keyO,
                control: true,
              ): () =>
                  unawaited(_openFolder()),
            const SingleActivator(LogicalKeyboardKey.f5): _refresh,
          },
          child: Focus(
            autofocus: true,
            child: Column(
              children: [
                _toolbar(theme),
                Container(
                  height: 1,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        palette.primary.withValues(alpha: 0.7),
                        palette.outlineVariant,
                        palette.surface,
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final sidePanel = _preview && constraints.maxWidth >= 950;
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _gallery(theme)),
                          if (sidePanel)
                            SizedBox(width: 288, child: _previewPane(theme)),
                        ],
                      );
                    },
                  ),
                ),
                _downloadStatus(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(ThemeData theme) {
    final palette = theme.colorScheme;
    return Material(
      color: palette.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        child: Row(
          children: [
            Image.asset('assets/pixure.png', width: 34, height: 34),
            const SizedBox(width: 10),
            Text(
              'Pixure',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            if (!_related) ...[
              const SizedBox(width: 16),
              SegmentedButton<GallerySource>(
                segments: const [
                  ButtonSegment(
                    value: GallerySource.pixiv,
                    label: Text('Pixiv'),
                  ),
                  ButtonSegment(
                    value: GallerySource.local,
                    label: Text('本地图库'),
                  ),
                ],
                selected: {_source},
                showSelectedIcon: false,
                onSelectionChanged: (value) => _switchSource(value.single),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _isLocal
                      ? null
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 340),
                          child: TextField(
                            controller: _search,
                            focusNode: _searchFocus,
                            enabled: !_loggingIn,
                            onSubmitted: _submitSearch,
                            decoration: InputDecoration(
                              hintText: '搜索 Pixiv，或输入作品链接 / ID',
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: _artworkLookup == null
                                  ? null
                                  : const Center(
                                      widthFactor: 1,
                                      child: SizedBox.square(
                                        dimension: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                ),
              ),
            ] else
              const Spacer(),
            const SizedBox(width: 12),
            if (!_isPersonal || _feed.kind != PixivFeedKind.following)
              IconButton(
                onPressed: _toggleLayout,
                tooltip: _masonry ? '切换网格' : '切换瀑布流',
                icon: Icon(
                  _masonry ? Icons.dashboard_outlined : Icons.grid_view_rounded,
                ),
              ),
            IconButton(
              onPressed: () => setState(() => _preview = !_preview),
              isSelected: _preview,
              tooltip: _preview ? '隐藏预览' : '显示预览',
              icon: const Icon(Icons.view_sidebar_outlined),
              selectedIcon: const Icon(Icons.view_sidebar_rounded),
            ),
            if (!_isLocal) ...[
              if (!_related)
                IconButton(
                  onPressed: _loggingIn ? null : _showHistory,
                  isSelected: _isHistory,
                  tooltip: '最近浏览',
                  icon: const Icon(Icons.history_rounded),
                ),
              IconButton(
                onPressed: _loggingIn ? null : _editDirectory,
                tooltip: '原图保存位置',
                icon: const Icon(Icons.settings_outlined),
              ),
              const SizedBox(width: 9),
              _accountButton(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _gallery(ThemeData theme) {
    final localRoot = _localRoot;
    final localTitle = localRoot
        ?.split(RegExp(r'[/\\]'))
        .where((segment) => segment.isNotEmpty)
        .lastOrNull;
    final title = _isLocal ? localTitle ?? '本地图库' : _feed.title;
    final entries = _entries;
    final failure = _isLocal ? null : _feed.failure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 17, 24, 12),
          child: Row(
            children: [
              if (_related) ...[
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: widget._returnLabel ?? '返回作品',
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Tooltip(
                  message: _isLocal ? localRoot ?? '' : title,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (_isLocal)
                OutlinedButton.icon(
                  onPressed: _openingFolder ? null : _openFolder,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('打开文件夹'),
                )
              else if (_isHistory)
                TextButton(onPressed: _leaveHistory, child: const Text('返回浏览'))
              else if (_isPersonal) ...[
                TextButton(
                  onPressed: () => _showFeed(_browseFeed),
                  child: const Text('返回浏览'),
                ),
              ] else if (_lastSearch case final search? when !_related)
                TextButton(
                  onPressed: () =>
                      _showFeed(_feed == _ranking ? search : _ranking),
                  child: Text(
                    _feed == _ranking
                        ? '返回搜索'
                        : '返回${_ranking.kind.rankingLabel}',
                  ),
                ),
              if (!_isLocal && !_related) ...[
                const SizedBox(width: 8),
                _rankingMenu(),
                const SizedBox(width: 8),
                _personalNavigation(),
              ],
              if (_isPersonal) ...[
                const SizedBox(width: 8),
                SegmentedButton<PixivVisibility>(
                  segments: [
                    for (final scope in PixivVisibility.values)
                      ButtonSegment(value: scope, label: Text(scope.label)),
                  ],
                  selected: {_feed.visibility},
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  onSelectionChanged: _loggingIn
                      ? null
                      : (value) => _showPersonal(_feed.kind, value.single),
                ),
              ],
              if (entries.isNotEmpty && failure != null) ...[
                Flexible(
                  child: Tooltip(
                    message: failure.error.toString(),
                    child: Text(
                      failure.error.toString(),
                      style: TextStyle(color: theme.colorScheme.error),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                _feedRetryButton(_feed, failure.error, failure.page),
              ],
              if (_isHistory)
                IconButton(
                  tooltip: '清空最近浏览',
                  onPressed: entries.isEmpty || _clearingHistory
                      ? null
                      : _clearHistory,
                  icon: const Icon(Icons.delete_outline_rounded),
                )
              else
                IconButton(
                  tooltip: '刷新',
                  onPressed:
                      (_isLocal
                          ? _localLoading || localRoot == null
                          : _loggingIn || _feed.loading)
                      ? null
                      : _refresh,
                  icon: !_isLocal && _feed.loading
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
        ),
        Expanded(child: _galleryViews()),
        if (!_isLocal && _loggingIn)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 10),
            child: Text('等待 Edge 完成登录'),
          ),
      ],
    );
  }

  Widget _galleryViews() {
    if (_related) return _galleryView(_feed);
    final feeds = [
      ..._rankings.values,
      ?_lastSearch,
      if (_openedHistory) _history,
      ..._personalFeeds.values,
    ];
    final masked = !_showPersonalContent && _feed.entries.isNotEmpty;
    Widget panel(_PixivFeed? feed) {
      final visible = _isLocal
          ? feed == null
          : identical(feed, _feed) && !masked;
      return TickerMode(
        key: ObjectKey(feed),
        enabled: visible,
        child: ExcludeFocus(
          excluding: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            child: _galleryView(feed),
          ),
        ),
      );
    }

    // Keep each masonry sliver mounted so it retains its measured columns
    // when switching back to a deeply scrolled list.
    final views = IndexedStack(
      index: _isLocal ? 0 : feeds.indexOf(_feed) + 1,
      sizing: StackFit.expand,
      children: [panel(null), for (final feed in feeds) panel(feed)],
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        views,
        if (masked)
          ColoredBox(
            color: Theme.of(context).colorScheme.surface,
            child: Center(child: _emptyState(_feed, verifyAccount: true)),
          ),
      ],
    );
  }

  Widget _galleryView(_PixivFeed? feed) {
    final entries = feed?.entries ?? _localImages;
    if (entries.isEmpty) {
      return Center(child: _emptyState(feed));
    }
    final controller = feed?.scroll ?? _localScroll;
    final masonry = widget.layouts.masonry(
      feed == null ? GallerySource.local : GallerySource.pixiv,
    );
    final selected = feed == null ? _localSelected : feed.selected;
    return Scrollbar(
      key: ObjectKey(controller),
      controller: controller,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = (constraints.maxWidth / 218).floor().clamp(2, 8);
          Widget card(BuildContext context, int index) => _card(
            context,
            entries[index],
            masonry: masonry,
            selected: selected?.id == entries[index].id,
            lastPage: feed == _history
                ? _session.history.lastPage(entries[index].id)
                : null,
          );
          return CustomScrollView(
            key: feed == null ? PageStorageKey(_localRoot) : null,
            controller: controller,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 2, 24, 18),
                sliver: feed?.kind == PixivFeedKind.following
                    ? SliverList.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, index) =>
                            _artistRow(entries[index] as PixivArtist),
                      )
                    : masonry
                    ? SliverMasonryGrid.count(
                        crossAxisCount: columns,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                        childCount: entries.length,
                        itemBuilder: card,
                      )
                    : SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                        ),
                        itemCount: entries.length,
                        itemBuilder: card,
                      ),
              ),
              if (feed != null && feed.more)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 22),
                    child: Center(
                      child: OutlinedButton(
                        onPressed:
                            feed.loading || _loggingIn || feed.failure != null
                            ? null
                            : () => _load(feed, page: feed.page + 1),
                        child: Text(feed.loading ? '加载中…' : '加载更多'),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _feedRetryButton(_PixivFeed feed, Object error, int page) {
    return TextButton(
      onPressed: _loggingIn ? null : () => _retryFeed(feed),
      child: Text(
        _needsLogin(error)
            ? '重新登录'
            : page > 1
            ? '重试加载更多'
            : feed.entries.isEmpty
            ? '重试'
            : '重试刷新',
      ),
    );
  }

  Widget _emptyState(_PixivFeed? feed, {bool verifyAccount = false}) {
    final local = feed == null;
    final loading = feed?.loading ?? _localLoading;
    final failure = feed?.failure;
    final error = local ? _localError : failure?.error.toString();
    if (loading) return const CircularProgressIndicator();
    if (verifyAccount && failure == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('验证当前 Pixiv 账号后继续浏览'),
          TextButton(
            onPressed: _loggingIn
                ? null
                : () => _showPersonal(feed!.kind, feed.visibility),
            child: const Text('验证账号'),
          ),
        ],
      );
    }
    final message = local
        ? _localRoot == null
              ? '打开文件夹以浏览本地图片'
              : '未找到可浏览的图片'
        : feed.more
        ? '这一页没有可浏览的作品'
        : feed.kind == PixivFeedKind.bookmarks
        ? '暂无${feed.visibility.label}收藏'
        : feed.kind == PixivFeedKind.following
        ? '暂无${feed.visibility.label}关注'
        : feed.kind == PixivFeedKind.history
        ? '打开 Pixiv 作品后会显示在这里'
        : '没有找到作品';
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            error == null
                ? local
                      ? Icons.folder_open_outlined
                      : Icons.collections_outlined
                : Icons.error_outline_rounded,
            size: 36,
          ),
          const SizedBox(height: 12),
          Text(error ?? message, textAlign: TextAlign.center),
          if (failure != null)
            _feedRetryButton(feed!, failure.error, failure.page)
          else if (error != null)
            TextButton(onPressed: _refresh, child: const Text('重试'))
          else if (feed != null && feed.more)
            OutlinedButton(
              onPressed: _loggingIn
                  ? null
                  : () => _load(feed, page: feed.page + 1),
              child: const Text('加载更多'),
            ),
        ],
      ),
    );
  }

  Widget _artistRow(PixivArtist artist) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    child: ListTile(
      key: ValueKey('artist-${artist.id}'),
      leading: _artistAvatar(artist, 20),
      selected: _selection?.id == artist.id,
      title: Text(artist.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _openArtist(artist),
    ),
  );

  Widget _artistAvatar(PixivArtist artist, double radius) => CircleAvatar(
    radius: radius,
    child: artist.avatar.isEmpty
        ? const Icon(Icons.person_outline_rounded)
        : ClipOval(
            child: SizedBox.square(
              dimension: radius * 2,
              child: GalleryImage(
                picture: _remotePicture((url: artist.avatar, fallback: '')),
                fit: BoxFit.cover,
                decodeWidth: (radius * 4).round(),
              ),
            ),
          ),
  );

  void _openArtist(PixivArtist artist) {
    _select(artist);
    _browseRelated((
      kind: PixivFeedKind.author,
      query: artist.id,
      title: '作者 · ${artist.title}',
    ), returnLabel: '返回关注');
  }

  Widget _card(
    BuildContext context,
    GalleryEntry work, {
    required bool masonry,
    required bool selected,
    int? lastPage,
  }) {
    final palette = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: selected
          ? BorderSide(width: 2, color: palette.primary)
          : BorderSide.none,
    );
    return AspectRatio(
      key: ValueKey(work.id),
      aspectRatio: masonry ? work.aspect.clamp(0.55, 2.4) : 1,
      child: Material(
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            GalleryImage(
              picture: _picture(work, 480),
              fit: BoxFit.cover,
              decodeWidth: 500,
            ),
            if (work.pageCount > 1)
              Align(
                alignment: Alignment.topRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  margin: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.63),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    lastPage == null
                        ? '${work.pageCount} 页'
                        : '续看 ${lastPage + 1} / ${work.pageCount}',
                    style: const TextStyle(fontSize: 11, color: Colors.white),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 18, 12, 9),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.68),
                    ],
                  ),
                ),
                child: Text(
                  work.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            Material(
              color: Colors.transparent,
              child: InkWell(
                key: ValueKey('work-hit-${work.id}'),
                onTap: () => _select(work),
                onDoubleTap: () => _open(work),
                onSecondaryTapDown: (event) =>
                    _workMenu(work, event.globalPosition),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewPane(ThemeData theme) {
    final work = _selection;
    final following = _isPersonal && _feed.kind == PixivFeedKind.following;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border(
          left: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: work == null
          ? Center(
              child: Text(
                following
                    ? '点击作者查看作品'
                    : _isLocal
                    ? '选择图片后预览'
                    : '选择作品后预览',
              ),
            )
          : work is PixivArtist
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _artistAvatar(work, 34),
                    const SizedBox(height: 12),
                    Text(
                      work.title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton(
                      onPressed: () => _openArtist(work),
                      child: const Text('查看作者作品'),
                    ),
                  ],
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 21, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: GestureDetector(
                        onDoubleTap: () => _open(work),
                        child: GalleryImage(
                          picture: _picture(work, 1200),
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 13),
                  Text(
                    work.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  if (work is LocalImage)
                    Tooltip(
                      message: work.path,
                      child: Text(
                        work.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else if (work.subtitle.isNotEmpty)
                    Text(
                      work.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: 9),
                  Text(
                    [
                      if (work is PixivWork) '${work.pageCount} 页',
                      if (work.width > 0 && work.height > 0)
                        '${work.width} × ${work.height}',
                    ].join(' · '),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: () => _open(work),
                    icon: const Icon(Icons.open_in_full_rounded),
                    label: const Text('打开大图'),
                  ),
                  const SizedBox(height: 7),
                  _entryAction(work),
                ],
              ),
            ),
    );
  }
}

class _DownloadFolderDialog extends StatefulWidget {
  const _DownloadFolderDialog({required this.path});

  final String path;

  @override
  State<_DownloadFolderDialog> createState() => _DownloadFolderDialogState();
}

class _DownloadFolderDialogState extends State<_DownloadFolderDialog> {
  late final TextEditingController _path = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.path,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.path.length),
    ),
  );
  String? _error;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  void _save() {
    final value = _path.text.trim();
    if (!_isValidPath(value)) {
      setState(() => _error = '请输入有效的绝对路径');
      return;
    }
    Navigator.of(context).pop(value);
  }

  bool _isValidPath(String value) {
    if (value.isEmpty || !File(value).isAbsolute) return false;
    try {
      Uri.file(value, windows: Platform.isWindows);
      return true;
    } on ArgumentError {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('原图保存位置'),
      content: SizedBox(
        width: 480,
        child: TextField(
          controller: _path,
          autofocus: true,
          decoration: InputDecoration(errorText: _error),
          onSubmitted: (_) => _save(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
