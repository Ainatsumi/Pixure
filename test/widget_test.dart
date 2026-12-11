import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pixure/main.dart';
import 'package:pixure/src/gallery_layouts.dart';
import 'package:pixure/src/local_library.dart';
import 'package:pixure/src/pixiv_source.dart';

const work = PixivWork(
  id: '12345',
  title: '多页样例',
  author: '示例作者',
  width: 500,
  height: 650,
  pageCount: 3,
  cover: (url: 'demo', fallback: ''),
);

class _FixtureSource implements PixivSource, LocalLibrary {
  final requests = <(String, int)>[];
  String? downloadedId;
  String? downloadedDirectory;
  var loginChecks = 0;
  var loginAttempts = 0;
  var loginState = PixivLoginStatus.signedOut;
  var nextLoginState = PixivLoginStatus.signedOut;
  var pagesNeedLogin = false;
  final pageRequests = <String>[];
  final scanned = <String>[];

  @override
  Future<List<LocalImage>> scanFolder(String directory) async {
    scanned.add(directory);
    return [
      LocalImage(
        path: '$directory${Platform.pathSeparator}本地样例.png',
        title: '本地样例.png',
        width: 128,
        height: 192,
        revision: '1',
      ),
    ];
  }

  @override
  Future<String> localPreview(LocalImage image, int maxEdge) async =>
      File('assets/pixure.png').absolute.path;

  @override
  void close() {}

  @override
  Future<String> downloadRoot() async => File('downloads').absolute.path;

  @override
  Future<PixivLoginStatus> loginStatus() async {
    loginChecks++;
    return loginState;
  }

  @override
  Future<PixivLoginStatus> login() async {
    loginAttempts++;
    return loginState = nextLoginState;
  }

  @override
  Future<PixivBatch> works(String query, int page) async {
    requests.add((query, page));
    return (works: [work], more: page == 1);
  }

  @override
  Future<List<PixivWork>> pages(PixivWork value) async {
    pageRequests.add(value.id);
    if (pagesNeedLogin && loginState != PixivLoginStatus.signedIn) {
      throw const PixivException('Pixiv 要求登录。请登录后重试。', code: 'login_required');
    }
    return [value, value, value];
  }

  @override
  Future<String> image(PixivImageRef image) async =>
      File('assets/pixure.png').absolute.path;

  @override
  Future<String> download(
    PixivWork value, {
    String? directory,
    required DownloadProgress onProgress,
  }) async {
    downloadedId = value.id;
    downloadedDirectory = directory;
    onProgress('正在下载 3/3');
    return File('downloads/${value.id}').absolute.path;
  }
}

void main() {
  testWidgets(
    'Verification on start, canceling Edge login and returning to the expired work',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();
      expect(source.loginChecks, 1);
      expect(find.text('已登录 Pixiv'), findsOneWidget);

      source
        ..pagesNeedLogin = true
        ..loginState = PixivLoginStatus.signedOut;
      await tester.tap(find.byKey(const ValueKey('work-hit-12345')));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图'));
      await tester.pumpAndSettle();
      expect(find.text('重新登录'), findsOneWidget);

      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(source.loginAttempts, 1);
      expect(source.pageRequests, [work.id]);
      expect(find.text('已取消 Pixiv 登录'), findsOneWidget);
      expect(find.text('重新登录'), findsOneWidget);

      source.nextLoginState = PixivLoginStatus.signedIn;
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(source.loginAttempts, 2);
      expect(source.pageRequests, [work.id, work.id]);
      expect(find.text('多页样例'), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      expect(find.text('已登录 Pixiv'), findsOneWidget);
      expect(source.requests, [('', 1)]);
    },
  );

  testWidgets('Ranking, search, viewer page navigation and original download', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = _FixtureSource();

    await tester.pumpWidget(
      PixureApp(
        source: source,
        localLibrary: source,
        layouts: GalleryLayouts(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pixiv 日榜'), findsOneWidget);
    expect(source.requests, [('', 1)]);

    await tester.enterText(find.byType(TextField), '初音ミク');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(source.requests.last, ('初音ミク', 1));
    expect(find.text('搜索 · 初音ミク'), findsOneWidget);

    await tester.tap(find.byTooltip('原图保存位置'));
    await tester.pumpAndSettle();
    final pathField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    final pathController = tester.widget<TextField>(pathField).controller!;
    expect(
      pathController.selection.textInside(pathController.text),
      pathController.text,
    );
    if (Platform.isWindows) {
      await tester.enterText(pathField, r'C:\PixureC:\Images');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请输入有效的绝对路径'), findsOneWidget);
    }
    final destination = File('downloads-folder').absolute.path;
    await tester.enterText(pathField, destination);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-hit-12345')));
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开大图'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);

    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.tap(find.text('下载原图'));
    await tester.pumpAndSettle();
    expect(source.downloadedId, work.id);
    expect(source.downloadedDirectory, destination);
    expect(find.textContaining('原图已保存到'), findsOneWidget);
  });

  testWidgets('Local folder preview, clipboard and independent layouts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = _FixtureSource();
    final layouts = GalleryLayouts();
    final folder = Directory('本地样例目录').absolute.path;
    final path = '$folder${Platform.pathSeparator}本地样例.png';
    final messenger = tester.binding.defaultBinaryMessenger;
    const picker = MethodChannel('pixure/desktop');
    String? clipboard;
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'pickFolder');
      return folder;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(picker, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      PixureApp(source: source, localLibrary: source, layouts: layouts),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SliverMasonryGrid), findsOneWidget);

    await tester.tap(find.text('本地图库'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开文件夹'));
    await tester.pumpAndSettle();
    expect(source.scanned, [folder]);
    expect(find.byType(SliverGrid), findsOneWidget);

    final image = find.byKey(ValueKey('work-hit-$path'));
    await tester.tap(image);
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    expect(find.byTooltip(path), findsOneWidget);
    await tester.tap(find.text('复制路径'));
    await tester.pumpAndSettle();
    expect(clipboard, path);

    await tester.tap(find.text('打开大图'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byTooltip('返回图库'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('切换瀑布流'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverMasonryGrid), findsOneWidget);
    await tester.tap(find.text('Pixiv'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换网格'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsOneWidget);
    await tester.tap(find.text('本地图库'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverMasonryGrid), findsOneWidget);
    expect(image, findsOneWidget);
  });
}
