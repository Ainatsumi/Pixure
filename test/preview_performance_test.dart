import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pixure/src/cache_settings.dart';
import 'package:pixure/src/gallery_entry.dart';
import 'package:pixure/src/gallery_image.dart';
import 'package:pixure/src/operation_cancellation.dart';
import 'package:pixure/src/preview_cache.dart';

class _Cache implements PreviewCacheSource {
  final requests = <(String?, int?)>[];
  var maximum = 1024 * 1024 * 1024;
  final usage = {'pixiv': 1024, 'original': 4096, 'local': 2048};

  @override
  Future<PreviewCacheState> previewCache({String? clear, int? limit}) async {
    requests.add((clear, limit));
    if (limit != null) maximum = limit;
    if (clear != null) {
      for (final key in usage.keys.toList()) {
        if (clear == 'all' || clear == key) usage[key] = 0;
      }
    }
    return (
      bytes: Map.of(usage),
      limit: maximum,
      count: usage.values.where((v) => v > 0).length,
      skipped: 0,
    );
  }
}

void main() {
  testWidgets(
    'preview settings show classes and confirm clears before sending',
    (tester) async {
      final cache = _Cache();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: CacheSettings(source: cache)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('原图预览'), findsOneWidget);
      expect(find.text('本地图库预览'), findsOneWidget);
      expect(find.text('1024 MiB'), findsOneWidget);

      await tester.tap(find.text('1024 MiB'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('64 MiB').last);
      await tester.pumpAndSettle();
      expect(cache.requests.last, (null, 64 * 1024 * 1024));

      await tester.tap(find.text('清理全部缓存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('下载文件'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(cache.requests.length, 2);

      await tester.tap(find.text('清理全部缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清理'));
      await tester.pumpAndSettle();
      expect(cache.requests.last, ('all', null));
      expect(find.textContaining('0 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'current page promotes an unfinished image and cancels on detach',
    (tester) async {
      final requested = <(OperationCancellation, bool)>[];
      final pictures = <Completer<String>>[];
      final GalleryPicture image = (
        key: 'same-url',
        load: (cancel, foreground) {
          requested.add((cancel, foreground));
          final picture = Completer<String>();
          pictures.add(picture);
          return picture.future;
        },
        refresh: null,
      );
      Widget reader(bool foreground) => MaterialApp(
        home: SizedBox(
          width: 200,
          height: 200,
          child: GalleryImage(
            picture: image,
            fit: BoxFit.contain,
            foreground: foreground,
          ),
        ),
      );

      await tester.pumpWidget(reader(false));
      expect(requested.single.$2, isFalse);
      await tester.pumpWidget(reader(true));
      expect(requested.map((entry) => entry.$2), [false, true]);
      expect(requested.first.$1.cancelled, isTrue);
      expect(requested.last.$1.cancelled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requested.last.$1.cancelled, isTrue);
      for (final picture in pictures) {
        picture.completeError(StateError('the reader was removed'));
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
