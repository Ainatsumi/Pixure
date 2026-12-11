import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'gallery_layouts.dart';
import 'local_library.dart';
import 'pixiv_source.dart';
import 'viewer.dart';

class GalleryHome extends StatefulWidget {
  const GalleryHome({
    required this.source,
    required this.localLibrary,
    required this.layouts,
    super.key,
  });

  final PixivSource source;
  final LocalLibrary localLibrary;
  final GalleryLayouts layouts;

  @override
  State<GalleryHome> createState() => _GalleryHomeState();
}

class _GalleryHomeState extends State<GalleryHome> {
  static const _desktop = MethodChannel('pixure/desktop');
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  final _localScroll = ScrollController();
  final _progress = ValueNotifier<String?>(null);
  List<PixivWork> _works = [];
  PixivWork? _selected;
  String? _error;
  String? _directory;
  var _query = '';
  var _page = 0;
  var _requestId = 0;
  var _loading = false;
  var _login = false;
  PixivLoginStatus? _loginStatus;
  var _loginCheckId = 0;
  var _loginRequired = false;
  var _loadRequiresLogin = false;
  var _more = false;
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

  bool get _busy => _login || _progress.value != null;
  String get _loginLabel {
    if (_login) return '等待登录';
    if (_loginRequired && _loginStatus != PixivLoginStatus.unknown) {
      return '重新登录 Pixiv';
    }
    return switch (_loginStatus) {
      PixivLoginStatus.signedIn => '已登录 Pixiv',
      PixivLoginStatus.signedOut => '登录 Pixiv',
      PixivLoginStatus.unknown => '登录状态未知',
      null => '验证登录中…',
    };
  }

  bool get _isLocal => _source == GallerySource.local;
  bool get _masonry => widget.layouts.masonry(_source);
  List<GalleryEntry> get _entries => _isLocal ? _localImages : _works;
  GalleryEntry? get _selection => _isLocal ? _localSelected : _selected;

  @override
  void initState() {
    super.initState();
    unawaited(_load(''));
    unawaited(_checkLogin());
  }

  @override
  void dispose() {
    widget.source.close();
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    _localScroll.dispose();
    _progress.dispose();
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
    setState(() => _source = GallerySource.local);
    await _scanFolder(folder);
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
    if (!_isLocal) {
      unawaited(_load(_query));
    } else if (_localRoot case final String folder when !_localLoading) {
      unawaited(_scanFolder(folder));
    }
  }

  Future<void> _toggleLayout() async {
    try {
      final saving = widget.layouts.toggle(_source);
      setState(() {});
      await saving;
    } on FileSystemException {
      _notice('无法保存图库布局');
    }
  }

  Future<void> _load(String query, {bool append = false}) async {
    if (_busy || (append && (_loading || !_more))) return;
    final request = ++_requestId;
    final page = append ? _page + 1 : 1;
    setState(() {
      _loading = true;
      _error = null;
      _loadRequiresLogin = false;
      if (!append) {
        _query = query.trim();
        _page = 0;
        _more = false;
        _works = [];
        _selected = null;
      }
    });
    if (!append && _scroll.hasClients) _scroll.jumpTo(0);
    try {
      final batch = await widget.source.works(_query, page);
      if (!mounted || request != _requestId) return;
      final unique = <String, PixivWork>{
        if (append)
          for (final work in _works) work.id: work,
        for (final work in batch.works) work.id: work,
      };
      setState(() {
        _works = unique.values.toList();
        _more = batch.more;
        _page = page;
      });
    } catch (error) {
      if (mounted && request == _requestId) {
        final requiresLogin = error is PixivException && error.requiresLogin;
        if (requiresLogin) _requireLogin();
        setState(() {
          _error = error.toString();
          _loadRequiresLogin = requiresLogin;
        });
      }
    } finally {
      if (mounted && request == _requestId) setState(() => _loading = false);
    }
  }

  void _ranking() {
    _search.clear();
    unawaited(_load(''));
  }

  void _notice(String text, {String? folder, SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: folder == null
              ? action
              : SnackBarAction(
                  label: '打开文件夹',
                  onPressed: () => unawaited(_reveal(folder)),
                ),
        ),
      );
  }

  Future<void> _reveal(String folder) async {
    try {
      await Process.start('explorer.exe', [folder]);
    } catch (_) {
      _notice('无法打开文件夹：$folder');
    }
  }

  Future<void> _checkLogin() async {
    final request = ++_loginCheckId;
    var status = PixivLoginStatus.unknown;
    try {
      status = await widget.source.loginStatus();
    } catch (_) {
      // A failed check leaves the status unknown.
    }
    if (mounted && request == _loginCheckId) {
      setState(() => _loginStatus = status);
    }
  }

  void _requireLogin() {
    _loginCheckId++;
    setState(() {
      _loginRequired = true;
      _loginStatus = PixivLoginStatus.signedOut;
    });
  }

  Future<bool> _openLogin() async {
    if (_busy) return false;
    _loginCheckId++;
    setState(() => _login = true);
    _notice('请在 Edge 登录 Pixiv。登录成功后会自动返回，关窗可取消。');
    try {
      final status = await widget.source.login();
      if (!mounted) return false;
      setState(() {
        _loginStatus = status;
        if (status == PixivLoginStatus.signedIn) _loginRequired = false;
      });
      _notice(switch (status) {
        PixivLoginStatus.signedIn => 'Pixiv 登录已验证',
        PixivLoginStatus.signedOut => '已取消 Pixiv 登录',
        PixivLoginStatus.unknown => '暂时无法验证 Pixiv 登录状态',
      });
      if (status == PixivLoginStatus.signedIn) unawaited(_activateWindow());
      return status == PixivLoginStatus.signedIn;
    } catch (error) {
      if (mounted) {
        setState(() => _loginStatus = PixivLoginStatus.unknown);
        _notice(error.toString());
      }
      return false;
    } finally {
      if (mounted) setState(() => _login = false);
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

  Future<void> _download(PixivWork work) async {
    if (_busy) return;
    setState(() => _progress.value = '正在准备原图…');
    try {
      final location = await widget.source.download(
        work,
        directory: _directory,
        onProgress: (value) {
          if (mounted) _progress.value = value;
        },
      );
      _notice('原图已保存到 $location', folder: location);
    } catch (error) {
      if (mounted && error is PixivException && error.requiresLogin) {
        _requireLogin();
        _notice(
          'Pixiv 要求登录。重新登录后可在当前作品重试下载。',
          action: SnackBarAction(
            label: '重新登录',
            onPressed: () => _recoverDownload(work),
          ),
        );
      } else {
        _notice(error.toString());
      }
    } finally {
      if (mounted) setState(() => _progress.value = null);
    }
  }

  Future<void> _recoverDownload(PixivWork work) async {
    if (!await _openLogin() || !mounted) return;
    final route = _viewerRoute;
    final showing = route?.settings.arguments;
    if (route?.isCurrent == true &&
        showing is PixivWork &&
        showing.id == work.id) {
      return;
    }
    if (_isLocal) setState(() => _source = GallerySource.pixiv);
    _open(work);
  }

  Future<void> _editDirectory() async {
    try {
      final defaultPath = await widget.source.downloadRoot();
      if (!mounted) return;
      final chosen = await showDialog<String>(
        context: context,
        builder: (context) =>
            _DownloadFolderDialog(path: _directory ?? defaultPath),
      );
      if (mounted && chosen != null) setState(() => _directory = chosen);
    } catch (error) {
      _notice(error.toString());
    }
  }

  void _select(GalleryEntry entry) {
    setState(() {
      if (entry is LocalImage) {
        _localSelected = entry;
      } else if (entry is PixivWork) {
        _selected = entry;
      }
    });
  }

  GalleryPicture _picture(GalleryEntry entry, int maxEdge) {
    return switch (entry) {
      LocalImage() => (
        key: (entry.path, entry.revision, maxEdge),
        load: () => widget.localLibrary.localPreview(entry, maxEdge),
      ),
      PixivWork() => (
        key: entry.cover,
        load: () => widget.source.image(entry.cover),
      ),
      _ => throw ArgumentError.value(entry),
    };
  }

  Widget _entryAction(GalleryEntry entry) {
    if (entry is LocalImage) {
      return FilledButton.icon(
        onPressed: () => _copyEntry(entry),
        icon: const Icon(Icons.content_copy_rounded),
        label: const Text('复制路径'),
      );
    }
    final work = entry as PixivWork;
    return ValueListenableBuilder<String?>(
      valueListenable: _progress,
      builder: (context, progress, _) => FilledButton.icon(
        onPressed: progress == null && !_login ? () => _download(work) : null,
        icon: const Icon(Icons.download_rounded),
        label: const Text('下载原图'),
      ),
    );
  }

  void _open(GalleryEntry work) {
    _select(work);
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(arguments: work),
      builder: (context) => ArtworkViewer(
        work: work,
        loadPages: () async {
          if (work is PixivWork) {
            try {
              final pages = await widget.source.pages(work);
              return pages.map((page) => _picture(page, 2400)).toList();
            } catch (error) {
              if (mounted && error is PixivException && error.requiresLogin) {
                _requireLogin();
              }
              rethrow;
            }
          }
          return [_picture(work, 2400)];
        },
        action: _entryAction(work),
        downloadProgress: work is PixivWork ? _progress : null,
        onReauthenticate: work is PixivWork ? _openLogin : null,
      ),
    );
    _viewerRoute = route;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (identical(_viewerRoute, route)) _viewerRoute = null;
      }),
    );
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
        if (work is PixivWork)
          PopupMenuItem(
            value: 'download',
            enabled: !_busy,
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
            if (!_isLocal)
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _searchFocus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.keyO, control: true): () =>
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
            const SizedBox(width: 16),
            SegmentedButton<GallerySource>(
              segments: const [
                ButtonSegment(value: GallerySource.pixiv, label: Text('Pixiv')),
                ButtonSegment(value: GallerySource.local, label: Text('本地图库')),
              ],
              selected: {_source},
              showSelectedIcon: false,
              onSelectionChanged: (value) =>
                  setState(() => _source = value.single),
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
                          enabled: !_busy,
                          onSubmitted: (query) => unawaited(_load(query)),
                          decoration: const InputDecoration(
                            hintText: '搜索 Pixiv 作品',
                            prefixIcon: Icon(Icons.search_rounded),
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 12),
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
              IconButton(
                onPressed: _busy ? null : _editDirectory,
                tooltip: '原图保存位置',
                icon: const Icon(Icons.settings_outlined),
              ),
              const SizedBox(width: 9),
              OutlinedButton.icon(
                onPressed: _busy || _loading ? null : _openLogin,
                icon: const Icon(Icons.person_outline_rounded),
                label: Text(_loginLabel),
              ),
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
    final title = _isLocal
        ? localTitle ?? '本地图库'
        : _query.isEmpty
        ? 'Pixiv 日榜'
        : '搜索 · $_query';
    final controller = _isLocal ? _localScroll : _scroll;
    final entries = _entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 17, 24, 12),
          child: Row(
            children: [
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
              else if (_query.isNotEmpty)
                TextButton(
                  onPressed: _busy ? null : _ranking,
                  child: const Text('返回日榜'),
                ),
              IconButton(
                tooltip: '刷新',
                onPressed:
                    (_isLocal
                        ? _localLoading || localRoot == null
                        : _busy || _loading)
                    ? null
                    : _refresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(child: _emptyState())
              : Scrollbar(
                  key: ValueKey(_source),
                  controller: controller,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final columns = (constraints.maxWidth / 218)
                          .floor()
                          .clamp(2, 8);
                      return CustomScrollView(
                        key: PageStorageKey((
                          _source,
                          _isLocal ? _localRoot : _query,
                        )),
                        controller: controller,
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(24, 2, 24, 18),
                            sliver: _masonry
                                ? SliverMasonryGrid.count(
                                    crossAxisCount: columns,
                                    mainAxisSpacing: 14,
                                    crossAxisSpacing: 14,
                                    childCount: entries.length,
                                    itemBuilder: _card,
                                  )
                                : SliverGrid.builder(
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: columns,
                                          mainAxisSpacing: 14,
                                          crossAxisSpacing: 14,
                                        ),
                                    itemCount: entries.length,
                                    itemBuilder: _card,
                                  ),
                          ),
                          if (!_isLocal && _more)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 22),
                                child: Center(
                                  child: OutlinedButton(
                                    onPressed: _loading || _busy
                                        ? null
                                        : () => _load(_query, append: true),
                                    child: Text(
                                      _loading
                                          ? '加载中…'
                                          : _error == null
                                          ? '加载更多'
                                          : '重试加载更多',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
        ),
        if (!_isLocal &&
            (_login ||
                _progress.value != null ||
                (_error != null && _works.isNotEmpty)))
          ValueListenableBuilder<String?>(
            valueListenable: _progress,
            builder: (context, progress, _) => Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 10),
              child: Text(
                progress ?? (_login ? '等待 Edge 完成登录' : _error ?? ''),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
      ],
    );
  }

  Widget _emptyState() {
    final loading = _isLocal ? _localLoading : _loading;
    final error = _isLocal ? _localError : _error;
    final requiresLogin =
        !_isLocal &&
        _loadRequiresLogin &&
        _loginStatus != PixivLoginStatus.signedIn;
    if (loading) return const CircularProgressIndicator();
    final message = _isLocal
        ? _localRoot == null
              ? '打开文件夹以浏览本地图片'
              : '未找到可浏览的图片'
        : '没有找到作品';
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            error == null
                ? _isLocal
                      ? Icons.folder_open_outlined
                      : Icons.collections_outlined
                : Icons.error_outline_rounded,
            size: 36,
          ),
          const SizedBox(height: 12),
          Text(error ?? message, textAlign: TextAlign.center),
          if (error != null)
            TextButton(
              onPressed: !_isLocal && _busy
                  ? null
                  : requiresLogin
                  ? () async {
                      if (await _openLogin() && mounted) _refresh();
                    }
                  : _refresh,
              child: Text(requiresLogin ? '重新登录' : '重试'),
            ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, int index) {
    final work = _entries[index];
    final selected = _selection?.id == work.id;
    final palette = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: selected
          ? BorderSide(width: 2, color: palette.primary)
          : BorderSide.none,
    );
    return AspectRatio(
      key: ValueKey(work.id),
      aspectRatio: _masonry ? work.aspect.clamp(0.55, 2.4) : 1,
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
                    '${work.pageCount} 页',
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
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border(
          left: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: work == null
          ? Center(child: Text(_isLocal ? '选择图片后预览' : '选择作品后预览'))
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
