import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:material_ui/material_ui.dart';

/// One instance per mounted gallery, including offstage feeds.
class GalleryScroll extends StatefulWidget {
  const GalleryScroll({
    super.key,
    required this.controller,
    required this.generation,
    required this.onNearEnd,
    required this.child,
  });

  final ScrollController controller;
  final Object? generation;
  final VoidCallback? onNearEnd;
  final Widget child;

  @override
  State<GalleryScroll> createState() => _GalleryScrollState();
}

class _GalleryScrollState extends State<GalleryScroll> {
  double? _returnOffset;

  @override
  void didUpdateWidget(GalleryScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.generation != oldWidget.generation) _returnOffset = null;
  }

  bool _onScroll(ScrollUpdateNotification event) {
    if (event.depth != 0 || !widget.controller.hasClients) return false;
    final position = widget.controller.position;
    // jumpTo, restoration and changes in masonry estimates aren't user input.
    if (position.userScrollDirection == ScrollDirection.idle) return false;
    if (_returnOffset != null) setState(() => _returnOffset = null);
    if ((event.scrollDelta ?? 0) > 0 &&
        position.extentAfter <= position.viewportDimension * 0.85) {
      widget.onNearEnd?.call();
    }
    return false;
  }

  void _jump() {
    final position = widget.controller.position;
    final target = _returnOffset;
    setState(() => _returnOffset = target == null ? position.pixels : null);
    position.jumpTo((target ?? 0.0).clamp(0.0, position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollUpdateNotification>(
          onNotification: _onScroll,
          child: Scrollbar(controller: controller, child: widget.child),
        ),
        Positioned(
          right: 22,
          bottom: 18,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              if (!controller.hasClients ||
                  !controller.position.hasViewportDimension) {
                return const SizedBox.shrink();
              }
              final back = _returnOffset != null;
              if (!back &&
                  controller.offset < controller.position.viewportDimension) {
                return const SizedBox.shrink();
              }
              return Material(
                color: Theme.of(context).colorScheme.primaryContainer,
                elevation: 4,
                shape: const CircleBorder(),
                child: IconButton(
                  onPressed: _jump,
                  tooltip: back ? '返回刚才位置' : '回到顶部',
                  icon: Icon(
                    back
                        ? Icons.undo_rounded
                        : Icons.vertical_align_top_rounded,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
