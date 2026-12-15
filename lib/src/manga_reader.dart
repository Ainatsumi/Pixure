import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';

/// Uses page metadata so that decoding an image never moves the next page.
class MangaReader extends StatefulWidget {
  const MangaReader({
    super.key,
    required this.pages,
    required this.aspects,
    required this.page,
    required this.onChanged,
  });

  final List<GalleryPicture> pages;
  final List<double> aspects;
  final int page;
  final ValueChanged<int> onChanged;

  @override
  State<MangaReader> createState() => MangaReaderState();
}

class MangaReaderState extends State<MangaReader> {
  late List<double> starts;
  ScrollController? controller;
  double width = 0;
  int? pending;

  void jump(int page) {
    final scroll = controller;
    if (scroll == null || !scroll.hasClients) return;
    scroll.jumpTo(starts[page]);
    if (page != widget.page) widget.onChanged(page);
  }

  void _update() {
    final scroll = controller!;
    final offset = scroll.offset + 0.5;
    var low = 0;
    var high = starts.length - 1;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (starts[mid] <= offset) {
        low = mid;
      } else {
        high = mid;
      }
    }
    if (pending != null) {
      pending = low;
      return;
    }
    if (widget.page == low) return;
    pending = low;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final page = pending;
      pending = null;
      if (mounted && page != null && widget.page != page) {
        widget.onChanged(page);
      }
    });
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final nextWidth = math.min(1040.0, math.max(1.0, bounds.maxWidth - 32));
        if (width != nextWidth) {
          final old = controller;
          final fraction = old != null && old.hasClients
              ? ((old.offset - starts[widget.page]) /
                        (starts[widget.page + 1] - starts[widget.page]))
                    .clamp(0.0, 1.0)
              : 0.0;
          width = nextWidth;
          starts = [0];
          for (final aspect in widget.aspects) {
            starts.add(starts.last + width / aspect + 8);
          }
          final top = starts[widget.page];
          controller = ScrollController(
            initialScrollOffset:
                top + (starts[widget.page + 1] - top) * fraction,
            keepScrollOffset: false,
          )..addListener(_update);
          if (old != null) {
            old.removeListener(_update);
            WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
          }
        }
        final bottom = math.max(
          0.0,
          bounds.maxHeight - (starts.last - starts[starts.length - 2]),
        );
        final behavior = ScrollConfiguration.of(context);
        return ScrollConfiguration(
          behavior: behavior.copyWith(
            dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
          ),
          child: ListView.builder(
            key: ObjectKey(controller),
            controller: controller,
            padding: EdgeInsets.only(bottom: bottom),
            itemCount: widget.pages.length,
            itemExtentBuilder: (i, _) =>
                i >= widget.pages.length ? null : starts[i + 1] - starts[i],
            itemBuilder: (context, i) => Center(
              child: SizedBox(
                width: width,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: GalleryImage(
                    picture: widget.pages[i],
                    fit: BoxFit.contain,
                    showErrors: true,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
