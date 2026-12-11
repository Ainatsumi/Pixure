import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'pixiv_source.dart';

class ArtworkViewer extends StatefulWidget {
  const ArtworkViewer({
    required this.work,
    required this.loadPages,
    required this.action,
    this.downloadProgress,
    this.onReauthenticate,
    super.key,
  });

  final GalleryEntry work;
  final Future<List<GalleryPicture>> Function() loadPages;
  final Widget action;
  final ValueListenable<String?>? downloadProgress;
  final Future<bool> Function()? onReauthenticate;

  @override
  State<ArtworkViewer> createState() => _ArtworkViewerState();
}

class _ArtworkViewerState extends State<ArtworkViewer> {
  final _controller = PageController();
  late Future<List<GalleryPicture>> _pages;
  var _page = 0;
  var _reauthenticating = false;

  @override
  void initState() {
    super.initState();
    _pages = widget.loadPages();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _step(int delta, int count) {
    final next = _page + delta;
    if (_controller.hasClients && next >= 0 && next < count) {
      _controller.jumpToPage(next);
    }
  }

  Future<void> _loginAndRetry() async {
    final login = widget.onReauthenticate;
    if (login == null || _reauthenticating) return;
    setState(() => _reauthenticating = true);
    final signedIn = await login();
    if (!mounted) return;
    setState(() {
      _reauthenticating = false;
      if (signedIn) _pages = widget.loadPages();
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
              onPressed: () => setState(() => _pages = widget.loadPages()),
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
        child: FutureBuilder<List<GalleryPicture>>(
          future: _pages,
          builder: (context, snapshot) {
            final pages = snapshot.data ?? const <GalleryPicture>[];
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
                                if (widget.work.subtitle.isNotEmpty)
                                  Text(widget.work.subtitle),
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                          widget.action,
                        ],
                      ),
                    ),
                    Expanded(
                      child: pages.isNotEmpty
                          ? PageView.builder(
                              controller: _controller,
                              physics: const NeverScrollableScrollPhysics(),
                              onPageChanged: (page) =>
                                  setState(() => _page = page),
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
                    if (pages.isNotEmpty &&
                        (pages.length > 1 || widget.downloadProgress != null))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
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
                          ],
                        ),
                      ),
                    if (widget.downloadProgress case final progressNotifier?)
                      ValueListenableBuilder<String?>(
                        valueListenable: progressNotifier,
                        builder: (context, progress, _) => progress == null
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Text(progress),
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
