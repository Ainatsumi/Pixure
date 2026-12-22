import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixure/src/adjacent_preview.dart';
import 'package:pixure/src/operation_cancellation.dart';
import 'package:pixure/src/pixiv_source.dart';

const _cdn = 'https://i.pximg.net';
const _date = '/img/2026/12/01/02/03/04';

PixivImageRef _preview(String id) =>
    (url: '$_cdn/img-master$_date/${id}_p0_master1200.jpg', fallback: '');

PixivWork _work(
  String id, {
  String? previewUrl,
  bool safe = true,
  bool restricted = false,
  bool animated = false,
  int pages = 1,
  List<String> tags = const [],
}) => PixivWork(
  id: id,
  title: id,
  author: 'fixture',
  width: 1000,
  height: 800,
  pageCount: pages,
  preloadEligible: safe,
  restricted: restricted,
  animated: animated,
  tags: tags,
  cover: (
    url:
        previewUrl ??
        '$_cdn/c/480x960/img-master$_date/${id}_p0_master1200.jpg',
    fallback: '',
  ),
);

class _Images implements PixivSource {
  final started = <(PixivImageRef, bool, OperationCancellation?)>[];
  final pending = <Completer<String>>[];
  final refreshes = <bool>[];

  @override
  Future<String> image(
    PixivImageRef image, {
    bool refresh = false,
    bool foreground = false,
    OperationCancellation? cancellation,
  }) {
    refreshes.add(refresh);
    started.add((image, foreground, cancellation));
    final wait = Completer<String>();
    pending.add(wait);
    return wait.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'picks immediate neighbors next first using normal CDN preview keys',
    () {
      final current = _work('2');
      expect(
        adjacentPreviews([
          _work('1'),
          current,
          _work('3'),
          _work('4'),
        ], current),
        [_preview('3'), _preview('1')],
      );
      expect(adjacentPreviews([current, _work('3')], current), [_preview('3')]);
      expect(adjacentPreviews([_work('3'), current], current), [_preview('3')]);
      expect(adjacentPreviews([_work('3')], current), isEmpty);
    },
  );

  test(
    'skips restricted, unknown, animated, multi-page and unverified URLs',
    () {
      final current = _work('2');
      for (final neighbor in [
        _work('3', safe: false),
        _work('3', restricted: true),
        _work('3', tags: ['R-18G']),
        _work('3', animated: true),
        _work('3', pages: 2),
        _work('3', previewUrl: _preview('4').url),
        _work(
          '3',
          previewUrl:
              'https://example.com/img-master$_date/3_p0_master1200.jpg',
        ),
        _work('3', previewUrl: '$_cdn/img-original$_date/3_p0.jpg'),
        _work('3', previewUrl: '${_preview('3').url}?signature=fixture'),
        _work(
          '3',
          previewUrl: '$_cdn/c/480x960/custom-thumb$_date/3_p0_custom1200.jpg',
        ),
        _work('3', previewUrl: '$_cdn/img-master$_date/3_p1_master1200.jpg'),
      ]) {
        expect(
          adjacentPreviews([current, neighbor, _work('4')], current),
          isEmpty,
        );
      }
    },
  );

  testWidgets(
    'one low-priority request at a time and optional errors are quiet',
    (t) async {
      final source = _Images();
      final next = _preview('3');
      final previous = _preview('1');
      final warm = AdjacentPreviewWarmup(source, [next, previous], () => true);
      warm.start();
      warm.start();
      await t.pump(const Duration(milliseconds: 399));
      expect(source.started, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      expect(source.started.single.$1, next);
      expect(source.started.single.$2, isFalse);
      source.pending.single.completeError(
        const PixivException('fixture', code: 'login_required'),
      );
      await t.pump();
      expect(source.started.last.$1, previous);
      expect(source.started.last.$2, isFalse);
      source.pending.last.complete('fixture path');
      await t.pump();
      warm.start();
      await t.pump(const Duration(seconds: 1));
      expect(source.started, hasLength(2));
      expect(source.refreshes, [false, false]);
    },
  );

  testWidgets('cancel cancels both the idle timer and an in-flight request', (
    t,
  ) async {
    final images = [_preview('3'), _preview('1')];
    final source = _Images();
    final waiting = AdjacentPreviewWarmup(source, images, () => true);
    waiting.start();
    waiting.cancel();
    await t.pump(AdjacentPreviewWarmup.idleDelay);
    expect(source.started, isEmpty);
    final running = AdjacentPreviewWarmup(source, images, () => true);
    running.start();
    await t.pump(AdjacentPreviewWarmup.idleDelay);
    final current = source.started.single.$3!;
    expect(current.cancelled, isFalse);
    running.cancel();
    expect(current.cancelled, isTrue);
    source.pending.single.complete('late fixture result');
    await t.pump();
    expect(source.started, hasLength(1));
  });
}
