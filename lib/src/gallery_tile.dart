import 'package:material_ui/material_ui.dart';

import 'gallery_entry.dart';
import 'gallery_image.dart';
import 'pixiv_source.dart';

class GalleryTile extends StatefulWidget {
  const GalleryTile({
    super.key,
    required this.work,
    required this.picture,
    required this.masonry,
    required this.selected,
    required this.titles,
    required this.onTap,
    required this.onOpen,
    required this.onMenu,
    this.onBookmark,
    this.onDownload,
    this.saved = false,
    this.lastPage,
  });
  final GalleryEntry work;
  final GalleryPicture picture;
  final bool masonry, selected, titles, saved;
  final int? lastPage;
  final VoidCallback onTap, onOpen;
  final ValueChanged<Offset> onMenu;
  final VoidCallback? onBookmark, onDownload;
  @override
  State<GalleryTile> createState() => _GalleryTileState();
}

class _GalleryTileState extends State<GalleryTile> {
  bool hover = false;
  @override
  Widget build(BuildContext context) {
    final w = widget.work;
    final animated = w is PixivWork && w.animated;
    final palette = Theme.of(context).colorScheme;
    final last = widget.lastPage;
    final actions = widget.onBookmark != null;
    const radius = BorderRadius.all(Radius.circular(15));
    Widget action(
      IconData icon,
      String tip,
      VoidCallback? onTap, {
      Color color = Colors.white,
    }) => Material(
      shape: const CircleBorder(),
      color: Colors.black45,
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        onPressed: onTap,
        tooltip: tip,
        icon: Icon(icon, color: color, size: 18),
        constraints: const BoxConstraints.tightFor(width: 34, height: 34),
        padding: EdgeInsets.zero,
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 92),
      child: AspectRatio(
        aspectRatio: widget.masonry ? w.aspect.clamp(.55, 2.4) : 1,
        child: MouseRegion(
          onEnter: (_) => setState(() => hover = true),
          onExit: (_) => setState(() => hover = false),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedScale(
                  duration: const Duration(milliseconds: 220),
                  scale: hover ? 1.035 : 1,
                  child: GalleryImage(
                    picture: widget.picture,
                    fit: BoxFit.cover,
                    decodeWidth: 500,
                  ),
                ),
                if (animated || w.pageCount > 1)
                  Positioned(
                    top: 9,
                    right: 9,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            animated
                                ? Icons.play_arrow_rounded
                                : Icons.layers_outlined,
                            size: 13,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            animated
                                ? '动图'
                                : last == null
                                ? '${w.pageCount} 页'
                                : '续看 ${last + 1} / ${w.pageCount}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (!actions && w.subtitle.isNotEmpty)
                  Positioned(
                    top: 9,
                    left: 9,
                    right: 9,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            w.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (widget.titles || hover)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.fromLTRB(
                        12,
                        22,
                        actions ? 48 : 10,
                        10,
                      ),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xd50b0813)],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            w.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              shadows: [Shadow(blurRadius: 6)],
                            ),
                          ),
                          if (actions && w.subtitle.isNotEmpty)
                            Text(
                              w.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white70,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: ValueKey('work-hit-${w.id}'),
                    onTap: widget.onTap,
                    onDoubleTap: widget.onOpen,
                    onSecondaryTapDown: (event) =>
                        widget.onMenu(event.globalPosition),
                  ),
                ),
                if (actions)
                  Positioned(
                    right: 9,
                    bottom: 9,
                    child: action(
                      widget.saved
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      '管理收藏',
                      widget.onBookmark,
                      color: widget.saved
                          ? const Color(0xffff83aa)
                          : Colors.white,
                    ),
                  ),
                if (actions && hover && !animated)
                  Positioned(
                    left: 9,
                    top: 9,
                    child: action(
                      Icons.download_rounded,
                      '下载全部原图',
                      widget.onDownload,
                    ),
                  ),
                IgnorePointer(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      borderRadius: radius,
                      border: Border.all(
                        width: 2,
                        color: widget.selected
                            ? palette.primary
                            : hover
                            ? palette.primary.withValues(alpha: .55)
                            : Colors.transparent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
