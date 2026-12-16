import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'pixiv_source.dart';

class GalleryImage extends StatefulWidget {
  const GalleryImage({
    required this.picture,
    required this.fit,
    this.decodeWidth,
    this.showErrors = false,
    super.key,
  });

  final GalleryPicture picture;
  final BoxFit fit;
  final int? decodeWidth;
  final bool showErrors;

  @override
  State<GalleryImage> createState() => _GalleryImageState();
}

class _GalleryImageState extends State<GalleryImage> {
  late Future<String> _path;
  bool _retried = false;

  void _reload() {
    final picture = widget.picture;
    final width = widget.decodeWidth;
    final old = _path;
    setState(() {
      _path = () async {
        if (picture.refresh == null) return picture.load();
        String path;
        try {
          path = await old;
        } catch (_) {
          return picture.load();
        }
        final file = FileImage(File(path));
        await ResizeImage.resizeIfNeeded(width, null, file).evict();
        if (width != null) await file.evict();
        return picture.refresh!();
      }();
    });
  }

  @override
  void initState() {
    super.initState();
    _path = widget.picture.load();
  }

  @override
  void didUpdateWidget(GalleryImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.picture.key != widget.picture.key) {
      _retried = false;
      _path = widget.picture.load();
    }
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
