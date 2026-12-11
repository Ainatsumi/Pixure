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

  @override
  void initState() {
    super.initState();
    _path = widget.picture.load();
  }

  @override
  void didUpdateWidget(GalleryImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.picture.key != widget.picture.key) {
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
            width: double.infinity,
            height: double.infinity,
            fit: widget.fit,
            cacheWidth: widget.decodeWidth,
            errorBuilder: (context, error, _) => _fallback(palette, error),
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
                    TextButton(
                      onPressed: () =>
                          setState(() => _path = widget.picture.load()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              )
            : const Icon(Icons.broken_image_outlined, size: 24),
      ),
    );
  }
}
