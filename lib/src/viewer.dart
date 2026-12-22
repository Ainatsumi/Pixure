import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'manga_reader.dart';
import 'pixiv_source.dart';
import 'ugoira_player.dart';

typedef ArtworkViewContent = ({
  PixivWork? details,
  List<GalleryPicture> pictures,
  List<GalleryPicture?> originals,
  List<double> aspects,
  List<Size> dimensions,
  List<GalleryPicture> thumbnails,
});

typedef _PageViewport = ({Size bounds, Size fitted, double? nativeScale});

class ArtworkViewer extends StatefulWidget {
  const ArtworkViewer({
    required this.work,
    required this.loadPages,
    required this.buildAction,
    required this.status,
    this.animationSource,
    this.resumePage,
    this.showInfo = true,
    this.onViewed,
    this.onPreviewReady,
    this.onCovered,
    this.onPreviousArtwork,
    this.onNextArtwork,
    this.startImmersive = false,
    this.bookmarkAction,
    this.laterAction,
    this.onReauthenticate,
    this.onDiscover,
    super.key,
  });

  final GalleryEntry work;
  final UgoiraSource? animationSource;
  final Future<ArtworkViewContent> Function() loadPages;
  final Widget Function(int page, int count) buildAction;
  final Widget status;
  final int Function(PixivWork)? resumePage;
  final bool showInfo;
  final void Function(PixivWork, int)? onViewed;
  final VoidCallback? onPreviewReady, onCovered;
  final ValueChanged<bool>? onPreviousArtwork, onNextArtwork;
  final bool startImmersive;
  final Widget Function(PixivWork work)? bookmarkAction;
  final Widget Function(PixivWork work, int page)? laterAction;
  final Future<bool> Function()? onReauthenticate;
  final ValueChanged<PixivDiscovery>? onDiscover;

  @override
  State<ArtworkViewer> createState() => _ArtworkViewerState();
}

class _ArtworkViewerState extends State<ArtworkViewer> {
  static const _thumbnailExtent = 68.0;
  final _reader = GlobalKey<MangaReaderState>();
  final _zoom = TransformationController();
  final _keyboard = FocusNode(debugLabel: 'Artwork viewer');
  bool _continuous = false;
  final _animation = GlobalKey<UgoiraPlayerState>();
  bool _original = false;
  ArtworkViewContent? _content;
  late final ScrollController _thumbnails;
  late Future<ArtworkViewContent> _pages;
  var _page = 0;
  bool? _infoOverride;
  bool _immersive = false;
  bool _nativePixels = false;
  _PageViewport? _viewport;
  var _reauthenticating = false;

  void _toggleImmersive() {
    _keyboard.requestFocus();
    setState(() => _immersive = !_immersive);
    if (!_immersive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _bringThumbnailIntoView(_page);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _immersive = widget.startImmersive;
    _pages = _loadPages();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.onCovered != null && ModalRoute.isCurrentOf(context) == false) {
      widget.onCovered!();
    }
  }

  Future<ArtworkViewContent> _loadPages() async {
    final content = await widget.loadPages();
    if (mounted && content.pictures.isNotEmpty) {
      final work = content.details;
      final saved = work == null ? 0 : widget.resumePage?.call(work) ?? 0;
      _page = saved.clamp(0, content.pictures.length - 1);
      _content = content;
      _thumbnails = ScrollController(
        initialScrollOffset: _page * _thumbnailExtent,
      );
      // A partial response may temporarily lack the saved page. Display the
      // nearest available page, but only explicit navigation may replace it.
      if (work != null && _page == saved && _page < work.pageCount) {
        widget.onViewed?.call(work, _page);
      }
    }
    return content;
  }

  @override
  void dispose() {
    widget.onCovered?.call();
    _zoom.dispose();
    _keyboard.dispose();
    if (_content != null) _thumbnails.dispose();
    super.dispose();
  }

  void _resetZoom() {
    if (_nativePixels) setState(() => _nativePixels = false);
    _zoom.value = Matrix4.identity();
  }

  bool get _nativeAvailable =>
      _content?.originals.elementAtOrNull(_page) != null &&
      !(_content?.dimensions.elementAtOrNull(_page)?.isEmpty ?? true);

  Matrix4 _centerAt(_PageViewport viewport, Offset point, double scale) {
    final center = viewport.bounds.center(Offset.zero);
    return Matrix4.identity()
      ..translateByDouble(
        center.dx - point.dx * scale,
        center.dy - point.dy * scale,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, scale, 1);
  }

  void _originalPixels() {
    final viewport = _viewport;
    final scale = viewport?.nativeScale;
    if (viewport == null || scale == null) return;
    final center = viewport.bounds.center(Offset.zero);
    final point = scale <= 1 ? center : _zoom.toScene(center);
    setState(() {
      _original = true;
      _nativePixels = true;
    });
    _zoom.value = _centerAt(viewport, point, scale);
  }

  void _toggleOriginal() {
    if (_original && _nativePixels) _resetZoom();
    setState(() => _original = !_original);
  }

  void _rememberViewport(_PageViewport viewport) {
    final previous = _viewport;
    if (previous == viewport) return;
    _viewport = viewport;
    if (previous == null ||
        previous.fitted.isEmpty ||
        viewport.fitted.isEmpty) {
      return;
    }
    final before = _zoom.value;
    final priorScale = before.getMaxScaleOnAxis();
    if (!_nativePixels && priorScale == 1) return;
    final center = previous.bounds.center(Offset.zero);
    final oldPoint = _zoom.toScene(center) - center;
    final nextPoint =
        viewport.bounds.center(Offset.zero) +
        Offset(
          (oldPoint.dx / previous.fitted.width).clamp(-.5, .5) *
              viewport.fitted.width,
          (oldPoint.dy / previous.fitted.height).clamp(-.5, .5) *
              viewport.fitted.height,
        );
    final nextScale = _nativePixels
        ? viewport.nativeScale ?? priorScale
        : priorScale;
    final next = _centerAt(viewport, nextPoint, nextScale);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _viewport == viewport && identical(_zoom.value, before)) {
        _zoom.value = next;
      }
    });
  }

  void _step(int delta, int count) {
    final next = _page + delta;
    if (next >= 0 && next < count) _jump(next);
  }

  void _jump(int next) {
    if (_continuous) {
      _reader.currentState?.jump(next);
    } else if (next != _page) {
      _viewport = null;
      _resetZoom();
      _pageChanged(next, _content?.details);
    }
  }

  void _toggleReading() {
    _viewport = null;
    _resetZoom();
    setState(() {
      _continuous = !_continuous;
      _original = false;
    });
  }

  Widget _singlePage(ArtworkViewContent content) {
    final picture = _original ? content.originals[_page] : null;
    return Padding(
      padding: _immersive
          ? const EdgeInsets.all(4)
          : const EdgeInsets.fromLTRB(28, 6, 28, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final bounds = constraints.biggest;
          final pixels = content.dimensions[_page];
          final fitted = pixels.isEmpty
              ? bounds
              : applyBoxFit(BoxFit.contain, pixels, bounds).destination;
          final nativeScale = _nativeAvailable && !fitted.isEmpty
              ? pixels.width /
                    fitted.width /
                    MediaQuery.devicePixelRatioOf(context)
              : null;
          final viewport = (
            bounds: bounds,
            fitted: fitted,
            nativeScale: nativeScale,
          );
          _rememberViewport(viewport);

          // A small original may be smaller than the fitted image. Allow just
          // enough boundary area for a centered native-pixel view below 100%.
          final minimum = math.min(1.0, nativeScale ?? 1.0);
          final extra = (1 / minimum - 1) / 2;
          return InteractiveViewer(
            key: ValueKey(_page),
            transformationController: _zoom,
            minScale: minimum,
            maxScale: math.max(10.0, nativeScale ?? 1.0),
            boundaryMargin: EdgeInsets.symmetric(
              horizontal: bounds.width * extra,
              vertical: bounds.height * extra,
            ),
            onInteractionUpdate: (_) {
              if (_nativePixels &&
                  nativeScale != null &&
                  (_zoom.value.getMaxScaleOnAxis() - nativeScale).abs() >
                      .001) {
                setState(() => _nativePixels = false);
              }
            },
            child: GalleryImage(
              picture: picture ?? content.pictures[_page],
              foreground: true,
              onFrameReady: widget.onPreviewReady,
              fit: BoxFit.contain,
              showErrors: true,
            ),
          );
        },
      ),
    );
  }

  Widget _zoomControl(bool compact) => ListenableBuilder(
    listenable: _zoom,
    builder: (context, _) {
      final percent = (_zoom.value.getMaxScaleOnAxis() * 100).round();
      final label = _nativePixels
          ? '原始像素 1:1'
          : percent == 100
          ? '适应窗口'
          : '$percent%';
      if (compact) {
        return IconButton(
          onPressed: _resetZoom,
          tooltip: '适应窗口 (0) · $label',
          icon: const Icon(Icons.fit_screen_rounded),
        );
      }
      return Tooltip(
        message: '重置缩放 (0)',
        child: TextButton(onPressed: _resetZoom, child: Text(label)),
      );
    },
  );

  Widget _pageIndicator(Size pixels, int count, bool compact) => SizedBox(
    width: compact ? 80 : 130,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('${_page + 1} / $count', textAlign: TextAlign.center),
        if (!pixels.isEmpty)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '${pixels.width.toInt()} × ${pixels.height.toInt()} px',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
      ],
    ),
  );

  void _pageChanged(int page, PixivWork? work) {
    setState(() {
      _page = page;
      if (_content?.originals[page] == null) _original = false;
    });
    if (work != null) widget.onViewed?.call(work, page);
    _bringThumbnailIntoView(page);
  }

  void _bringThumbnailIntoView(int page) {
    if (_content == null || !_thumbnails.hasClients) return;
    final position = _thumbnails.position;
    final left = page * _thumbnailExtent;
    final right = left + _thumbnailExtent;
    if (left < position.pixels ||
        right > position.pixels + position.viewportDimension) {
      _thumbnails.jumpTo(
        (left - (position.viewportDimension - _thumbnailExtent) / 2).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  Widget _thumbnailStrip(List<GalleryPicture> pictures) {
    final theme = Theme.of(context);
    final behavior = ScrollConfiguration.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
      child: Center(
        child: SizedBox(
          height: 62,
          width: _thumbnailExtent * pictures.length,
          child: Scrollbar(
            controller: _thumbnails,
            child: ScrollConfiguration(
              behavior: behavior.copyWith(
                dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
              ),
              child: ListView.builder(
                controller: _thumbnails,
                scrollDirection: Axis.horizontal,
                itemExtent: _thumbnailExtent,
                itemCount: pictures.length,
                itemBuilder: (context, index) {
                  final selected = index == _page;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Semantics(
                      selected: selected,
                      child: Tooltip(
                        message: '跳到第 ${index + 1} 页',
                        child: Material(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(
                              color: selected
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.outlineVariant,
                              width: selected ? 2 : 1,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _jump(index),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: GalleryImage(
                                    picture: pictures[index],
                                    fit: BoxFit.cover,
                                    decodeWidth: 132,
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.bottomRight,
                                  child: Container(
                                    color: Colors.black54,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                    ),
                                    child: Text(
                                      '${index + 1}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _loginAndRetry() async {
    final login = widget.onReauthenticate;
    if (login == null || _reauthenticating) return;
    setState(() => _reauthenticating = true);
    final signedIn = await login();
    if (!mounted) return;
    setState(() {
      _reauthenticating = false;
      if (signedIn) _pages = _loadPages();
    });
  }

  Widget _pageError(Object error) {
    final requiresLogin =
        error is PixivException &&
        error.requiresLogin &&
        widget.onReauthenticate != null;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(error.toString(), textAlign: TextAlign.center),
          if (requiresLogin)
            TextButton(
              onPressed: _reauthenticating ? null : _loginAndRetry,
              child: Text(_reauthenticating ? '等待登录' : '重新登录'),
            )
          else
            TextButton(
              onPressed: () => setState(() => _pages = _loadPages()),
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: const Color(0xff100e14),
      body: SafeArea(
        child: FutureBuilder<ArtworkViewContent>(
          future: _pages,
          builder: (context, snapshot) {
            final pages = snapshot.data?.pictures ?? const <GalleryPicture>[];
            final details = snapshot.data?.details;
            final discover = widget.onDiscover;
            final width = MediaQuery.sizeOf(context).width;
            final wide = width >= 960;
            final compact = width < 540;
            final showInfo =
                !_immersive && (_infoOverride ?? (wide && widget.showInfo));
            final author = details?.author.isNotEmpty == true
                ? details!.author
                : widget.work.subtitle;
            return CallbackShortcuts(
              bindings: {
                if (widget.onPreviousArtwork case final previous?)
                  const SingleActivator(
                    LogicalKeyboardKey.arrowLeft,
                    alt: true,
                    includeRepeats: false,
                  ): () =>
                      previous(_immersive),
                if (widget.onNextArtwork case final next?)
                  const SingleActivator(
                    LogicalKeyboardKey.arrowRight,
                    alt: true,
                    includeRepeats: false,
                  ): () =>
                      next(_immersive),
                if (details?.animated == true)
                  const SingleActivator(LogicalKeyboardKey.space): () =>
                      _animation.currentState?.toggle(),
                if (!_continuous)
                  const SingleActivator(LogicalKeyboardKey.digit0): _resetZoom,
                if (!_continuous && _nativeAvailable)
                  const SingleActivator(LogicalKeyboardKey.digit1):
                      _originalPixels,
                if (pages.length > 1)
                  const SingleActivator(LogicalKeyboardKey.keyM):
                      _toggleReading,
                const SingleActivator(LogicalKeyboardKey.keyF):
                    _toggleImmersive,
                const SingleActivator(LogicalKeyboardKey.escape): () {
                  if (_immersive) {
                    _toggleImmersive();
                  } else {
                    Navigator.of(context).maybePop();
                  }
                },
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _step(-1, pages.length),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _step(1, pages.length),
              },
              child: Focus(
                focusNode: _keyboard,
                autofocus: true,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Column(
                      children: [
                        if (!_immersive)
                          Padding(
                            padding: compact
                                ? const EdgeInsets.fromLTRB(6, 8, 8, 6)
                                : const EdgeInsets.fromLTRB(12, 12, 22, 8),
                            child: Row(
                              children: [
                                IconButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  icon: const Icon(Icons.arrow_back_rounded),
                                  tooltip: '返回图库',
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.work.title,
                                        style: theme.textTheme.titleLarge,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (author.isNotEmpty &&
                                          (discover == null ||
                                              details?.authorId.isNotEmpty !=
                                                  true))
                                        Text(
                                          author,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                    ],
                                  ),
                                ),
                                if (!_continuous && pages.isNotEmpty)
                                  _zoomControl(compact),
                                if (!_continuous && _nativeAvailable)
                                  IconButton(
                                    tooltip: '原始像素 1:1 (1)',
                                    onPressed: _originalPixels,
                                    isSelected: _nativePixels,
                                    icon: const Icon(Icons.filter_1_outlined),
                                  ),
                                if (!_continuous &&
                                    snapshot.data?.originals.elementAtOrNull(
                                          _page,
                                        ) !=
                                        null)
                                  if (compact)
                                    IconButton(
                                      tooltip: _original ? '切回预览图' : '查看原图',
                                      onPressed: _toggleOriginal,
                                      isSelected: _original,
                                      icon: const Icon(Icons.hd_outlined),
                                      selectedIcon: const Icon(
                                        Icons.hd_rounded,
                                      ),
                                    )
                                  else
                                    Tooltip(
                                      message: _original ? '切回预览图' : '查看原图',
                                      child: TextButton.icon(
                                        onPressed: _toggleOriginal,
                                        icon: Icon(
                                          _original
                                              ? Icons.hd_rounded
                                              : Icons.hd_outlined,
                                        ),
                                        label: Text(_original ? '切回预览' : '原图'),
                                      ),
                                    ),
                                if (pages.length > 1)
                                  IconButton(
                                    tooltip: _continuous
                                        ? '单页看图 (M)'
                                        : '连续阅读 (M)',
                                    onPressed: _toggleReading,
                                    isSelected: _continuous,
                                    icon: const Icon(Icons.view_day_outlined),
                                    selectedIcon: const Icon(
                                      Icons.view_day_rounded,
                                    ),
                                  ),
                                if (details != null && discover != null)
                                  IconButton(
                                    tooltip: showInfo ? '收起作品信息' : '展开作品信息',
                                    onPressed: () => setState(
                                      () => _infoOverride = !showInfo,
                                    ),
                                    isSelected: showInfo,
                                    icon: const Icon(
                                      Icons.info_outline_rounded,
                                    ),
                                  ),
                                IconButton(
                                  tooltip: '沉浸看图 (F)',
                                  onPressed: _toggleImmersive,
                                  icon: const Icon(Icons.fullscreen_rounded),
                                ),
                                const SizedBox(width: 10),
                                if (widget.work is! PixivWork)
                                  widget.buildAction(_page, pages.length),
                              ],
                            ),
                          ),
                        if (showInfo &&
                            details != null &&
                            discover != null &&
                            !wide)
                          _ArtworkLinks(
                            work: details,
                            author: author,
                            onDiscover: discover,
                          ),
                        Expanded(
                          key: const ValueKey('artwork-viewport'),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: pages.isNotEmpty
                                    ? details != null && details.animated
                                          ? UgoiraPlayer(
                                              key: _animation,
                                              source: widget.animationSource,
                                              id: details.id,
                                              zoom: _zoom,
                                              immersive: _immersive,
                                            )
                                          : _continuous
                                          ? MangaReader(
                                              key: _reader,
                                              pages: pages,
                                              aspects:
                                                  snapshot.requireData.aspects,
                                              page: _page,
                                              onFrameReady:
                                                  widget.onPreviewReady,
                                              onChanged: (index) =>
                                                  _pageChanged(index, details),
                                            )
                                          : _singlePage(snapshot.requireData)
                                    : Center(
                                        child:
                                            snapshot.hasError &&
                                                snapshot.connectionState ==
                                                    ConnectionState.done
                                            ? _pageError(snapshot.error!)
                                            : const CircularProgressIndicator(),
                                      ),
                              ),
                              if (wide &&
                                  showInfo &&
                                  details != null &&
                                  discover != null)
                                Container(
                                  width: 276,
                                  margin: const EdgeInsets.only(
                                    right: 14,
                                    bottom: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.surfaceContainer,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(18),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '作品信息',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                                color:
                                                    theme.colorScheme.primary,
                                              ),
                                        ),
                                        const SizedBox(height: 12),
                                        SelectableText('ID  ${details.id}'),
                                        Text('共 ${pages.length} 页'),
                                        const Divider(height: 30),
                                        _ArtworkLinks(
                                          work: details,
                                          author: author,
                                          onDiscover: discover,
                                          panel: true,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (snapshot.data case final content?
                            when !_immersive && content.thumbnails.length > 1)
                          _thumbnailStrip(content.thumbnails),
                        if (!_immersive &&
                            pages.isNotEmpty &&
                            (pages.length > 1 || widget.work is PixivWork))
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (details?.animated != true) ...[
                                  IconButton(
                                    onPressed: _page > 0
                                        ? () => _step(-1, pages.length)
                                        : null,
                                    tooltip: '上一页',
                                    icon: const Icon(
                                      Icons.chevron_left_rounded,
                                    ),
                                  ),
                                  _pageIndicator(
                                    snapshot.requireData.dimensions[_page],
                                    pages.length,
                                    compact,
                                  ),
                                  IconButton(
                                    onPressed: _page < pages.length - 1
                                        ? () => _step(1, pages.length)
                                        : null,
                                    tooltip: '下一页',
                                    icon: const Icon(
                                      Icons.chevron_right_rounded,
                                    ),
                                  ),
                                ],
                                if (details != null &&
                                    widget.laterAction != null)
                                  widget.laterAction!(details, _page),
                                if (details != null &&
                                    widget.bookmarkAction != null)
                                  widget.bookmarkAction!(details),
                                if (widget.work is PixivWork &&
                                    details?.animated != true)
                                  widget.buildAction(_page, pages.length),
                              ],
                            ),
                          ),
                        if (!_immersive &&
                            pages.isNotEmpty &&
                            widget.work is! PixivWork)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(
                              '${widget.work.width} × ${widget.work.height} px'
                              '${widget.work.subtitle.isEmpty ? '' : ' · ${widget.work.subtitle}'}',
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                        if (!_immersive &&
                            (widget.onPreviousArtwork != null ||
                                widget.onNextArtwork != null))
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Tooltip(
                                message: 'Alt + ←',
                                child: TextButton.icon(
                                  onPressed: widget.onPreviousArtwork == null
                                      ? null
                                      : () => widget.onPreviousArtwork!(
                                          _immersive,
                                        ),
                                  icon: const Icon(Icons.skip_previous_rounded),
                                  label: const Text('上一部作品'),
                                ),
                              ),
                              Tooltip(
                                message: 'Alt + →',
                                child: TextButton.icon(
                                  onPressed: widget.onNextArtwork == null
                                      ? null
                                      : () => widget.onNextArtwork!(_immersive),
                                  icon: const Icon(Icons.skip_next_rounded),
                                  label: const Text('下一部作品'),
                                ),
                              ),
                            ],
                          ),
                        if (!_immersive) widget.status,
                      ],
                    ),
                    if (_immersive)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: IconButton.filledTonal(
                          tooltip: '退出沉浸 (F / Esc)',
                          onPressed: _toggleImmersive,
                          icon: const Icon(Icons.fullscreen_exit_rounded),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ArtworkLinks extends StatelessWidget {
  const _ArtworkLinks({
    required this.work,
    required this.author,
    required this.onDiscover,
    this.panel = false,
  });

  final PixivWork work;
  final bool panel;
  final String author;
  final ValueChanged<PixivDiscovery> onDiscover;

  @override
  Widget build(BuildContext context) {
    final authorLabel = author.isEmpty ? work.authorId : author;
    return Padding(
      padding: panel
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(52, 0, 22, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: panel ? double.infinity : 100),
          child: SingleChildScrollView(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (work.authorId.isNotEmpty)
                  _chip(
                    label: authorLabel,
                    kind: PixivFeedKind.author,
                    query: work.authorId,
                    title: '作者 · $authorLabel',
                    icon: const Icon(Icons.person_outline_rounded, size: 16),
                  ),
                _chip(
                  label: '相似作品',
                  kind: PixivFeedKind.similar,
                  query: work.id,
                  title: '相似作品 · ${work.title}',
                  icon: const Icon(
                    Icons.auto_awesome_mosaic_outlined,
                    size: 16,
                  ),
                ),
                for (final tag in work.tags)
                  _chip(
                    label: '#$tag',
                    kind: PixivFeedKind.tag,
                    query: tag,
                    title: '标签 · $tag',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip({
    required String label,
    required PixivFeedKind kind,
    required String query,
    required String title,
    Widget? icon,
  }) => Tooltip(
    message: title,
    child: ActionChip(
      avatar: icon,
      label: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: panel ? 164 : 205),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      onPressed: () => onDiscover((kind: kind, query: query, title: title)),
    ),
  );
}
