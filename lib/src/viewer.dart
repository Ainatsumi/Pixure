import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'pixiv_source.dart';

typedef ArtworkViewContent = ({
  PixivWork? details,
  List<GalleryPicture> pictures,
  List<GalleryPicture> thumbnails,
});

class ArtworkViewer extends StatefulWidget {
  const ArtworkViewer({
    required this.work,
    required this.loadPages,
    required this.buildAction,
    required this.status,
    this.initialPage = 0,
    this.showInfo = true,
    this.onViewed,
    this.bookmarkAction,
    this.onReauthenticate,
    this.onDiscover,
    super.key,
  });

  final GalleryEntry work;
  final Future<ArtworkViewContent> Function() loadPages;
  final Widget Function(int page, int count) buildAction;
  final Widget status;
  final int initialPage;
  final bool showInfo;
  final void Function(PixivWork, int)? onViewed;
  final Widget Function(PixivWork work)? bookmarkAction;
  final Future<bool> Function()? onReauthenticate;
  final ValueChanged<PixivDiscovery>? onDiscover;

  @override
  State<ArtworkViewer> createState() => _ArtworkViewerState();
}

class _ArtworkViewerState extends State<ArtworkViewer> {
  static const _thumbnailExtent = 68.0;
  PageController? _controller;
  late final ScrollController _thumbnails;
  late Future<ArtworkViewContent> _pages;
  var _page = 0;
  late bool _info = widget.showInfo;
  var _reauthenticating = false;

  @override
  void initState() {
    super.initState();
    _pages = _loadPages();
  }

  Future<ArtworkViewContent> _loadPages() async {
    final content = await widget.loadPages();
    if (mounted && content.pictures.isNotEmpty) {
      _page = widget.initialPage.clamp(0, content.pictures.length - 1);
      _controller = PageController(initialPage: _page);
      _thumbnails = ScrollController(
        initialScrollOffset: _page * _thumbnailExtent,
      );
      if (content.details case final PixivWork work) {
        widget.onViewed?.call(work, _page);
      }
    }
    return content;
  }

  @override
  void dispose() {
    if (_controller case final controller?) {
      controller.dispose();
      _thumbnails.dispose();
    }
    super.dispose();
  }

  void _step(int delta, int count) {
    final next = _page + delta;
    final controller = _controller;
    if (controller != null &&
        controller.hasClients &&
        next >= 0 &&
        next < count) {
      controller.jumpToPage(next);
    }
  }

  void _pageChanged(int page, PixivWork? work) {
    setState(() => _page = page);
    if (work != null) widget.onViewed?.call(work, page);
    if (!_thumbnails.hasClients) return;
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
                            onTap: () => _controller!.jumpToPage(index),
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
            final wide = MediaQuery.sizeOf(context).width >= 960;
            final author = details?.author.isNotEmpty == true
                ? details!.author
                : widget.work.subtitle;
            return CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    Navigator.of(context).maybePop(),
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _step(-1, pages.length),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _step(1, pages.length),
              },
              child: Focus(
                autofocus: true,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 22, 8),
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
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.work.title,
                                  style: theme.textTheme.titleLarge,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (author.isNotEmpty &&
                                    (discover == null ||
                                        details?.authorId.isNotEmpty != true))
                                  Text(
                                    author,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                          if (details != null && discover != null)
                            IconButton(
                              tooltip: _info ? '收起作品信息' : '展开作品信息',
                              onPressed: () => setState(() => _info = !_info),
                              isSelected: _info,
                              icon: const Icon(Icons.info_outline_rounded),
                            ),
                          const SizedBox(width: 10),
                          if (widget.work is! PixivWork)
                            widget.buildAction(_page, pages.length),
                        ],
                      ),
                    ),
                    if (_info && details != null && discover != null && !wide)
                      _ArtworkLinks(
                        work: details,
                        author: author,
                        onDiscover: discover,
                      ),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: pages.isNotEmpty
                                ? PageView.builder(
                                    controller: _controller,
                                    physics:
                                        const NeverScrollableScrollPhysics(),
                                    onPageChanged: (page) =>
                                        _pageChanged(page, details),
                                    itemCount: pages.length,
                                    itemBuilder: (context, index) => Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        28,
                                        6,
                                        28,
                                        6,
                                      ),
                                      child: ClipRect(
                                        child: InteractiveViewer(
                                          minScale: 1,
                                          maxScale: 6,
                                          child: GalleryImage(
                                            picture: pages[index],
                                            fit: BoxFit.contain,
                                            showErrors: true,
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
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
                              _info &&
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
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '作品信息',
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            color: theme.colorScheme.primary,
                                          ),
                                    ),
                                    const SizedBox(height: 12),
                                    SelectableText('ID  ${details.id}'),
                                    if (details.width > 0 && details.height > 0)
                                      Text(
                                        '${details.width} × ${details.height}   ·   ${pages.length} 页',
                                      ),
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
                        when content.thumbnails.length > 1)
                      _thumbnailStrip(content.thumbnails),
                    if (pages.isNotEmpty &&
                        (pages.length > 1 || widget.work is PixivWork))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                        child: Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            IconButton(
                              onPressed: _page > 0
                                  ? () => _step(-1, pages.length)
                                  : null,
                              tooltip: '上一页',
                              icon: const Icon(Icons.chevron_left_rounded),
                            ),
                            SizedBox(
                              width: 105,
                              child: Text(
                                '${_page + 1} / ${pages.length}',
                                textAlign: TextAlign.center,
                              ),
                            ),
                            IconButton(
                              onPressed: _page < pages.length - 1
                                  ? () => _step(1, pages.length)
                                  : null,
                              tooltip: '下一页',
                              icon: const Icon(Icons.chevron_right_rounded),
                            ),
                            if (details != null &&
                                widget.bookmarkAction != null)
                              widget.bookmarkAction!(details),
                            if (widget.work is PixivWork)
                              widget.buildAction(_page, pages.length),
                          ],
                        ),
                      ),
                    widget.status,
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
