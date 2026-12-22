import 'dart:async';

import 'gallery_entry.dart';
import 'operation_cancellation.dart';
import 'pixiv_source.dart';

// List responses generally supply a thumbnail, not the viewer's normal image.
// Warm only the standard static Pixiv CDN variant without a speculative Edge
// artwork visit. The viewer still validates its own metadata before showing it.
final _standardPreviewPath = RegExp(
  r'^(?:/c/[A-Za-z0-9_-]+)?/img-master'
  r'(/img/(?:[0-9]+/){6})([0-9]+)_p0_(?:square|master)1200\.jpg$',
);

PixivImageRef? _previewFor(GalleryEntry entry) {
  if (entry is! PixivWork ||
      !entry.preloadEligible ||
      entry.privateWork ||
      entry.animated ||
      entry.pageCount != 1) {
    return null;
  }
  for (final candidate in [entry.cover.url, entry.cover.fallback]) {
    final uri = Uri.tryParse(candidate);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.authority != 'i.pximg.net' ||
        uri.hasQuery ||
        uri.hasFragment) {
      continue;
    }
    final path = _standardPreviewPath.firstMatch(uri.path);
    if (path != null && path[2] == entry.id) {
      return (
        url:
            'https://i.pximg.net/img-master${path[1]}${entry.id}_p0_master1200.jpg',
        fallback: '',
      );
    }
  }
  return null;
}

List<PixivImageRef> adjacentPreviews(
  List<GalleryEntry> entries,
  PixivWork current,
) {
  final index = entries.indexWhere(
    (entry) => entry is PixivWork && entry.id == current.id,
  );
  if (index == -1) return const [];
  return {
    for (final adjacent in [index + 1, index - 1])
      if (adjacent >= 0 && adjacent < entries.length)
        ?_previewFor(entries[adjacent]),
  }.toList(growable: false);
}

/// A viewer owns one idle burst: next, then previous, never both at once.
class AdjacentPreviewWarmup {
  AdjacentPreviewWarmup(this.source, this.images, this.isActive);

  static const idleDelay = Duration(milliseconds: 400);

  final PixivSource source;
  final List<PixivImageRef> images;
  final bool Function() isActive;
  final _stop = OperationCancellation();
  Timer? _timer;

  void start() {
    if (_timer != null || _stop.cancelled || !isActive()) return;
    _timer = Timer(idleDelay, () => unawaited(_warm()));
  }

  Future<void> _warm() async {
    for (final image in images) {
      if (_stop.cancelled || !isActive()) return;
      try {
        await source.image(image, foreground: false, cancellation: _stop);
      } catch (_) {
        // Optional work: do not change sign-in state, retry, or show an error.
      }
    }
  }

  void cancel() {
    _timer?.cancel();
    _stop.cancel();
  }
}
