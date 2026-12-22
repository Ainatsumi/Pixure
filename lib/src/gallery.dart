import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';

import 'adjacent_preview.dart';
import 'artist_header.dart';
import 'bookmark_action.dart';
import 'bridge_runtime.dart';
import 'cache_settings.dart';
import 'runtime_settings.dart';
import 'gallery_entry.dart';
import 'gallery_session.dart';
import 'gallery_downloads.dart';
import 'download_queue.dart';
import 'download_tools.dart';
import 'download_folder_dialog.dart';
import 'gallery_image.dart';
import 'gallery_chrome.dart';
import 'gallery_tile.dart';
import 'gallery_scroll.dart';
import 'gallery_layouts.dart';
import 'local_library.dart';
import 'network_route.dart';
import 'network_settings.dart';
import 'operation_cancellation.dart';
import 'preview_cache.dart';
import 'pixiv_history.dart';
import 'personal_center.dart';
import 'personal_library.dart';
import 'pixiv_source.dart';
import 'pixiv_search_field.dart';
import 'search_filters.dart';
import 'search_preferences.dart';
import 'discover_dialog.dart';
import 'update_about.dart';
import 'update_source.dart';
import 'viewer.dart';

typedef _ArtworkContext = ({
  GalleryFeed feed,
  int generation,
  List<PixivWork> works,
});

class GalleryHome extends StatefulWidget {
  const GalleryHome({
    required this.source,
    required this.localLibrary,
    required this.layouts,
    this.history,
    this.preferences,
    this.downloads,
    super.key,
  }) : _privateBranch = false,
       _discovery = null,
       _sharedSession = null,
       _returnLabel = null;

  const GalleryHome._related(
    this._discovery,
    this._sharedSession,
    this._returnLabel, {
    required this._privateBranch,
    required this.source,
    required this.localLibrary,
    required this.layouts,
  }) : history = null,
       preferences = null,
       downloads = null;

  final PixivSource source;
  final LocalLibrary localLibrary;
  final GalleryLayouts layouts;
  final PixivHistory? history;
  final SearchPreferences? preferences;
  final DownloadQueue? downloads;
  final bool _privateBranch;
  final PixivDiscovery? _discovery;
  final GallerySession? _sharedSession;
  final String? _returnLabel;

  @override
  State<GalleryHome> createState() => _GalleryHomeState();
}

class _GalleryHomeState extends State<GalleryHome> {
  static const _desktop = MethodChannel('pixure/desktop');
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _localScroll = ScrollController();
  late final _session =
      widget._sharedSession ??
      GallerySession(
        widget.history ?? PixivHistory(),
        widget.downloads ?? DownloadQueue(widget.source),
        widget.preferences ?? SearchPreferences(),
      );
  final _rankings = {
    for (final kind in PixivFeedKind.values)
      if (kind.rankingLabel case final label?)
        kind: GalleryFeed(kind, 'Pixiv $label'),
  };
  final _history = GalleryFeed(PixivFeedKind.history, '最近浏览');
  List<PixivVisit> _seenHistory = const [];
  late GalleryFeed _beforeHistory;
  var _openedHistory = false;
  var _clearingHistory = false;
  ArtistProfile? _seenFollowChange;
  var _profileRevision = 0;
  final _personalFeeds = {
    (PixivFeedKind.recommendations, PixivVisibility.public): GalleryFeed(
      PixivFeedKind.recommendations,
      '为你推荐',
    ),
    (PixivFeedKind.followUpdates, PixivVisibility.public): GalleryFeed(
      PixivFeedKind.followUpdates,
      '关注动态',
    ),
    for (final visibility in PixivVisibility.values) ...{
      (PixivFeedKind.bookmarks, visibility): GalleryFeed(
        PixivFeedKind.bookmarks,
        '我的收藏',
        visibility: visibility,
      ),
      (PixivFeedKind.following, visibility): GalleryFeed(
        PixivFeedKind.following,
        '我的关注',
        visibility: visibility,
      ),
    },
  };
  final _personalVisibility = <PixivFeedKind, PixivVisibility>{};
  GalleryBookmarkChange? _seenBookmarkChange;
  late GalleryFeed _ranking = _rankings[PixivFeedKind.daily]!;
  late GalleryFeed _browseFeed = _ranking;
  var _observedLoginCheck = 0;
  late GalleryFeed _feed;
  GalleryFeed? _lastSearch;
  var _searchFilters = defaultPixivSearchFilters;
  int _lookupRevision = 0;
  OperationCancellation? _artworkLookup;
  bool _lookingUpArtwork = false;
  var _preview = false;
  var _peek = false;
  SearchPreferences get _prefs => _session.preferences;

  var _source = GallerySource.pixiv;
  var _openingFolder = false;
  OperationCancellation? _localScan;
  bool get _localLoading => _localScan != null;
  var _localScanned = 0;
  bool _localHasSnapshot = false;
  String? _localRoot;
  String? _localError;
  String? _localNote;
  LocalImage? _localSelected;
  List<LocalImage> _localImages = [];
  final _localSearch = TextEditingController();
  String get _localQuery => _localSearch.text.trim().toLowerCase();
  List<LocalImage> get _filteredImages {
    final query = _localQuery;
    if (query.isEmpty) return _localImages;
    final folders = _queue.history
        .where((r) => r.matches(query))
        .map((r) => Directory(r.folder).path.toLowerCase())
        .toSet();
    return _localImages
        .where(
          (image) =>
              image.path.toLowerCase().contains(query) ||
              folders.contains(File(image.path).parent.path.toLowerCase()),
        )
        .toList();
  }

  MaterialPageRoute<void>? _viewerRoute;

  bool get _private =>
      _session.privateBrowsing ||
      widget._privateBranch ||
      _feed.kind.isAgeRestricted;
  bool get _related => widget._discovery != null;
  bool get _loggingIn => _session.loggingIn;
  bool get _canDownload => !_loggingIn;
  PersonalLibrary get _library => _session.history.library;
  DownloadQueue get _queue => _session.download;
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
      ? _filteredImages
      : _showPersonalContent
      ? _visibleEntries(_feed)
      : [];
  GalleryEntry? get _selection => _isLocal
      ? _localSelected
      : _showPersonalContent
      ? (_prefs.hidden(_feed.selected) ? null : _feed.selected)
      : null;

  @override
  void initState() {
    super.initState();
    final discovery = widget._discovery;
    _feed = discovery == null
        ? _ranking
        : GalleryFeed(discovery.kind, discovery.title, query: discovery.query);
    _session.addListener(_sessionChanged);
    if (!_related) {
      _syncHistory();
      _queue.onLoginRequired = _requireLogin;
    }
    unawaited(_load(_feed));
    if (widget._sharedSession == null) unawaited(_checkLogin());
  }

  void _sessionChanged() {
    setState(() {
      if (!_related) _syncHistory();
      if (_observedLoginCheck != _session.loginCheckId) {
        _observedLoginCheck = _session.loginCheckId;
        if (!_related &&
            _session.personalOwner == null &&
            !_session.personalVerified &&
            _personalFeeds.values.any((feed) => feed.page > 0)) {
          _resetPersonalFeeds();
        }
        for (final feed in _rankings.values.where(
          (feed) => feed.kind.isAgeRestricted,
        )) {
          _discardRestrictedRanking(feed);
        }
      }
      final follow = _session.followChange;
      if (follow != null && !identical(follow, _seenFollowChange)) {
        _seenFollowChange = follow;
        if (!_related && _session.personalOwner != null) {
          if (_session.personalOwner != follow.owner) {
            _resetPersonalFeeds();
            _session.personalVerified = false;
            _session.loginCheckId++;
          } else {
            for (final feed in _personalFeeds.values.where(
              (f) => f.kind == PixivFeedKind.following,
            )) {
              feed.bookmarkRevision++;
              if (follow.followed) {
                // Existing profiles do not expose visibility. Re-read both scopes.
                feed.page = 0;
                feed.failure = null;
                feed.entries = [];
                feed.selected = null;
                feed.more = false;
              } else {
                feed.entries = feed.entries
                    .where((e) => e.id != follow.artist.id)
                    .toList();
                if (feed.selected?.id == follow.artist.id) feed.selected = null;
                feed.bookmarkOffsetsChanged = true;
              }
            }
          }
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

  void _discardRestrictedRanking(GalleryFeed feed) {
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
      feed.loadCancellation?.cancel();
      feed.scroll.dispose();
    }
    _history.scroll.dispose();
    _lastSearch?.loadCancellation?.cancel();
    _lastSearch?.scroll.dispose();
    for (final feed in _personalFeeds.values) {
      feed.scroll.dispose();
    }
    if (_related) {
      _feed.loadCancellation?.cancel();
      _feed.scroll.dispose();
    }
    _localScan?.cancel();
    _artworkLookup?.cancel();
    _localSearch.dispose();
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
    if (_isLocal) _cancelLocalScan();
    _cancelArtworkLookup();
    setState(() {
      _peek = false;
      _source = source;
    });
  }

  void _cancelLocalScan() {
    final cancellation = _localScan;
    if (cancellation == null) return;
    cancellation.cancel();
    setState(() {
      _localScan = null;
      _localNote = _localHasSnapshot ? '已取消重扫，保留上次结果' : '已停止扫描，保留已读取结果';
    });
  }

  Future<void> _scanFolder(String folder) async {
    final retain = folder == _localRoot && _localHasSnapshot;
    _localScan?.cancel();
    final cancellation = OperationCancellation();
    final found = <LocalImage>[];
    setState(() {
      _localRoot = folder;
      _localScan = cancellation;
      _localScanned = 0;
      _localNote = null;
      _localError = null;
      if (!retain) {
        _localSearch.clear();
        _localHasSnapshot = false;
        _localImages = found;
        _localSelected = null;
        _peek = false;
      }
    });
    if (!retain && _localScroll.hasClients) _localScroll.jumpTo(0);
    bool current() => mounted && identical(_localScan, cancellation);
    try {
      await widget.localLibrary.scanFolder(
        folder,
        cancellation: cancellation,
        onBatch: (batch) {
          if (!current() || cancellation.cancelled) return;
          setState(() {
            found.addAll(batch);
            _localScanned = found.length;
          });
        },
      );
      if (current()) {
        setState(() {
          _localHasSnapshot = true;
          if (retain) {
            final selected = _localSelected?.id;
            _localImages = found;
            _localSelected = found
                .where((image) => image.id == selected)
                .firstOrNull;
          }
        });
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _localError = retain ? '重扫失败，已保留上次结果：$error' : error.toString();
        });
      }
    } finally {
      if (current()) setState(() => _localScan = null);
    }
  }

  void _refresh() {
    if (_isHistory) return;
    if (!_isLocal) {
      if (_feed.kind == PixivFeedKind.author) _profileRevision++;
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

  Future<void> _load(GalleryFeed feed, {int page = 1}) async {
    if (_loggingIn || feed.loading) return;
    final loginCheck = _session.loginCheckId;
    final revision = feed.bookmarkRevision;
    final rebuild = feed.bookmarkOffsetsChanged;
    final cancellation = feed.loadCancellation = OperationCancellation();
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
      final similar = feed.kind == PixivFeedKind.similar
          ? await widget.source.similar(
              feed.query,
              page == 1 ? null : feed.remainingSimilarIds,
            )
          : null;
      if (cancellation.cancelled) return;
      final online = personal == null && similar == null
          ? await widget.source.works(
              feed.query,
              page,
              kind: feed.kind,
              filters: feed.searchFilters,
              cancellation: cancellation,
            )
          : null;
      if (!mounted ||
          cancellation.cancelled ||
          (feed.kind.needsAccount && loginCheck != _session.loginCheckId)) {
        return;
      }
      final actualPage = personal?.page ?? page;
      final ownerChanged =
          personal != null && _session.personalOwner != personal.owner;
      final unique = <String, GalleryEntry>{
        if (actualPage > 1 && !ownerChanged && !rebuild)
          for (final entry in feed.entries) entry.id: entry,
        for (final entry
            in personal?.entries ?? similar?.works ?? online!.works)
          entry.id: entry,
      };
      if (feed.kind == PixivFeedKind.recommendations &&
          !ownerChanged &&
          actualPage > 1 &&
          unique.length == feed.entries.length) {
        throw const PixivException('本批推荐没有新作品，请稍后重试。');
      }
      setState(() {
        if (ownerChanged) _resetPersonalFeeds();
        for (final work
            in (personal?.entries ?? similar?.works ?? online!.works)
                .whereType<PixivWork>()) {
          if (feed.kind == PixivFeedKind.bookmarks || work.bookmarked != null) {
            _session.knownBookmarks[work.id] =
                feed.kind == PixivFeedKind.bookmarks || work.bookmarked == true;
          }
        }
        if (actualPage == 1 || ownerChanged || rebuild) feed.generation++;
        feed.entries = unique.values.toList();
        feed.selected = unique[feed.selected?.id];
        feed.remainingSimilarIds = similar?.remaining;
        feed.more =
            personal?.more ?? similar?.remaining.isNotEmpty ?? online!.more;
        feed.page = actualPage;
        feed.bookmarkOffsetsChanged = false;
      });
      if (feed.kind == PixivFeedKind.recommendations &&
          actualPage == 1 &&
          feed.scroll.hasClients) {
        feed.scroll.jumpTo(0);
      }
      if (personal != null || feed.kind.isAgeRestricted) {
        _session.update(() {
          if (personal != null) {
            if (_library.owner != personal.owner) {
              _library.select(personal.owner);
            }
            _queue.account = personal.owner;
            _session.personalOwner = personal.owner;
            _session.personalVerified = true;
          }
          _session.loginRequired = false;
          _session.loginStatus = PixivLoginStatus.signedIn;
        });
      }
    } catch (error) {
      if (!mounted ||
          cancellation.cancelled ||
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
      if (identical(feed.loadCancellation, cancellation)) {
        feed.loadCancellation = null;
      }
      if (mounted && !cancellation.cancelled) {
        setState(() => feed.loading = false);
      }
    }
  }

  Future<PixivPersonalBatch> _loadPersonal(
    GalleryFeed feed,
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
    _session.knownBookmarks.clear();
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

  void _showFeed(GalleryFeed feed) {
    _searchFocus.unfocus();
    _cancelArtworkLookup();
    _search.text = feed.kind == PixivFeedKind.search ? feed.query : '';
    setState(() {
      _peek = false;
      _feed = feed;
      if (feed.kind == PixivFeedKind.search) {
        _searchFilters = feed.searchFilters;
      }
      if (!feed.kind.isPersonal && feed != _history) _browseFeed = feed;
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
        content: const Text(
          '清除本机所有账号的浏览记录、统计和续看页码，包括已屏蔽作品。保留稍后再看列表、搜索记录、图片缓存和下载文件。',
        ),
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
    final saving = Future.wait([
      _session.history.clear(),
      _library.clearActivity(),
    ]);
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

  Future<void> _recordVisit(PixivWork work, int page, bool opened) async {
    if (work.privateWork || _session.privateBrowsing) return;
    final saved = Future.wait([
      _session.history.record(work, page),
      _library.viewed(work, page, opened: opened),
    ]);
    _session.update(() {});
    try {
      await saved;
    } on FileSystemException {
      if (mounted) _notice('无法保存浏览记录，请检查应用数据目录。');
    }
  }

  void _showPersonal(PixivFeedKind kind, [PixivVisibility? visibility]) {
    final scope = kind.hasPersonalVisibility
        ? visibility ?? _personalVisibility[kind] ?? PixivVisibility.public
        : PixivVisibility.public;
    if (kind.hasPersonalVisibility) _personalVisibility[kind] = scope;
    final feed = _personalFeeds[(kind, scope)]!;
    _showFeed(feed);
    if (feed.failure == null &&
        (feed.page == 0 || !_session.personalVerified)) {
      unawaited(_load(feed, page: feed.page == 0 ? 1 : feed.page));
    }
  }

  Future<void> _loginFromMenu({bool switchAccount = false}) async {
    final feed = _feed;
    if (await _openLogin(switchAccount: switchAccount) &&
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

  void _showRanking(GalleryFeed feed) {
    _switchSource(GallerySource.pixiv);
    _ranking = feed;
    _showFeed(feed);
  }

  bool _needsLogin(Object error) =>
      error is PixivException &&
      error.requiresLogin &&
      _session.loginStatus != PixivLoginStatus.signedIn;

  Future<void> _retryFeed(GalleryFeed feed) async {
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

  bool _isArtworkReference(String value) =>
      RegExp(r'^[0-9]+$').hasMatch(value) ||
      RegExp(
        r'^(?:https?:|www\.|pixiv\.net\b)|://',
        caseSensitive: false,
      ).hasMatch(value);

  Future<void> _editSearchFilters() async {
    final filters = await showDialog<PixivSearchFilters>(
      context: context,
      builder: (context) => SearchFiltersDialog(filters: _searchFilters),
    );
    if (!mounted || filters == null) return;
    setState(() => _searchFilters = filters);
    final entered = _search.text.trim();
    if (entered.isNotEmpty && !_isArtworkReference(entered)) {
      _searchKeyword(entered);
    } else if (_feed.kind == PixivFeedKind.search) {
      _searchKeyword(_feed.query);
    }
  }

  void _submitSearch(String input) {
    final value = input.trim();
    if (_isArtworkReference(value)) {
      unawaited(_openArtwork(value));
    } else if (value.isEmpty) {
      _showRanking(_ranking);
    } else {
      _searchKeyword(value);
    }
  }

  void _searchKeyword(String value) {
    if (!_private) unawaited(_saveSearch(_prefs.record(value)));
    if (value == _lastSearch?.query &&
        _searchFilters == _lastSearch?.searchFilters) {
      _showFeed(_lastSearch!);
    } else {
      final previous = _lastSearch;
      final feed = _lastSearch = GalleryFeed(
        PixivFeedKind.search,
        '搜索 · $value',
        query: value,
        searchFilters: _searchFilters,
      );
      _showFeed(feed);
      previous?.loadCancellation?.cancel();
      previous?.scroll.dispose();
      unawaited(_load(feed));
    }
  }

  // Invalidate both in-flight responses and retry actions, even if the user
  // edits the field back to the same ID without submitting it again.
  void _cancelArtworkLookup() {
    _lookupRevision++;
    _artworkLookup?.cancel();
    _artworkLookup = null;
    if (_lookingUpArtwork) setState(() => _lookingUpArtwork = false);
  }

  Future<void> _openArtwork(String input) async {
    if (_loggingIn || _isLocal || _viewerRoute != null) return;
    final revision = ++_lookupRevision;
    _artworkLookup?.cancel();
    final cancellation = _artworkLookup = OperationCancellation();
    bool current() => mounted && revision == _lookupRevision;
    setState(() => _lookingUpArtwork = true);
    try {
      final work = await widget.source.artwork(
        input,
        cancellation: cancellation,
      );
      if (!current()) return;
      _search.text = _feed.query;
      _open(work, select: false);
    } catch (error) {
      if (!current()) return;
      final requiresLogin = error is PixivException && error.requiresLogin;
      if (requiresLogin) _requireLogin();
      _notice(
        error.toString(),
        action: error is PixivException && error.code == 'invalid_artwork'
            ? null
            : SnackBarAction(
                label: requiresLogin ? '重新登录' : '重试',
                onPressed: () async {
                  if (!current()) return;
                  if (_needsLogin(error) && !await _openLogin()) return;
                  if (current()) await _openArtwork(input);
                },
              ),
      );
    } finally {
      if (current()) {
        _artworkLookup = null;
        setState(() => _lookingUpArtwork = false);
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
      if (status == PixivLoginStatus.signedIn) {
        _library.identify(widget.source);
      } else {
        _library.select(status == PixivLoginStatus.signedOut ? 'guest' : null);
      }
      _queue.signedIn = status == PixivLoginStatus.signedIn;
      _session.update(() {
        _session.loginStatus = status;
        if (status == PixivLoginStatus.signedIn) _session.loginRequired = false;
      });
    }
  }

  void _requireLogin() {
    if (_session.loginRequired) return;
    _library.select(null);
    _queue.pauseForLogin();
    _session.update(() {
      _session.knownBookmarks.clear();
      _session.loginCheckId++;
      _session.loginRequired = true;
      _session.loginStatus = PixivLoginStatus.signedOut;
      _session.personalVerified = false;
    });
  }

  Future<bool> _openLogin({bool switchAccount = false}) async {
    if (_loggingIn) return false;
    _library.select(null);
    _session.update(() {
      _session.knownBookmarks.clear();
      _session.loginCheckId++;
      _session.loggingIn = true;
      _session.personalVerified = false;
    });
    final source = widget.source;
    final switching = switchAccount && source is AccountSwitcher;
    _notice(
      switching
          ? '请在 Edge 中切换 Pixiv 账号，完成后关闭登录窗口。'
          : '请在 Edge 登录 Pixiv。登录成功后会自动返回，关窗可取消。',
    );
    try {
      final status = switching
          ? await (source as AccountSwitcher).switchAccount()
          : await source.login();
      if (status == PixivLoginStatus.signedIn) {
        _library.identify(widget.source);
      } else {
        _library.select(status == PixivLoginStatus.signedOut ? 'guest' : null);
      }
      _queue.signedIn = status == PixivLoginStatus.signedIn;
      _queue.account = null;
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
      if (status == PixivLoginStatus.signedIn) {
        unawaited(_activateWindow());
        await _resumeDownloads();
      }
      return status == PixivLoginStatus.signedIn;
    } catch (error) {
      _session.update(() => _session.loginStatus = PixivLoginStatus.unknown);
      _notice(error.toString());
      return false;
    } finally {
      _session.update(() => _session.loggingIn = false);
    }
  }

  Future<void> _resumeDownloads() async {
    try {
      if (!_queue.tasks.any((t) => t.needsLogin)) {
        _queue.clearBlock();
        return;
      }
      final account = await widget.source.accountId();
      if (!mounted) return;
      if (!_queue.resumeAccount(account)) _notice('账号不同，原账号的下载仍已暂停。请切回原账号。');
    } catch (error) {
      if (error is PixivException && error.requiresLogin) _requireLogin();
      _notice('暂未能核对下载账号，任务已保留。$error');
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

  Future<void> _batchDownload() async {
    final works = _entries
        .whereType<PixivWork>()
        .where((w) => !w.animated)
        .toList();
    if (works.isEmpty) {
      _notice('没有可下载的静态作品');
      return;
    }
    final destination = _session.directory ?? widget.layouts.downloadDirectory;
    try {
      final folder = destination ?? await _systemDownloadRoot();
      if (!mounted) return;
      final chosen = await chooseBatch(
        context,
        works,
        (w) => GalleryImage(
          picture: _picture(w, 480),
          fit: BoxFit.cover,
          decodeWidth: 100,
        ),
        folder,
      );
      if (!mounted || chosen == null || !_canDownload) return;
      _session.hideStatus = false;
      final count = _queue.addBatch(chosen, destination, record: !_private);
      _notice(
        '已加入 $count 部 · 跳过重复任务 ${chosen.length - count} 部',
        action: SnackBarAction(label: '查看队列', onPressed: _showQueue),
      );
    } catch (error) {
      _notice(error.toString());
    }
  }

  Future<void> _offlineDownloads() async {
    try {
      final folder =
          _session.directory ??
          widget.layouts.downloadDirectory ??
          await _systemDownloadRoot();
      if (mounted) await _scanFolder(folder);
    } catch (error) {
      _notice(error.toString());
    }
  }

  Future<void> _compare(String first, bool another) async {
    final source = widget.localLibrary;
    if (source is! DuplicateSource) return;
    try {
      final second = another
          ? await _desktop.invokeMethod<String>('pickFolder')
          : first;
      final revision = DateTime.now().microsecondsSinceEpoch.toString();
      if (!mounted || second == null) return;
      await compareFolders(
        context,
        source as DuplicateSource,
        first,
        second,
        _reveal,
        (path) => GalleryImage(
          picture: _picture(
            LocalImage(
              path: path,
              title: path,
              width: 0,
              height: 0,
              revision: revision,
            ),
            480,
          ),
          fit: BoxFit.contain,
          decodeWidth: 120,
        ),
      );
    } catch (error) {
      _notice(error.toString());
    }
  }

  Future<void> _download(
    PixivWork work, {
    int? pageIndex,
    bool privateViewer = false,
  }) async {
    if (!_canDownload) return;
    final destination = _session.directory ?? widget.layouts.downloadDirectory;
    if (_queue.systemDirectory == null) {
      try {
        await _systemDownloadRoot();
      } on PixivException {
        // The queue can still report the underlying transfer error.
      }
    }
    if (!mounted || !_canDownload) return;
    _session.hideStatus = false;
    if (!_queue.add(
      work,
      destination,
      pageIndex,
      record: !privateViewer && !_private,
    )) {
      _notice(
        '未重复加入：同一作品在此目录的待下载页码有重叠。',
        action: SnackBarAction(label: '查看队列', onPressed: _showQueue),
      );
    } else if (_queue.current?.work.id != work.id ||
        _queue.current?.pageIndex != pageIndex) {
      _notice('已加入下载队列 · ${work.title}');
    }
  }

  Future<void> _retryDownload(DownloadTask task) async {
    if (!_canDownload) return;
    if (task.needsLogin) {
      if (_session.loginStatus != PixivLoginStatus.signedIn ||
          (task.owner != null &&
              _queue.account != null &&
              task.owner != _queue.account)) {
        await _openLogin();
      } else {
        await _resumeDownloads();
      }
      // Auto-resume covers tasks paused by login; an explicitly paused task
      // resumes here only because this user requested it.
      if (!mounted || task.needsLogin || !task.userPaused) return;
    }
    if (task.error case final PixivException error when error.requiresLogin) {
      if (_session.loginStatus != PixivLoginStatus.signedIn &&
          !await _openLogin()) {
        return;
      }
    }
    if (!mounted) return;
    _session.hideStatus = false;
    _queue.retry(task);
  }

  GalleryDownloads get _downloadUI => GalleryDownloads(
    queue: _queue,
    changes: _session,
    canDownload: () => _canDownload,
    hidden: () => _session.hideStatus,
    dismiss: () => _session.update(() => _session.hideStatus = true),
    retry: _retryDownload,
    relocate: _retryAtNewDirectory,
    reveal: _reveal,
  );

  void _showQueue() => _downloadUI.show(context);
  Widget _downloadStatus() => _downloadUI.status();

  Future<String> _systemDownloadRoot() async =>
      _queue.systemDirectory ??= await widget.source.downloadRoot();

  Future<String?> _pickDownloadFolder() =>
      _desktop.invokeMethod<String>('pickDownloadFolder');

  Future<void> _editDirectory() async {
    try {
      final defaultPath = await _systemDownloadRoot();
      if (!mounted) return;
      final chosen = await showDialog<DownloadFolderChoice>(
        context: context,
        builder: (context) => DownloadFolderDialog(
          path:
              _session.directory ??
              widget.layouts.downloadDirectory ??
              defaultPath,
          pickFolder: _pickDownloadFolder,
        ),
      );
      if (!mounted || chosen == null) return;
      if (chosen.remember) {
        _session.update(() => _session.directory = null);
        try {
          await widget.layouts.setDownloadDirectory(chosen.path);
        } on FileSystemException {
          _notice('无法保存默认目录，本次运行仍会使用该位置。');
        }
      } else {
        _session.update(() => _session.directory = chosen.path);
      }
    } catch (error) {
      _notice(error.toString());
    }
  }

  Future<void> _retryAtNewDirectory(
    DownloadTask task,
    BuildContext anchor,
  ) async {
    try {
      final systemPath = await _systemDownloadRoot();
      if (!mounted || !anchor.mounted) return;
      final chosen = await showDialog<DownloadFolderChoice>(
        context: anchor,
        builder: (context) => DownloadFolderDialog(
          path: task.directory ?? systemPath,
          pickFolder: _pickDownloadFolder,
          taskOnly: true,
        ),
      );
      final path = chosen?.path;
      if (path == null || !mounted) return;
      if (!_queue.relocate(task, path)) {
        if (anchor.mounted) {
          // A modal queue would hide the page snackbar; report where the user is.
          await showDialog<void>(
            context: anchor,
            builder: (context) => AlertDialog(
              title: const Text('无法改目录重试'),
              content: const Text('目标目录与队列中同一作品的下载页码重叠，或此任务已不再可重试。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
        }
        return;
      }
      await _retryDownload(task);
    } catch (error) {
      _notice(error.toString());
    }
  }

  void _select(GalleryEntry entry, {bool preview = false}) {
    _peek = preview;
    setState(() {
      if (entry is LocalImage) {
        _localSelected = entry;
      } else {
        _feed.selected = entry;
      }
    });
  }

  GalleryPicture _picture(GalleryEntry entry, int? maxEdge) {
    return switch (entry) {
      LocalImage() => (
        key: (entry.path, entry.revision, maxEdge),
        load: (cancellation, _) => entry.previewError == null
            ? widget.localLibrary.localPreview(
                entry,
                maxEdge,
                cancellation: cancellation,
              )
            : Future.error(PixivException(entry.previewError!)),
        refresh: null,
      ),
      PixivWork() => _remotePicture(
        (maxEdge ?? 2400) <= 480 ? entry.thumbnail : entry.cover,
      ),
      _ => throw ArgumentError.value(entry),
    };
  }

  GalleryPicture _remotePicture(PixivImageRef image) => (
    key: image,
    load: (cancel, foreground) => widget.source.image(
      image,
      foreground: foreground,
      cancellation: cancel,
    ),
    refresh: (cancel, foreground) => widget.source.image(
      image,
      refresh: true,
      foreground: foreground,
      cancellation: cancel,
    ),
  );

  Widget _entryAction(
    GalleryEntry entry, {
    int? pageIndex,
    int pageCount = 1,
    bool privateViewer = false,
  }) {
    if (entry is LocalImage) {
      return FilledButton.icon(
        onPressed: () => _copyEntry(entry),
        icon: const Icon(Icons.content_copy_rounded),
        label: const Text('复制路径'),
      );
    }
    final work = entry as PixivWork;
    if (work.animated) {
      return FilledButton.icon(
        onPressed: () => _open(work),
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('播放动图'),
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([_session, _session.download]),
      builder: (context, _) {
        if (pageIndex == null || (pageCount == 1 && work.pageCount == 1)) {
          return FilledButton.icon(
            onPressed: _canDownload
                ? () => _download(work, privateViewer: privateViewer)
                : null,
            icon: const Icon(Icons.download_rounded),
            label: const Text('下载原图'),
          );
        }
        return MenuAnchor(
          // If scrolling changes the active page, dismiss the old target
          // rather than changing a menu entry underneath the pointer.
          key: ValueKey(pageIndex),
          menuChildren: [
            MenuItemButton(
              onPressed: _canDownload
                  ? () => _download(
                      work,
                      pageIndex: pageIndex,
                      privateViewer: privateViewer,
                    )
                  : null,
              child: Text('下载当前页 · 第 ${pageIndex + 1} 页'),
            ),
            MenuItemButton(
              onPressed: _canDownload
                  ? () => _download(work, privateViewer: privateViewer)
                  : null,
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

  void _open(
    GalleryEntry work, {
    bool select = true,
    int? savedPage,
    _ArtworkContext? artworkContext,
    MaterialPageRoute<void>? replace,
    bool startImmersive = false,
    bool privateBranch = false,
  }) {
    if (replace != null &&
        (!identical(_viewerRoute, replace) || !replace.isCurrent)) {
      return;
    }
    var opened = true;
    _searchFocus.unfocus();
    _cancelArtworkLookup();
    if (select) _select(work);
    var privateViewer =
        privateBranch || _private || (work is PixivWork && work.privateWork);
    final detailCancellation = OperationCancellation();
    final feed = _feed;
    final revision = feed.generation;
    final loginCheck = _session.loginCheckId;
    final visibleContext =
        artworkContext ??
        (select &&
                !_isLocal &&
                work is PixivWork &&
                (feed.kind == PixivFeedKind.search ||
                    feed.kind.rankingLabel != null)
            ? (
                feed: feed,
                generation: revision,
                works: List<PixivWork>.unmodifiable(
                  _entries.whereType<PixivWork>(),
                ),
              )
            : null);
    final currentIndex =
        visibleContext?.works.indexWhere((entry) => entry.id == work.id) ?? -1;
    late final MaterialPageRoute<void> route;
    final neighbors =
        select &&
            work is PixivWork &&
            !work.animated &&
            !privateViewer &&
            !_isLocal &&
            !_isHistory &&
            !_isPersonal &&
            widget.layouts.enabled(GalleryOption.preloadAdjacent)
        ? adjacentPreviews(_entries, work)
        : const <PixivImageRef>[];
    final warmup = neighbors.isEmpty
        ? null
        : AdjacentPreviewWarmup(
            widget.source,
            neighbors,
            () =>
                mounted &&
                route.isCurrent &&
                !privateViewer &&
                !_private &&
                !_session.loggingIn &&
                _session.loginCheckId == loginCheck &&
                identical(_feed, feed) &&
                feed.generation == revision &&
                widget.layouts.enabled(GalleryOption.preloadAdjacent),
          );
    ValueChanged<bool>? artworkInDirection(int delta) {
      final view = visibleContext;
      final targetIndex = currentIndex + delta;
      if (view == null ||
          currentIndex == -1 ||
          targetIndex < 0 ||
          targetIndex >= view.works.length) {
        return null;
      }
      final target = view.works[targetIndex];
      return (immersive) {
        if (!mounted ||
            !identical(_viewerRoute, route) ||
            !route.isCurrent ||
            _loggingIn ||
            _isLocal ||
            !identical(_feed, view.feed) ||
            _feed.generation != view.generation ||
            _prefs.hidden(target)) {
          return;
        }
        warmup?.cancel();
        detailCancellation.cancel();
        // Replace only the viewer. The underlying list retains its controller,
        // selection, filters and scroll offset through any number of switches.
        _open(
          target,
          select: false,
          artworkContext: view,
          replace: route,
          startImmersive: immersive,
          privateBranch: privateViewer,
        );
      };
    }

    route = MaterialPageRoute<void>(
      settings: RouteSettings(arguments: work),
      builder: (context) => ArtworkViewer(
        animationSource: widget.source is UgoiraSource
            ? widget.source as UgoiraSource
            : null,
        work: work,
        onPreviewReady: warmup?.start,
        onCovered: warmup?.cancel,
        onPreviousArtwork: artworkInDirection(-1),
        onNextArtwork: artworkInDirection(1),
        startImmersive: startImmersive,
        resumePage: (details) => privateViewer
            ? 0
            : savedPage ??
                  _library.current?.later[details.id]?.page ??
                  _session.history.lastPage(details.id) ??
                  0,
        onViewed: (details, page) {
          if (!privateViewer && !detailCancellation.cancelled) {
            unawaited(_recordVisit(details, page, opened));
          }
          opened = false;
        },
        loadPages: () async {
          if (work is PixivWork) {
            try {
              final artwork = await widget.source.details(
                work,
                cancellation: detailCancellation,
              );
              privateViewer = privateViewer || artwork.work.privateWork;
              return (
                details: artwork.work,
                aspects: [for (final page in artwork.pages) page.aspect],
                dimensions: [
                  for (final page in artwork.pages)
                    Size(page.width.toDouble(), page.height.toDouble()),
                ],
                originals: [
                  for (final page in artwork.pages)
                    if (page.originalUrl.isNotEmpty)
                      _remotePicture((url: page.originalUrl, fallback: ''))
                    else
                      null,
                ],
                pictures: artwork.pages
                    .map((page) => _picture(page, 2400))
                    .toList(),
                thumbnails: artwork.pages
                    .map((page) => _picture(page, 160))
                    .toList(),
              );
            } catch (error) {
              if (mounted &&
                  !detailCancellation.cancelled &&
                  error is PixivException &&
                  error.requiresLogin) {
                _requireLogin();
              }
              rethrow;
            }
          }
          if (work is LocalImage && work.previewError != null) {
            throw PixivException(work.previewError!);
          }
          return (
            details: null,
            pictures: [_picture(work, 2400)],
            aspects: [work.aspect],
            dimensions: [Size(work.width.toDouble(), work.height.toDouble())],
            originals: [if (work is LocalImage) _picture(work, null) else null],
            thumbnails: <GalleryPicture>[],
          );
        },
        buildAction: (page, count) => _entryAction(
          work,
          pageIndex: page,
          pageCount: count,
          privateViewer: privateViewer,
        ),
        laterAction: (details, page) => privateViewer
            ? const SizedBox.shrink()
            : ListenableBuilder(
                listenable: _library,
                builder: (context, _) {
                  final saved =
                      _library.current?.later.containsKey(details.id) == true;
                  return IconButton(
                    tooltip: saved ? '移出稍后再看' : '加入稍后再看',
                    onPressed: _library.current == null || _library.unreadable
                        ? null
                        : () => _toggleLater(details, page),
                    isSelected: saved,
                    selectedIcon: const Icon(Icons.watch_later_rounded),
                    icon: const Icon(Icons.watch_later_outlined),
                  );
                },
              ),
        bookmarkAction: work is PixivWork
            ? (details) => _bookmarkControl(details)
            : null,
        showInfo: !widget.layouts.enabled(GalleryOption.hideInfo),
        status: _downloadStatus(),
        onReauthenticate: work is PixivWork ? _openLogin : null,
        onDiscover: work is PixivWork
            ? (target) => _browseRelated(target, privateBranch: privateViewer)
            : null,
      ),
    );
    final navigator = Navigator.of(context);
    _viewerRoute = route;
    final finished = replace == null
        ? navigator.push<void>(route)
        : navigator.pushReplacement<void, void>(route);
    unawaited(
      finished.whenComplete(() {
        warmup?.cancel();
        detailCancellation.cancel();
        if (!identical(_viewerRoute, route)) return;
        _viewerRoute = null;
        _resumeAccountFeedAfterNavigation();
      }),
    );
  }

  void _browseRelated(
    PixivDiscovery target, {
    String returnLabel = '返回作品',
    bool privateBranch = false,
  }) {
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
                privateBranch: privateBranch || _private,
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

  Future<void> _toggleLater(PixivWork work, int page) async {
    if (_library.current == null || work.privateWork) return;
    try {
      await _library.toggle(work, page);
    } on FileSystemException {
      _notice('无法保存稍后再看，请检查应用数据目录');
    }
  }

  Future<void> _showCenter() async {
    if (_loggingIn) return;
    final result = await showDialog<Object>(
      context: context,
      builder: (context) => PersonalCenter(
        library: _library,
        source: widget.source,
        avatar: _artistAvatar,
        cover: (work) => GalleryImage(
          picture: _picture(work, 480),
          fit: BoxFit.cover,
          decodeWidth: 120,
        ),
        hidden: _prefs.hidden,
        remove: (work) => _toggleLater(work, 0),
        onAccount: (owner) {
          if (owner == null) {
            _requireLogin();
          } else {
            _library.select(owner);
            _checkProfileOwner(owner);
          }
        },
      ),
    );
    if (!mounted) return;
    if (result is PixivFeedKind) {
      _navigatePersonal(result);
    } else if (result is SavedReading) {
      _switchSource(GallerySource.pixiv);
      _open(result.work, select: false, savedPage: result.page);
    } else if (result is CenterAction) {
      if (result == CenterAction.login) {
        await _loginFromMenu(
          switchAccount: _library.owner != null && _library.owner != "guest",
        );
      } else {
        _library.select(null);
        _session.personalVerified = false;
        _session.knownBookmarks.clear();
        _queue.account = null;
        await _checkLogin();
      }
      if (mounted) unawaited(_showCenter());
    }
  }

  Widget _accountButton({required bool compact}) {
    final enabled = !_loggingIn && !_lookingUpArtwork;
    if (_related && !compact) {
      return OutlinedButton.icon(
        onPressed: enabled && !_feed.loading ? _openLogin : null,
        icon: const Icon(Icons.person_outline_rounded),
        label: Text(_loginLabel),
      );
    }
    return MenuAnchor(
      menuChildren: [
        if (compact) ...[
          MenuItemButton(
            leadingIcon: const Icon(Icons.person_outline_rounded),
            child: Text(_loginLabel),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.drive_folder_upload_outlined),
            onPressed: _editDirectory,
            child: const Text('原图保存位置'),
          ),
          const Divider(height: 1),
        ],
        if (!_related) ...[
          MenuItemButton(
            leadingIcon: const Icon(Icons.account_circle_outlined),
            onPressed: _showCenter,
            child: const Text('个人中心'),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.auto_awesome_rounded),
            onPressed: () => _showPersonal(PixivFeedKind.recommendations),
            child: const Text('为你推荐'),
          ),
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
          MenuItemButton(
            leadingIcon: const Icon(Icons.dynamic_feed_outlined),
            onPressed: () => _showPersonal(PixivFeedKind.followUpdates),
            child: const Text('关注动态'),
          ),
          const Divider(height: 1),
          MenuItemButton(
            leadingIcon: Icon(
              _session.privateBrowsing
                  ? Icons.visibility_off
                  : Icons.visibility_outlined,
            ),
            onPressed: () {
              _session.update(
                () => _session.privateBrowsing = !_session.privateBrowsing,
              );
              _notice(
                _session.privateBrowsing
                    ? '本次运行暂停记录浏览和搜索。图片缓存、下载及 Pixiv 端记录不受影响。'
                    : '已恢复记录浏览和搜索',
              );
            },
            child: Text(_session.privateBrowsing ? '退出私密浏览' : '私密浏览'),
          ),
        ],
        MenuItemButton(
          leadingIcon: const Icon(Icons.login_rounded),
          onPressed: _feed.loading
              ? null
              : _related
              ? _openLogin
              : _loginFromMenu,
          child: const Text('在 Edge 登录'),
        ),
      ],
      builder: (context, controller, _) {
        final open = enabled ? controller.open : null;
        if (compact) {
          return IconButton(
            onPressed: open,
            tooltip: '账号与原图保存位置',
            icon: const Icon(Icons.more_horiz_rounded),
          );
        }
        return OutlinedButton.icon(
          onPressed: open,
          icon: const Icon(Icons.person_outline_rounded),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_loginLabel),
              const SizedBox(width: 4),
              const Icon(Icons.arrow_drop_down_rounded),
            ],
          ),
        );
      },
    );
  }

  Widget _rankingMenu(Widget Function(VoidCallback) button) => MenuAnchor(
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
    builder: (context, controller, child) => button(
      () => controller.isOpen ? controller.close() : controller.open(),
    ),
  );

  Future<void> _saveStyle(Future<void> write) async {
    try {
      await write;
    } on FileSystemException {
      if (mounted) _notice('无法保存界面设置');
    }
  }

  void _runtimeSettings() {
    final source = widget.source;
    if (source is! RuntimeDiagnosticsSource) return;
    showDialog<void>(
      context: context,
      builder: (_) =>
          RuntimeSettings(source: source as RuntimeDiagnosticsSource),
    );
  }

  void _networkSettings() {
    final source = widget.source;
    if (source is! NetworkSettingsSource) return;
    showDialog<void>(
      context: context,
      builder: (_) => NetworkSettings(
        source: source as NetworkSettingsSource,
        loginNotice: () => _session.loginRequired
            ? '最近已确认：Pixiv 会话需重新登录。网络检测不会改变登录状态。'
            : switch (_session.loginStatus) {
                PixivLoginStatus.signedIn => '最近已确认：Pixiv 已登录。',
                PixivLoginStatus.signedOut => '最近已确认：未登录 Pixiv。',
                _ => 'Pixiv 登录状态尚未确认。',
              },
      ),
    );
  }

  void _about() {
    final source = widget.source;
    if (source is! UpdateSource) return;
    showDialog<void>(
      context: context,
      builder: (_) => UpdateAbout(
        source: source as UpdateSource,
        layouts: widget.layouts,
        desktop: _desktop,
      ),
    );
  }

  void _settings() {
    showDialog<void>(
      context: context,
      builder: (context) => GallerySettings(
        layouts: widget.layouts,
        save: _saveStyle,
        directory: () {
          Navigator.pop(context);
          _editDirectory();
        },
        about: widget.source is UpdateSource
            ? () {
                Navigator.pop(context);
                _about();
              }
            : null,
        network: widget.source is NetworkSettingsSource
            ? () {
                Navigator.pop(context);
                _networkSettings();
              }
            : null,
        runtime: widget.source is RuntimeDiagnosticsSource
            ? () {
                Navigator.pop(context);
                _runtimeSettings();
              }
            : null,
        cache: widget.source is PreviewCacheSource
            ? () {
                final source = widget.source as PreviewCacheSource;
                Navigator.pop(context);
                showDialog<void>(
                  context: this.context,
                  builder: (_) => CacheSettings(source: source),
                );
              }
            : null,
      ),
    );
  }

  void _navigatePersonal(PixivFeedKind kind) {
    _switchSource(GallerySource.pixiv);
    if (kind == PixivFeedKind.history) {
      _showHistory();
    } else {
      _showPersonal(kind);
    }
  }

  Set<String> get _topics => <String>{
    for (final visit in _session.history.entries.take(10))
      ...visit.work.tags.take(2),
    '初音ミク',
    '风景',
    'オリジナル',
    '星空',
    '猫',
    '夏',
    '花',
    '夜景',
    '水彩',
    'ファンタジー',
  };

  Future<void> _saveSearch(Future<void> write) async {
    try {
      await write;
    } on FileSystemException {
      if (mounted) _notice('搜索偏好仅在本次运行生效，无法写入本机');
    }
  }

  Future<void> _discover() async {
    _searchFocus.unfocus();
    final word = await showDialog<String>(
      context: context,
      builder: (_) => DiscoverDialog(
        prefs: _prefs,
        source: widget.source,
        topics: _topics,
        save: () {
          _session.update(() {
            if (_prefs.hidden(_feed.selected)) {
              _feed.selected = null;
              _peek = false;
            }
          });
          unawaited(_saveSearch(_prefs.save()));
        },
      ),
    );
    if (mounted && word != null) {
      _switchSource(GallerySource.pixiv);
      _searchKeyword(word);
    }
  }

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
        if (work is PixivWork && !_private && !work.privateWork)
          PopupMenuItem(
            value: 'later',
            enabled: _library.current != null && !_library.unreadable,
            child: Text(
              _library.current?.later.containsKey(work.id) == true
                  ? '移出稍后再看'
                  : '加入稍后再看',
            ),
          ),
        if (work is PixivWork && !work.animated)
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
      case 'later':
        await _toggleLater(
          work as PixivWork,
          _session.history.lastPage(work.id) ?? 0,
        );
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
            if (_peek || _preview || _related)
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (_peek || _preview) {
                  _closePreview();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
            if (!_related)
              const SingleActivator(
                LogicalKeyboardKey.keyO,
                control: true,
              ): () =>
                  unawaited(_openFolder()),
            const SingleActivator(LogicalKeyboardKey.f5): _refresh,
          },
          child: Focus(
            autofocus: true,
            child: LayoutBuilder(
              builder: (context, bounds) {
                final narrow = bounds.maxWidth < 940;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!_related)
                      GallerySidebar(
                        compact:
                            narrow ||
                            widget.layouts.enabled(GalleryOption.collapsed),
                        onCollapse: narrow
                            ? null
                            : () => _saveStyle(
                                widget.layouts.change(GalleryOption.collapsed),
                              ),
                        kind: _feed.kind,
                        local: _isLocal,
                        busy: _loggingIn,
                        onSource: _switchSource,
                        onFeed: _navigatePersonal,
                        onDiscover: _discover,
                        onCenter: _showCenter,
                        rankingMenu: _rankingMenu,
                        onQueue: _showQueue,
                        onSettings: _settings,
                      ),
                    Expanded(
                      child: Column(
                        children: [
                          _toolbar(theme),
                          Divider(height: 1, color: palette.outlineVariant),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final pin =
                                    _preview && constraints.maxWidth >= 860;
                                return Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _gallery(
                                        theme,
                                        pin,
                                        compact: constraints.maxWidth < 560,
                                      ),
                                    ),
                                    if (pin)
                                      SizedBox(
                                        width: 300,
                                        child: _previewPane(theme),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ),
                          _downloadStatus(),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _paneBody(ThemeData theme, bool pinned) {
    final floating = !pinned && (_preview || _peek);
    return Stack(
      fit: StackFit.expand,
      children: [
        _galleryViews(),
        if (floating && (_selection != null || _preview))
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 300,
            child: Material(elevation: 12, child: _previewPane(theme)),
          ),
      ],
    );
  }

  void _closePreview() => setState(() {
    _peek = false;
    _preview = false;
  });

  Widget _searchTools({required bool compact}) {
    final active =
        (_searchFilters.type == PixivSearchType.illustrations ? 0 : 1) +
        (_searchFilters.start != null || _searchFilters.end != null ? 1 : 0) +
        (_searchFilters.exactTag ? 1 : 0) +
        (_searchFilters.oldest ? 1 : 0) +
        (_searchFilters.excludeAI ? 1 : 0) +
        (_searchFilters.safe ? 1 : 0) +
        (_searchFilters.minWidth > 0 ? 1 : 0);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: PixivSearchField(
              controller: _search,
              compact: compact,
              focus: _searchFocus,
              enabled: !_loggingIn,
              lookingUpArtwork: _lookingUpArtwork,
              online: _prefs.online,
              local: [..._prefs.history, ..._topics],
              blocked: _prefs.blocked,
              isArtworkReference: _isArtworkReference,
              fetchOnline: (word, cancellation) => widget.source.searchTags(
                word: word,
                cancellation: cancellation,
              ),
              onOnlineChanged: (value) {
                _session.update(() => _prefs.online = value);
                unawaited(_saveSearch(_prefs.save()));
              },
              onEdited: _cancelArtworkLookup,
              onSubmitted: _submitSearch,
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (compact)
          IconButton.outlined(
            tooltip: '搜索筛选',
            onPressed: _loggingIn ? null : _editSearchFilters,
            icon: Badge.count(
              count: active,
              isLabelVisible: active > 0,
              child: const Icon(Icons.tune_rounded),
            ),
          )
        else
          Tooltip(
            message: '搜索筛选',
            child: OutlinedButton.icon(
              onPressed: _loggingIn ? null : _editSearchFilters,
              icon: const Icon(Icons.tune_rounded),
              label: Text(active == 0 ? '筛选' : '筛选 · $active'),
            ),
          ),
      ],
    );
  }

  Widget _toolbar(ThemeData theme) => LayoutBuilder(
    builder: (context, bounds) {
      final compact = bounds.maxWidth < 660;
      final searching = !_related && !_isLocal;
      final stacked = searching && bounds.maxWidth < 500;
      return Padding(
        padding: compact
            ? EdgeInsets.fromLTRB(12, 8, 12, stacked ? 0 : 8)
            : const EdgeInsets.fromLTRB(20, 12, 20, 12),
        child: Flex(
          direction: stacked ? Axis.vertical : Axis.horizontal,
          crossAxisAlignment: stacked
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.center,
          children: [
            if (_related) ...[
              Image.asset('assets/pixure.png', width: 32, height: 32),
              const SizedBox(width: 10),
            ],
            Flexible(
              // Keep the same search widget when crossing the resize breakpoint.
              flex: stacked ? 0 : 1,
              child: searching
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: _searchTools(compact: compact),
                    )
                  : Text(
                      _related ? 'Pixure' : _localRoot ?? '本地图库',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _related
                          ? theme.textTheme.titleLarge
                          : theme.textTheme.bodyMedium,
                    ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_related)
                    IconButton(
                      onPressed: _showQueue,
                      tooltip: '下载队列',
                      icon: const Icon(Icons.downloading_rounded),
                    ),
                  IconButton(
                    onPressed: () => setState(() {
                      _preview = !_preview;
                      _peek = false;
                    }),
                    isSelected: _preview,
                    tooltip: _preview ? '隐藏预览' : '固定预览栏',
                    icon: const Icon(Icons.view_sidebar_outlined),
                    selectedIcon: const Icon(Icons.view_sidebar_rounded),
                  ),
                  if (!_isLocal) ...[
                    if (!compact) ...[
                      IconButton(
                        onPressed: _loggingIn ? null : _editDirectory,
                        tooltip: '原图保存位置',
                        icon: const Icon(Icons.drive_folder_upload_outlined),
                      ),
                      const SizedBox(width: 10),
                    ],
                    _accountButton(compact: compact),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _gallery(ThemeData theme, bool pinned, {required bool compact}) {
    final localRoot = _localRoot;
    final localTitle = localRoot
        ?.split(RegExp(r'[/\\]'))
        .where((segment) => segment.isNotEmpty)
        .lastOrNull;
    final title = _isLocal ? localTitle ?? '本地图库' : _feed.title;
    final entries = _entries;
    final failure = _isLocal ? null : _feed.failure;
    final visibility = _isPersonal && _feed.kind.hasPersonalVisibility
        ? SegmentedButton<PixivVisibility>(
            segments: [
              for (final scope in PixivVisibility.values)
                ButtonSegment(value: scope, label: Text(scope.label)),
            ],
            selected: {_feed.visibility},
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onSelectionChanged: _loggingIn
                ? null
                : (value) => _showPersonal(_feed.kind, value.single),
          )
        : null;
    final error = entries.isNotEmpty && failure != null
        ? Tooltip(
            message: failure.error.toString(),
            child: Text(
              failure.error.toString(),
              style: TextStyle(color: theme.colorScheme.error),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: compact
              ? const EdgeInsets.fromLTRB(12, 6, 12, 8)
              : const EdgeInsets.fromLTRB(24, 17, 24, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (_related) ...[
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: widget._returnLabel ?? '返回作品',
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (!_related) ...[
                    Icon(
                      _isLocal
                          ? Icons.folder_open_rounded
                          : _isHistory
                          ? Icons.history_rounded
                          : _feed.kind.rankingLabel != null
                          ? Icons.emoji_events_outlined
                          : _feed.kind == PixivFeedKind.search
                          ? Icons.search_rounded
                          : Icons.auto_awesome_rounded,
                      color: theme.colorScheme.primary,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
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
                  if (!_isLocal && _feed.kind != PixivFeedKind.following)
                    IconButton(
                      tooltip: '批量下载',
                      onPressed: _canDownload && entries.isNotEmpty
                          ? _batchDownload
                          : null,
                      icon: const Icon(Icons.playlist_add_check_rounded),
                    ),
                  if (_isLocal)
                    OutlinedButton.icon(
                      onPressed: _openingFolder ? null : _openFolder,
                      icon: const Icon(Icons.folder_open_outlined),
                      label: const Text('打开文件夹'),
                    )
                  else if (_isHistory)
                    TextButton(
                      onPressed: _leaveHistory,
                      child: const Text('返回浏览'),
                    )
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
                  if (!_isPersonal || _feed.kind != PixivFeedKind.following)
                    IconButton(
                      onPressed: _toggleLayout,
                      tooltip: _masonry ? '切换网格' : '切换瀑布流',
                      icon: Icon(
                        _masonry
                            ? Icons.grid_view_rounded
                            : Icons.dashboard_outlined,
                      ),
                    ),
                  if (!compact && visibility != null) ...[
                    const SizedBox(width: 8),
                    visibility,
                  ],
                  if (!compact && error != null) ...[
                    Flexible(child: error),
                    _feedRetryButton(_feed, failure!.error, failure.page),
                  ],
                  if (_isHistory)
                    IconButton(
                      tooltip: '清空最近浏览',
                      onPressed:
                          _session.history.entries.isEmpty || _clearingHistory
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
              if (_isLocal)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _localSearch,
                          enabled: localRoot != null,
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search),
                            hintText: '离线搜索文件名、路径、作品 ID、标题或作者',
                          ),
                          onChanged: (value) {
                            setState(() {
                              _localSelected = null;
                              _peek = false;
                            });
                            if (_localScroll.hasClients) _localScroll.jumpTo(0);
                          },
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _localLoading ? null : _offlineDownloads,
                        icon: const Icon(Icons.download_done),
                        label: const Text('下载图库'),
                      ),
                      if (widget.localLibrary is DuplicateSource)
                        PopupMenuButton<bool>(
                          enabled: localRoot != null && !_localLoading,
                          tooltip: '跨目录查重',
                          onSelected: (another) =>
                              _compare(localRoot!, another),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: false,
                              child: Text('当前目录及子目录'),
                            ),
                            PopupMenuItem(
                              value: true,
                              child: Text('再选择一个目录比对'),
                            ),
                          ],
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              '跨目录查重',
                              style: TextStyle(
                                color: localRoot == null || _localLoading
                                    ? theme.disabledColor
                                    : theme.colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (compact && visibility != null)
                Align(alignment: Alignment.centerRight, child: visibility),
              if (compact && error != null)
                Row(
                  children: [
                    Expanded(child: error),
                    _feedRetryButton(_feed, failure!.error, failure.page),
                  ],
                ),
              if (_isLocal &&
                  (_localLoading || _localError != null || _localNote != null))
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _localLoading
                            ? '扫描中 · 已读取 $_localScanned 张'
                            : _localError ?? _localNote!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: _localError == null
                            ? null
                            : TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                    if (_localLoading)
                      TextButton(
                        onPressed: _cancelLocalScan,
                        child: const Text('取消扫描'),
                      ),
                  ],
                ),
            ],
          ),
        ),
        if (!_isLocal && _feed.kind == PixivFeedKind.author && !_loggingIn)
          ArtistHeader(
            key: ValueKey((_profileRevision, _session.loginCheckId)),
            id: _feed.query,
            source: widget.source,
            onLogin: _openLogin,
            onExpired: () {
              if (_session.loginStatus != PixivLoginStatus.signedOut) {
                _requireLogin();
              }
            },
            avatar: _artistAvatar,
            onChanged: _publishFollowChange,
            onOwnerRead: _checkProfileOwner,
            change: _session.followChange,
          ),
        Expanded(child: _paneBody(theme, pinned)),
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
    Widget panel(GalleryFeed? feed) {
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

  List<GalleryEntry> _visibleEntries(GalleryFeed feed) => _prefs.blocked.isEmpty
      ? feed.entries
      : feed.entries.where((e) => !_prefs.hidden(e)).toList();

  Widget _galleryView(GalleryFeed? feed) {
    final entries = feed == null ? _filteredImages : _visibleEntries(feed);
    if (entries.isEmpty) {
      return Center(child: _emptyState(feed));
    }
    final controller = feed?.scroll ?? _localScroll;
    final masonry = widget.layouts.masonry(
      feed == null ? GallerySource.local : GallerySource.pixiv,
    );
    final selected = feed == null ? _localSelected : feed.selected;
    return GalleryScroll(
      key: ObjectKey(controller),
      controller: controller,
      generation: feed?.generation ?? _localRoot,
      onNearEnd: feed == null
          ? null
          : () {
              if (_isLocal ||
                  feed != _feed ||
                  !_showPersonalContent ||
                  _loggingIn ||
                  feed.loading ||
                  feed.failure != null ||
                  !feed.more ||
                  widget.layouts.enabled(GalleryOption.manualPaging) ||
                  ModalRoute.isCurrentOf(context) != true) {
                return;
              }
              unawaited(_load(feed, page: feed.page + 1));
            },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = widget.layouts.enabled(GalleryOption.compact);
          final columns = (constraints.maxWidth / (compact ? 170 : 222))
              .floor()
              .clamp(2, 9);
          final spacing = compact ? 8.0 : 13.0;
          final picks =
              feed?.kind == PixivFeedKind.recommendations &&
                  !widget.layouts.enabled(GalleryOption.hideFeature)
              ? entries
                    .whereType<PixivWork>()
                    .where((work) => work.aspect >= 1.1)
                    .take(5)
                    .toList()
              : const <PixivWork>[];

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
              if (picks.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                    child: FeaturedArt(
                      key: ValueKey(picks.first.id),
                      works: picks,
                      picture: (work) => _picture(work, 1200),
                      open: _open,
                    ),
                  ),
                ),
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
                        mainAxisSpacing: spacing,
                        crossAxisSpacing: spacing,
                        childCount: entries.length,
                        itemBuilder: card,
                      )
                    : SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: spacing,
                          crossAxisSpacing: spacing,
                        ),
                        itemCount: entries.length,
                        itemBuilder: card,
                      ),
              ),
              if (feed?.kind == PixivFeedKind.similar && !feed!.more)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: 22),
                    child: Center(child: Text('已看完相似作品')),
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

  Widget _feedRetryButton(GalleryFeed feed, Object error, int page) {
    if (error is PixivException &&
        error.code == 'runtime' &&
        widget.source is RuntimeDiagnosticsSource) {
      return Wrap(
        alignment: WrapAlignment.center,
        children: [
          TextButton(onPressed: _runtimeSettings, child: const Text('检查运行环境')),
          TextButton(
            onPressed: _loggingIn ? null : () => _retryFeed(feed),
            child: const Text('重试'),
          ),
        ],
      );
    }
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

  Widget _emptyState(GalleryFeed? feed, {bool verifyAccount = false}) {
    final local = feed == null;
    final loading = feed?.loading ?? _localLoading;
    final failure = feed?.failure;
    final error = local ? null : failure?.error.toString();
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
              : _localError == null
              ? _localQuery.isEmpty
                    ? '未找到可浏览的图片'
                    : '没有匹配的本地图片'
              : '请重试或选择其他文件夹'
        : feed.entries.isNotEmpty
        ? '当前作品均被标签屏蔽，可在「发现」中管理'
        : feed.more
        ? '这一页没有可浏览的作品'
        : feed.kind == PixivFeedKind.bookmarks
        ? '暂无${feed.visibility.label}收藏'
        : feed.kind == PixivFeedKind.following
        ? '暂无${feed.visibility.label}关注'
        : feed.kind == PixivFeedKind.recommendations
        ? '暂时没有推荐作品，请稍后刷新'
        : feed.kind == PixivFeedKind.followUpdates
        ? '暂无关注动态'
        : feed.kind == PixivFeedKind.similar
        ? '暂无可浏览的相似作品'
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

  void _checkProfileOwner(String? owner) {
    if (owner != null && _library.owner != owner && !_loggingIn) {
      _library.select(owner);
    }
    if (owner == null && _session.loginStatus == PixivLoginStatus.signedIn) {
      _requireLogin();
      return;
    }
    if (_session.personalOwner == null || owner == _session.personalOwner) {
      return;
    }
    _session.update(() {
      _session.personalVerified = false;
      _session.loginStatus = owner == null
          ? PixivLoginStatus.signedOut
          : PixivLoginStatus.signedIn;
      _session.loginCheckId++;
      _session.personalOwner = null;
    });
  }

  void _publishFollowChange(ArtistProfile profile) {
    _session.update(() => _session.followChange = profile);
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
    return GalleryTile(
      key: ValueKey(work.id),
      work: work,
      picture: _picture(work, 480),
      masonry: masonry,
      selected: selected,
      lastPage: lastPage,
      titles: !widget.layouts.enabled(GalleryOption.hideTitles),
      saved: _session.knownBookmarks[work.id] ?? false,
      onTap: () => _select(work, preview: true),
      onOpen: () => _open(work),
      onMenu: (position) => _workMenu(work, position),
      onBookmark: work is PixivWork ? () => _bookmarkPopup(work) : null,
      onDownload: work is PixivWork && !work.animated && _canDownload
          ? () => _download(work)
          : null,
    );
  }

  Widget _bookmarkControl(PixivWork work, {VoidCallback? afterChange}) =>
      BookmarkAction(
        work: work,
        source: widget.source,
        onLogin: _openLogin,
        onExpired: () {
          if (_session.loginStatus != PixivLoginStatus.signedOut) {
            _requireLogin();
          }
        },
        onRead: (value) {
          if (!_session.knownBookmarks.containsKey(work.id) ||
              _session.knownBookmarks[work.id] != (value.id != null)) {
            _session.update(
              () => _session.knownBookmarks[work.id] = value.id != null,
            );
          }
        },
        onChanged: (before, after) {
          _session.update(
            () => _session.bookmarkChange = (
              work: work,
              before: before,
              after: after,
            ),
          );
          afterChange?.call();
        },
      );

  void _bookmarkPopup(PixivWork work) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(work.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 78,
              height: 86,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: GalleryImage(
                  picture: _picture(work, 480),
                  fit: BoxFit.cover,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Flexible(
              child: _bookmarkControl(
                work,
                afterChange: () {
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                },
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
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
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 6, 0),
            child: Row(
              children: [
                Text('预览', style: theme.textTheme.titleMedium),
                const Spacer(),
                IconButton(
                  onPressed: _closePreview,
                  tooltip: '关闭预览',
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
          ),
          Expanded(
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
                : LayoutBuilder(
                    builder: (context, bounds) {
                      final compact = bounds.maxHeight < 260;
                      final openIcon = const Icon(Icons.open_in_full_rounded);
                      final openLabel = const Text('打开大图');
                      return Padding(
                        padding: compact
                            ? const EdgeInsets.fromLTRB(12, 4, 12, 8)
                            : const EdgeInsets.fromLTRB(16, 6, 16, 16),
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
                            SizedBox(height: compact ? 6 : 13),
                            Text(
                              work.title,
                              maxLines: compact ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                            if (compact) ...[
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: () => _open(work),
                                      child: openLabel,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(child: _entryAction(work)),
                                ],
                              ),
                            ] else ...[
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
                                icon: openIcon,
                                label: openLabel,
                              ),
                              const SizedBox(height: 7),
                              _entryAction(work),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
