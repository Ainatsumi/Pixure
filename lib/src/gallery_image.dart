import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'operation_cancellation.dart';
import 'loading_performance.dart';
import 'pixiv_source.dart';

class GalleryImage extends StatefulWidget {
  const GalleryImage({
    required this.picture,
    required this.fit,
    this.decodeWidth,
    this.showErrors = false,
    this.foreground = false,
    this.onFrameReady,
    super.key,
  });

  final GalleryPicture picture;
  final BoxFit fit;
  final int? decodeWidth;
  final bool showErrors;
  final bool foreground;
  final VoidCallback? onFrameReady;

  @override
  State<GalleryImage> createState() => _GalleryImageState();
}

class _GalleryImageState extends State<GalleryImage> {
  late OperationCancellation _request;
  late Stopwatch _elapsed;
  late Future<String> _path;
  bool _retried = false;
  bool _settled = false;

  void _begin({bool refresh = false}) {
    final picture = widget.picture;
    final previous = refresh ? _path : null;
    final width = widget.decodeWidth;
    final foreground = widget.foreground;
    _settled = false;
    final request = _request = OperationCancellation();
    _elapsed = Stopwatch()..start();
    _path =
        () async {
          if (previous == null || picture.refresh == null) {
            return picture.load(request, foreground);
          }
          String path;
          try {
            path = await previous;
          } catch (_) {
            return picture.load(request, foreground);
          }
          final file = FileImage(File(path));
          await ResizeImage.resizeIfNeeded(width, null, file).evict();
          if (width != null) await file.evict();
          return picture.refresh!(request, foreground);
        }().whenComplete(() {
          if (identical(_request, request)) _settled = true;
        });
  }

  void _reload() {
    _request.cancel();
    setState(() => _begin(refresh: true));
  }

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void didUpdateWidget(GalleryImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.picture.key != widget.picture.key) {
      _request.cancel();
      _retried = false;
      _begin();
    } else if (widget.foreground && !oldWidget.foreground && !_settled) {
      // Join the same download at foreground priority before the old listener detaches.
      final oldRequest = _request;
      _begin();
      oldRequest.cancel();
    }
  }

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).colorScheme;
    return FutureBuilder<String>(
      future: _path,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            snapshot.hasData) {
          return Image.file(
            File(snapshot.requireData),
            key: ObjectKey(_path),
            width: double.infinity,
            height: double.infinity,
            fit: widget.fit,
            cacheWidth: widget.decodeWidth,
            frameBuilder: (context, child, frame, synchronous) {
              if (frame != null && _elapsed.isRunning) {
                _elapsed.stop();
                final latency = _elapsed.elapsed;
                final request = _request;
                if (widget.foreground) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted &&
                        widget.foreground &&
                        identical(_request, request)) {
                      LoadingPerformance.current.largeImage(latency);
                      widget.onFrameReady?.call();
                    }
                  });
                }
              }
              return child;
            },
            errorBuilder: (context, error, _) {
              if (!_retried && widget.picture.refresh != null) {
                _retried = true;
                final failed = _path;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && identical(failed, _path)) _reload();
                });
                return const SizedBox.shrink();
              }
              return _fallback(palette, error);
            },
          );
        }
        if (snapshot.hasError) return _fallback(palette, snapshot.error);
        return ColoredBox(
          color: palette.surfaceContainerHigh,
          child: const Center(child: Icon(Icons.image_outlined, size: 24)),
        );
      },
    );
  }

  Widget _fallback(ColorScheme palette, Object? error) {
    return ColoredBox(
      color: palette.surfaceContainerHigh,
      child: Center(
        child: widget.showErrors
            ? Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      error is PixivException ? error.message : '图片无法显示',
                      textAlign: TextAlign.center,
                    ),
                    TextButton(onPressed: _reload, child: const Text('重试')),
                  ],
                ),
              )
            : IconButton(
                tooltip: '重新加载图片',
                onPressed: _reload,
                icon: const Icon(Icons.refresh_rounded),
              ),
      ),
    );
  }
}
