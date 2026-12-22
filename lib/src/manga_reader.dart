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
    this.onFrameReady,
  });

  final List<GalleryPicture> pages;
  final List<double> aspects;
  final int page;
  final ValueChanged<int> onChanged;
  final VoidCallback? onFrameReady;

  @override
  State<MangaReader> createState() => MangaReaderState();
}

class MangaReaderState extends State<MangaReader> {
  late List<double> starts;
  ScrollController? controller;
  double width = 0;
  int? pending;
  bool _jumping = false;

  void jump(int page) {
    final scroll = controller;
    if (scroll == null || !scroll.hasClients) return;
    // An explicit thumbnail or key jump selects that page even when more
    // than one short image fits on screen.
    pending = null;
    _jumping = true;
    try {
      scroll.jumpTo(starts[page]);
    } finally {
      _jumping = false;
    }
    if (page != widget.page) widget.onChanged(page);
  }

  int _pageAt(double offset) {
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
    return low;
  }

  int _visiblePage(double top, double height) {
    final bottom = top + height;
    final first = _pageAt(top);
    var best = first;
    var bestOverlap = 0.0;
    for (var i = first; i < starts.length - 1 && starts[i] < bottom; i++) {
      final overlap =
          math.min(bottom, starts[i + 1] - 8) - math.max(top, starts[i]);
      if (overlap > bestOverlap) {
        best = i;
        bestOverlap = overlap;
      }
    }
    return best;
  }

  void _update() {
    final scroll = controller;
    if (_jumping ||
        scroll == null ||
        !scroll.hasClients ||
        !scroll.position.hasContentDimensions) {
      return;
    }
    final active = _visiblePage(
      scroll.offset,
      scroll.position.viewportDimension,
    );
    if (pending != null) {
      pending = active;
      return;
    }
    if (widget.page == active) return;
    pending = active;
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
          // Reflow about the true viewport top, not the reported page: the
          // latter can now be the following page when both are visible.
          final hasOffset = old != null && old.hasClients;
          final anchor = hasOffset ? _pageAt(old.offset) : widget.page;
          final fraction = hasOffset
              ? ((old.offset - starts[anchor]) /
                        (starts[anchor + 1] - starts[anchor]))
                    .clamp(0.0, 1.0)
              : 0.0;
          width = nextWidth;
          starts = [0];
          for (final aspect in widget.aspects) {
            starts.add(starts.last + width / aspect + 8);
          }
          final top = starts[anchor];
          controller = ScrollController(
            initialScrollOffset: top + (starts[anchor + 1] - top) * fraction,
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
                    foreground: i == widget.page,
                    onFrameReady: widget.onFrameReady,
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
