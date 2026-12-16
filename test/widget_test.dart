import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, MethodChannel, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pixure/main.dart';
import 'package:pixure/src/gallery_image.dart';
import 'package:pixure/src/search_preferences.dart';
import 'package:pixure/src/download_queue.dart';
import 'package:pixure/src/gallery_layouts.dart';
import 'package:pixure/src/local_library.dart';
import 'package:pixure/src/pixiv_history.dart';
import 'package:pixure/src/pixiv_source.dart';

const work = PixivWork(
  id: '12345',
  title: '多页样例',
  author: '示例作者',
  authorId: '54321',
  tags: ['示例标签'],
  width: 500,
  height: 650,
  pageCount: 3,
  cover: (url: 'demo', fallback: ''),
  originalUrl: 'full-resolution',
);

class _FixtureSource implements PixivSource, LocalLibrary {
  final requests = <(String, int)>[];
  final feedRequests = <(PixivFeedKind, String, int)>[];
  final searchRequests = <(String, int, PixivSearchFilters)>[];
  PixivBatch Function(String query, int page)? feedResponse;
  PixivBatch Function(PixivFeedKind kind, int page)? rankingResponse;
  final personalRequests = <(PixivFeedKind, PixivVisibility, int, String?)>[];
  PixivPersonalBatch Function(PixivFeedKind, PixivVisibility, int, String?)?
  personalResponse;
  final artworkRequests = <String>[];
  String? downloadedId;
  String? downloadedDirectory;
  final downloadPages = <int?>[];
  Completer<String>? downloadAttempt;
  var loginChecks = 0;
  var loginAttempts = 0;
  var loginState = PixivLoginStatus.signedOut;
  var nextLoginState = PixivLoginStatus.signedOut;
  var pagesNeedLogin = false;
  var restrictedDetail = false;
  final pageRequests = <String>[];
  final scanned = <String>[];
  PixivBookmark bookmarkValue = (owner: '302', id: null, visibility: null);
  final bookmarkWrites = <PixivVisibility?>[];
  var failBookmarkWrite = false;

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

  final followWrites = <PixivVisibility?>[];
  bool followed = false;
  bool failFollow = false;

  @override
  Future<ArtistProfile> profile(String author) async => (
    artist: PixivArtist(id: author, title: '作者资料', avatar: ''),
    bio: '作者简介',
    owner: loginState == PixivLoginStatus.signedIn ? '302' : null,
    followed: followed,
  );

  @override
  Future<ArtistProfile> setFollow(
    ArtistProfile current,
    PixivVisibility? visibility,
  ) async {
    followWrites.add(visibility);
    if (failFollow) throw const PixivException('模拟关注失败');
    followed = visibility != null;
    return profile(current.artist.id);
  }

  bool failSimilarPage = false;
  @override
  Future<SimilarBatch> similar(String id, List<String>? remaining) async {
    final page = remaining == null ? 1 : 2;
    feedRequests.add((PixivFeedKind.similar, id, page));
    if (remaining != null) {
      expect(remaining, ['42']);
      if (failSimilarPage) throw const PixivException('续页中断');
    }
    return (
      works: feedResponse!(id, page).works,
      remaining: page == 1 ? ['42'] : <String>[],
    );
  }

  @override
  Future<List<String>> searchTags({String? word}) async =>
      word == null ? ['热门测试'] : ['在线测试'];

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
  }) async {
    requests.add((query, page));
    feedRequests.add((kind, query, page));
    if (kind == PixivFeedKind.search) {
      searchRequests.add((query, page, filters));
    }
    if (kind.rankingLabel != null && rankingResponse != null) {
      return rankingResponse!(kind, page);
    }
    return feedResponse?.call(query, page) ?? (works: [work], more: page == 1);
  }

  @override
  Future<PixivWork> artwork(String reference) async {
    artworkRequests.add(reference);
    if (reference == work.id || reference == work.url) return work;
    throw const PixivException(
      '请输入 Pixiv 作品链接或作品 ID。',
      code: 'invalid_artwork',
    );
  }

  @override
  Future<PixivPersonalBatch> personal(
    PixivFeedKind kind,
    PixivVisibility visibility,
    int page, {
    String? expectedOwner,
  }) async {
    personalRequests.add((kind, visibility, page, expectedOwner));
    if (loginState != PixivLoginStatus.signedIn) {
      throw const PixivException('Pixiv 要求登录。请登录后重试。', code: 'login_required');
    }
    return personalResponse!(kind, visibility, page, expectedOwner);
  }

  @override
  Future<PixivArtwork> details(PixivWork value) async {
    pageRequests.add(value.id);
    if (pagesNeedLogin && loginState != PixivLoginStatus.signedIn) {
      throw const PixivException('Pixiv 要求登录。请登录后重试。', code: 'login_required');
    }
    return (
      work: restrictedDetail
          ? PixivWork.fromJson({...value.toHistoryJson(), 'restricted': true})
          : value,
      pages: [value, value, value],
    );
  }

  @override
  Future<PixivBookmark> bookmark(PixivWork work) async {
    if (loginState != PixivLoginStatus.signedIn) {
      throw const PixivException('Pixiv 要求登录。', code: 'login_required');
    }
    return bookmarkValue;
  }

  @override
  Future<PixivBookmark> setBookmark(
    PixivWork work,
    PixivBookmark expected,
    PixivVisibility? visibility,
  ) async {
    bookmarkWrites.add(visibility);
    if (failBookmarkWrite) throw const PixivException('收藏请求失败，请重试。');
    expect(expected, bookmarkValue);
    return bookmarkValue = (
      owner: expected.owner,
      id: visibility == null ? null : '801',
      visibility: visibility,
    );
  }

  @override
  Future<String> accountId() async => bookmarkValue.owner;

  @override
  Future<String> image(PixivImageRef image, {bool refresh = false}) async {
    imageRequests.add(image.url);
    return File('assets/pixure.png').absolute.path;
  }

  final imageRequests = <String>[];

  @override
  Future<String> download(
    PixivWork value, {
    String? directory,
    int? pageIndex,
    bool saveCopy = false,
    required DownloadProgress onProgress,
  }) async {
    downloadedId = value.id;
    downloadedDirectory = directory;
    downloadPages.add(pageIndex);
    final folder = File('downloads/${value.id}').absolute.path;
    final total = pageIndex == null ? value.pageCount : 1;
    final attempt = downloadAttempt;
    onProgress((
      done: attempt == null ? total : 0,
      total: total,
      folder: folder,
    ));
    return attempt == null ? folder : await attempt.future;
  }
}

Future<void> _chooseRanking(WidgetTester tester, String label) async {
  await tester.tap(find.text('榜单').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).hitTestable());
  await tester.pumpAndSettle();
}

class _ExpiredBookmark extends _FixtureSource {
  @override
  Future<PixivBookmark> bookmark(PixivWork work) async =>
      throw const PixivException('登录已过期', code: 'login_required');
}

void main() {
  Future<void> start(
    WidgetTester t,
    _FixtureSource src, {
    PixivHistory? history,
    SearchPreferences? prefs,
  }) async {
    t.view.physicalSize = const Size(1240, 750);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      PixureApp(
        source: src,
        localLibrary: src,
        layouts: GalleryLayouts(),
        history: history,
        preferences: prefs,
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('cache decode refreshes once and manual retry stays available', (
    t,
  ) async {
    var refreshes = 0;
    final path = File('assets/pixure.png').absolute.path;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GalleryImage(
            picture: (
              key: 'one',
              load: () async => path,
              refresh: () async {
                refreshes++;
                return path;
              },
            ),
            fit: BoxFit.contain,
            showErrors: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Widget fail() => t.widget<Image>(find.byType(Image)).errorBuilder!(
      t.element(find.byType(Image)),
      StateError('decode'),
      null,
    );
    expect(fail(), isA<SizedBox>());
    t.binding.scheduleFrame();
    await t.pump();
    await t.pumpAndSettle();
    expect(refreshes, 1);
    final fallback = fail();
    await t.pumpAndSettle();
    expect(refreshes, 1);
    expect(fallback, isA<ColoredBox>());
  });

  testWidgets('restricted detail from ID is not recorded', (t) async {
    final history = PixivHistory();
    final src = _FixtureSource()..restrictedDetail = true;
    await start(t, src, history: history);
    await t.enterText(find.byType(TextField), work.id);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(src.pageRequests, [work.id]);
    expect(history.entries, isEmpty);
  });

  testWidgets('clear hidden visits', (t) async {
    final history = PixivHistory();
    await history.record(work, 2);
    final prefs = SearchPreferences()..blocked.add('示例标签');
    await start(t, _FixtureSource(), history: history, prefs: prefs);
    for (final label in ['最近浏览', '清空最近浏览']) {
      await t.tap(find.byTooltip(label).hitTestable().first);
      await t.pumpAndSettle();
    }
    await t.tap(find.text('清空'));
    await t.pumpAndSettle();
    expect(history.entries, isEmpty);
  });

  testWidgets('expired bookmark updates header', (t) async {
    await start(t, _ExpiredBookmark()..loginState = PixivLoginStatus.signedIn);
    await t.tap(find.byTooltip('管理收藏').hitTestable().first);
    await t.pumpAndSettle();
    await t.tap(find.text('关闭').hitTestable().first);
    await t.pumpAndSettle();
    expect(find.text('已登录 Pixiv'), findsNothing);
    expect(find.text('重新登录 Pixiv'), findsWidgets);
  });

  for (final label in ['示例作者', '示例标签', '相似作品']) {
    testWidgets('private ranking extends to $label', (t) async {
      final src = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      final history = PixivHistory();
      src.feedResponse = (q, p) => (works: [work], more: false);
      await start(t, src, history: history);
      await _chooseRanking(t, 'R-18 日榜');
      Future<void> open() async {
        await t.tap(
          find.byKey(const ValueKey('work-hit-12345')).hitTestable().first,
        );
        await t.pump(kDoubleTapTimeout);
        await t.pumpAndSettle();
        await t.tap(find.text('打开大图').hitTestable().first);
        await t.pumpAndSettle();
      }

      await open();
      await t.tap(find.textContaining(label).hitTestable().first);
      await t.pumpAndSettle();
      await open();
      expect(history.entries, isEmpty);
    });
  }
  testWidgets('cancel leaves expired jobs paused until successful login', (
    t,
  ) async {
    final src = _FixtureSource()
      ..loginState = PixivLoginStatus.signedIn
      ..downloadAttempt = Completer<String>();
    final queue = DownloadQueue(src);
    t.view.physicalSize = const Size(1240, 750);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      PixureApp(
        source: src,
        localLibrary: src,
        layouts: GalleryLayouts(),
        downloads: queue,
      ),
    );
    await t.pumpAndSettle();
    queue.add(work, null, 0);
    queue.add(work, null, 1);
    await t.pump();
    src.downloadAttempt!.completeError(
      const PixivException('expired', code: 'login_required'),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('验证账号并继续').hitTestable().first);
    await t.pumpAndSettle();
    expect(src.downloadPages, [0]);
    expect(queue.tasks.every((e) => e.state == DownloadState.paused), isTrue);
    src.downloadAttempt = null;
    src.nextLoginState = PixivLoginStatus.signedIn;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await t.tap(find.text('验证账号并继续').hitTestable().first);
    await t.pumpAndSettle();
    expect(src.downloadPages, [0, 0, 1]);
    expect(queue.tasks.every((e) => e.state == DownloadState.saved), isTrue);
  });

  testWidgets('queue pauses once and checks owner before continuing', (
    t,
  ) async {
    final src = _FixtureSource()..downloadAttempt = Completer<String>();
    final queue = DownloadQueue(src)..signedIn = true;
    var prompts = 0;
    queue.onLoginRequired = () {
      prompts++;
    };
    queue.add(work, null, 0);
    queue.add(work, null, 1);
    await t.pump();
    src.downloadAttempt!.completeError(
      const PixivException('expired', code: 'login_required'),
    );
    await t.pumpAndSettle();
    expect(src.downloadPages, [0]);
    expect(prompts, 1);
    expect(queue.tasks.every((task) => task.needsLogin), isTrue);
    expect(queue.resumeAccount('999'), isFalse);
    await t.pumpAndSettle();
    expect(src.downloadPages, [0]);
    src.downloadAttempt = null;
    expect(queue.resumeAccount('302'), isTrue);
    await t.pumpAndSettle();
    expect(src.downloadPages, [0, 0, 1]);
    queue.dispose();
  });
  testWidgets(
    'Original, zoom reset and continuous reading preserve page and download target',
    (tester) async {
      final source = _FixtureSource();
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), work.id);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      Future<void> click(String name) async {
        await tester.tap(find.byTooltip(name));
        await tester.pumpAndSettle();
      }

      expect(source.imageRequests, isNot(contains('full-resolution')));
      await click('查看原图');
      expect(source.imageRequests, contains('full-resolution'));
      expect(source.downloadPages, isEmpty);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(find.byType(InteractiveViewer)),
          scrollDelta: const Offset(0, -140),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      await click('下一页');
      await click('连续阅读 (M)');
      expect(find.text('2 / 3'), findsOneWidget);
      await click('跳到第 3 页');
      expect(find.text('3 / 3'), findsOneWidget);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(find.byType(Scaffold).last),
          scrollDelta: const Offset(0, -180),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.tap(find.text('下载原图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载当前页'));
      await tester.pumpAndSettle();
      expect(source.downloadPages, [1]);
      await click('单页看图 (M)');
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
    },
  );

  test('Search history, muted tags and suggestions persist locally', () async {
    final dir = await Directory.systemTemp.createTemp('pixure-search-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/search.json');
    final prefs = SearchPreferences(file)..online = false;
    prefs.blocked.add('示例标签');
    await prefs.record('猫');
    await prefs.record('花');
    await prefs.record('猫');
    final loaded = await SearchPreferences.load(file: file);
    expect(loaded.history, ['猫', '花']);
    expect(loaded.online, isFalse);
    expect(loaded.hidden(PixivWork.fromJson(work.toHistoryJson())), isTrue);
    loaded.history.clear();
    await loaded.save();
    expect((await SearchPreferences.load(file: file)).history, isEmpty);
  });

  testWidgets('Discover tags, unblock a full hidden page and manage history', (
    tester,
  ) async {
    final source = _FixtureSource();
    final prefs = SearchPreferences();
    prefs.blocked.add('示例标签');
    await tester.pumpWidget(
      PixureApp(
        source: source,
        localLibrary: source,
        layouts: GalleryLayouts(),
        preferences: prefs,
      ),
    );
    await tester.pumpAndSettle();
    Future<void> click(Finder finder) async {
      await tester.ensureVisible(finder.first);
      await tester.tap(finder.first);
      await tester.pumpAndSettle();
    }

    expect(find.textContaining('均被标签屏蔽'), findsOneWidget);
    await click(find.text('加载更多'));
    expect(source.requests.last, ('', 2));
    await click(find.byTooltip('发现'));
    expect(find.text('热门测试'), findsOneWidget);
    await click(find.text('标签屏蔽 · 1'));
    await click(find.byTooltip('解除屏蔽'));
    await click(find.text('关闭'));
    expect(find.byKey(const ValueKey('work-hit-12345')), findsOneWidget);
    await tester.enterText(find.byType(TextField), '测试');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await click(find.text('在线测试'));
    expect(prefs.history, ['在线测试']);
    await click(find.byTooltip('发现'));
    await click(find.byTooltip('删除记录'));
    expect(prefs.history, isEmpty);
    await click(find.text('关闭'));
  });

  testWidgets('Wheel paging, failure stop, return jump and manual mode', (
    tester,
  ) async {
    final layouts = GalleryLayouts();
    var fail = true;
    final source = _FixtureSource()
      ..feedResponse = (query, page) {
        if (page == 2 && fail) throw const PixivException('连接中断');
        return (
          works: List.generate(
            30,
            (i) => PixivWork(
              id: '$page-$i',
              title: '图 $page-$i',
              author: work.author,
              width: 500,
              height: 650,
              pageCount: 1,
              cover: work.cover,
            ),
          ),
          more: page < 3,
        );
      };
    await tester.pumpWidget(
      PixureApp(source: source, localLibrary: source, layouts: layouts),
    );
    await tester.pumpAndSettle();
    final position = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position;
    Future<void> wheel() async {
      position.jumpTo(position.maxScrollExtent - 130);
      await tester.pumpAndSettle();
      position.pointerScroll(80);
      await tester.pumpAndSettle();
    }

    await wheel();
    expect(find.text('重试加载更多'), findsOneWidget);
    await wheel();
    expect(source.requests, [('', 1), ('', 2)]);
    fail = false;
    await tester.tap(find.text('重试加载更多'));
    await tester.pumpAndSettle();
    final saved = position.pixels;
    await tester.tap(find.byTooltip('回到顶部'));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    await tester.tap(find.byTooltip('返回刚才位置'));
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(saved, 1));
    await layouts.change(GalleryOption.manualPaging);
    await wheel();
    expect(source.requests, [('', 1), ('', 2), ('', 2)]);
    await layouts.change(GalleryOption.manualPaging);
    await wheel();
    await wheel();
    expect(source.requests.last, ('', 3));
    expect(source.requests, hasLength(4));
    expect(find.text('加载更多'), findsNothing);
  });

  testWidgets('Star gallery sidebar, artwork actions and recommendations', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final layouts = GalleryLayouts();
    final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
    source.personalResponse = (kind, visibility, page, owner) => (
      owner: '302',
      page: 1,
      more: false,
      entries: [
        for (final i in [1, 2, 3])
          PixivWork(
            id: '$i',
            title: '横幅$i',
            author: '作者',
            width: 900,
            height: 500,
            pageCount: 1,
            cover: work.cover,
          ),
      ],
    );
    await tester.pumpWidget(
      PixureApp(source: source, localLibrary: source, layouts: layouts),
    );
    await tester.pumpAndSettle();
    Future<void> click(Finder f) async {
      await tester.tap(f.hitTestable().first);
      await tester.pumpAndSettle();
    }

    await click(find.byTooltip('收起侧栏'));
    expect(find.text('本地图库'), findsNothing);
    await click(find.byTooltip('展开侧栏'));
    await click(find.byTooltip('管理收藏'));
    await click(find.text('收藏'));
    await click(find.text('私密收藏'));
    expect(source.bookmarkWrites, [PixivVisibility.private]);
    await click(find.byTooltip('设置'));
    await click(find.text('紧凑排列'));
    expect(layouts.enabled(GalleryOption.compact), isTrue);
    await click(find.text('完成'));
    await click(find.byTooltip('为你推荐'));
    await click(find.byTooltip('下一幅精选'));
    await click(find.text('查看作品'));
    expect(source.pageRequests, ['2']);
    await click(find.byTooltip('收起作品信息'));
    expect(find.text('相似作品'), findsNothing);
    await click(find.byTooltip('返回图库'));
    await click(find.byTooltip('固定预览栏'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭预览'), findsNothing);
    await tester.enterText(find.byType(TextField), '初音');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await click(find.text('初音ミク'));
    expect(source.searchRequests.single.$1, '初音ミク');
    tester.view.physicalSize = const Size(820, 650);
    await tester.pumpAndSettle();
    await click(find.byTooltip('发现'));
    await click(find.text('星空'));
    expect(source.searchRequests.last.$1, '星空');
  });

  test(
    'Queue serializes downloads, persists pending scopes and isolates failures',
    () async {
      final dir = await Directory.systemTemp.createTemp('pixure-queue-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/tasks.json');
      final source = _FixtureSource();
      final first = Completer<String>();
      source.downloadAttempt = first;
      final queue = DownloadQueue(source, file: file);
      addTearDown(queue.dispose);
      expect(queue.add(work, dir.path, null), isTrue);
      expect(queue.add(work, dir.path, null), isFalse);
      queue.add(work, dir.path, 1);
      queue.add(work, dir.path, 2);
      await queue.flushed;
      expect(source.downloadPages, [null]);
      final restored = await DownloadQueue.load(source, storage: file);
      expect(restored.tasks.map((t) => t.pageIndex), [null, 1, 2]);
      expect(
        restored.tasks.every(
          (t) => t.state == DownloadState.paused && t.directory == dir.path,
        ),
        isTrue,
      );
      restored.dispose();
      final done = Completer<void>();
      queue.addListener(() {
        if (queue.current == null && !done.isCompleted) done.complete();
      });
      source.downloadAttempt = null;
      first.completeError(const PixivException('模拟断线'));
      await done.future.timeout(const Duration(seconds: 5));
      await queue.flushed;
      expect(source.downloadPages, [null, 1, 2]);
      final pending = await DownloadQueue.load(source, storage: file);
      addTearDown(pending.dispose);
      expect(pending.tasks.single.pageIndex, isNull);
      pending.retry(pending.tasks.single);
      await pending.flushed;
      await Future<void>.delayed(Duration.zero);
      await pending.flushed;
      expect(source.downloadPages, [null, 1, 2, null]);
      expect(await file.readAsString(), '[]');
    },
  );

  testWidgets(
    'Search restores filters, loaded pages and position after viewing',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()
        ..feedResponse = (query, page) => (
          works: [
            for (var index = 0; index < 28; index++)
              PixivWork(
                id: '${page * 1000 + index}',
                title: '第 $page 页作品 $index',
                author: work.author,
                width: 500,
                height: 600,
                pageCount: 3,
                cover: work.cover,
              ),
          ],
          more: page == 1,
        );
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> click(Finder finder) async {
        await tester.tap(finder.hitTestable());
        await tester.pumpAndSettle();
      }

      await click(find.byTooltip('搜索筛选'));
      await click(find.text('漫画'));
      await click(find.text('近 30 天'));
      await click(find.text('精确标签'));
      await click(find.text('仅全年龄'));
      await click(find.text('排除 AI 生成'));
      await click(find.text('从旧到新'));
      await click(find.text('应用筛选'));
      expect(source.searchRequests, isEmpty);

      await tester.enterText(find.byType(TextField), '初音ミク');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final first = source.searchRequests.single;
      final today = DateUtils.dateOnly(DateTime.now());
      expect(first, (
        '初音ミク',
        1,
        (
          type: PixivSearchType.manga,
          start: DateTime(today.year, today.month, today.day - 29),
          end: today,
          exactTag: true,
          oldest: true,
          safe: true,
          excludeAI: true,
          minWidth: 0,
        ),
      ));

      final scrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      );
      ScrollPosition position() =>
          tester.state<ScrollableState>(scrollable).position;
      for (var index = 0; index < 2; index++) {
        position().jumpTo(position().maxScrollExtent);
        await tester.pumpAndSettle();
      }
      await click(find.text('加载更多'));
      expect(source.searchRequests.last, ('初音ミク', 2, first.$3));
      final workCard = find.byKey(const ValueKey('work-hit-2000'));
      await tester.scrollUntilVisible(workCard, 160, scrollable: scrollable);
      await tester.pumpAndSettle();
      final offset = position().pixels;
      await tester.tap(workCard.hitTestable());
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await click(find.text('打开大图'));
      expect(source.pageRequests, ['2000']);
      await click(find.byTooltip('返回图库'));
      expect(workCard.hitTestable(), findsOneWidget);
      expect(position().pixels, closeTo(offset, 1));
      expect(source.searchRequests, hasLength(2));

      await click(find.byTooltip('搜索筛选'));
      expect(
        tester
            .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '精确标签'))
            .value,
        isTrue,
      );
      expect(
        tester
            .widget<SegmentedButton<PixivSearchType>>(
              find.byType(SegmentedButton<PixivSearchType>),
            )
            .selected,
        {PixivSearchType.manga},
      );
      final recent = find.ancestor(
        of: find.text('近 30 天'),
        matching: find.byType(ChoiceChip),
      );
      expect(tester.widget<ChoiceChip>(recent).selected, isTrue);
      await click(find.text('取消'));
      expect(position().pixels, closeTo(offset, 1));
      await click(find.text('返回日榜'));
      await click(find.text('返回搜索'));
      expect(position().pixels, closeTo(offset, 1));
      expect(source.searchRequests, hasLength(2));

      await click(find.byTooltip('搜索筛选'));
      await click(find.text('恢复默认'));
      expect(source.searchRequests.last, (
        '初音ミク',
        1,
        defaultPixivSearchFilters,
      ));
    },
  );

  testWidgets(
    'Author profile follows privately, confirms removal and recovers from failure',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      source.personalResponse = (kind, visibility, page, owner) => (
        owner: '302',
        page: 1,
        more: false,
        entries: [
          if (source.followed && visibility == PixivVisibility.private)
            const PixivArtist(id: '54321', title: '作者资料', avatar: ''),
        ],
      );
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).hitTestable().first);
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('work-hit-12345')));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tap('打开大图');
      await tap(work.author);
      await tap('简介');
      await tap('关闭');
      source.failFollow = true;
      await tap('关注');
      await tap('公开关注');
      expect(find.text('模拟关注失败'), findsOneWidget);
      source.failFollow = false;
      await tap('重读关注状态');
      await tap('关注');
      await tap('私密关注');
      expect(find.text('已关注'), findsOneWidget);
      for (final label in ['返回作品', '返回图库']) {
        await tester.tap(find.byTooltip(label));
        await tester.pumpAndSettle();
      }
      await tap('我的关注');
      await tap('私密');
      await tester.tap(find.byKey(const ValueKey('artist-54321')));
      await tester.pumpAndSettle();
      await tap('已关注');
      await tap('保留关注');
      expect(source.followWrites, [
        PixivVisibility.public,
        PixivVisibility.private,
      ]);
      await tap('已关注');
      await tap('确认取消关注');
      expect(source.followWrites.last, isNull);
      expect(find.text('关注'), findsOneWidget);
      await tester.tap(find.byTooltip('返回关注'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('artist-54321')), findsNothing);
    },
  );

  testWidgets(
    'Recommendations retain results on failed refresh and reset on account switch',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      var fail = false;
      var owner = '302';
      source.personalResponse = (kind, visibility, page, previous) {
        if (fail) throw const PixivException('刷新中断');
        return (
          owner: owner,
          page: 1,
          more: true,
          entries: [
            for (var i = 0; i < 25; i++)
              PixivWork(
                id: '$owner-$i',
                title: '推荐 $i',
                author: '作者',
                width: 480,
                height: 580,
                pageCount: 1,
                cover: work.cover,
              ),
          ],
        );
      };
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();
      final entrance = find.descendant(
        of: find.byKey(const ValueKey('pixiv-personal-navigation')),
        matching: find.text('为你推荐'),
      );
      await tester.tap(entrance);
      await tester.pumpAndSettle();
      expect(source.personalRequests.single.$1, PixivFeedKind.recommendations);
      expect(find.byKey(const ValueKey('work-hit-302-0')), findsOneWidget);
      fail = true;
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('work-hit-302-0')), findsOneWidget);
      fail = false;
      owner = '456';
      await tester.tap(find.text('重试刷新'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('work-hit-456-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('work-hit-302-0')), findsNothing);
      source.loginState = PixivLoginStatus.signedOut;
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('work-hit-456-0')).hitTestable(),
        findsNothing,
      );
      source.nextLoginState = PixivLoginStatus.signedIn;
      owner = '789';
      await tester.tap(find.text('重新登录').hitTestable().first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('work-hit-789-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('work-hit-456-0')), findsNothing);
    },
  );

  testWidgets(
    'Following updates page in the gallery and preserve scroll after viewing',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      source.personalResponse = (kind, visibility, page, owner) => (
        owner: '302',
        page: page,
        more: page == 1,
        entries: [
          for (var index = 0; index < 28; index++)
            PixivWork(
              id: '${page * 1000 + index}',
              title: '第 $page 页作品 $index',
              author: work.author,
              width: 500,
              height: 600,
              pageCount: 3,
              cover: work.cover,
            ),
        ],
      );
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      final entrance = find.descendant(
        of: find.byKey(const ValueKey('pixiv-personal-navigation')),
        matching: find.text('关注动态'),
      );
      await tester.tap(entrance);
      await tester.pumpAndSettle();
      expect(find.text('公开').hitTestable(), findsNothing);
      expect(find.text('私密').hitTestable(), findsNothing);
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;

      for (var index = 0; index < 2; index++) {
        position().jumpTo(position().maxScrollExtent);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('加载更多').hitTestable());
      await tester.pumpAndSettle();
      expect(source.personalRequests, [
        (PixivFeedKind.followUpdates, PixivVisibility.public, 1, null),
        (PixivFeedKind.followUpdates, PixivVisibility.public, 2, '302'),
      ]);
      final card = find.byKey(const ValueKey('work-hit-2000'));
      await tester.scrollUntilVisible(
        card,
        160,
        scrollable: find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      final offset = position().pixels;
      expect(offset, greaterThan(0));
      await tester.tap(card.hitTestable());
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图').hitTestable());
      await tester.pumpAndSettle();
      expect(source.pageRequests, ['2000']);
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(offset, 1));
      expect(card.hitTestable(), findsOneWidget);
      expect(source.personalRequests, hasLength(2));
    },
  );

  testWidgets(
    'Ranking picker keeps categories and retries the selected R-18 feed',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource();
      source.rankingResponse = (kind, page) {
        if (kind.isAgeRestricted &&
            source.loginState != PixivLoginStatus.signedIn) {
          throw const PixivException('Pixiv 要求登录。', code: 'login_required');
        }
        if (kind == PixivFeedKind.maleR18) {
          throw const PixivException(
            '当前账号无法访问此榜单。',
            code: 'ranking_restricted',
          );
        }
        return (works: [work], more: false);
      };
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      await _chooseRanking(tester, '男性向');
      await _chooseRanking(tester, '女性向');
      await _chooseRanking(tester, '男性向');
      expect(find.text('Pixiv 男性向'), findsOneWidget);
      expect(source.feedRequests.map((request) => request.$1), [
        PixivFeedKind.daily,
        PixivFeedKind.male,
        PixivFeedKind.female,
      ]);

      await _chooseRanking(tester, 'R-18 日榜');
      expect(find.text('重新登录'), findsOneWidget);
      await tester.tap(find.text('重新登录').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Pixiv R-18 日榜'), findsOneWidget);
      expect(source.feedRequests, hasLength(4));
      source.nextLoginState = PixivLoginStatus.signedIn;
      await tester.tap(find.text('重新登录').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Pixiv R-18 日榜'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work-hit-12345')).hitTestable(),
        findsOneWidget,
      );
      expect(source.feedRequests.skip(3).map((request) => request.$1), [
        PixivFeedKind.dailyR18,
        PixivFeedKind.dailyR18,
      ]);

      await _chooseRanking(tester, 'R-18 男性向');
      expect(find.text('当前账号无法访问此榜单。'), findsOneWidget);
      expect(find.text('重新登录'), findsNothing);
      expect(source.loginAttempts, 2);
    },
  );

  testWidgets('History reopens the last page in the shared gallery', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = PixivHistory();
    final source = _FixtureSource();
    await tester.pumpWidget(
      PixureApp(
        source: source,
        localLibrary: source,
        layouts: GalleryLayouts(),
        history: history,
      ),
    );
    await tester.pumpAndSettle();

    Future<void> openWork() async {
      await tester.tap(
        find.byKey(const ValueKey('work-hit-12345')).hitTestable(),
      );
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图').hitTestable());
      await tester.pumpAndSettle();
    }

    Future<void> click(String tooltip) async {
      await tester.tap(find.byTooltip(tooltip).hitTestable());
      await tester.pumpAndSettle();
    }

    await openWork();
    await click('下一页');
    await click('下一页');
    expect(find.text('3 / 3'), findsOneWidget);
    expect(history.lastPage(work.id), 2);
    await click('返回图库');
    await click('最近浏览');
    expect(find.text('续看 3 / 3'), findsOneWidget);
    await openWork();
    expect(find.text('3 / 3'), findsOneWidget);
    await click('返回图库');

    await click('清空最近浏览');
    await tester.tap(find.text('取消').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('续看 3 / 3'), findsOneWidget);
    await click('清空最近浏览');
    await tester.tap(find.text('清空').hitTestable());
    await tester.pumpAndSettle();
    expect(history.entries, isEmpty);
    expect(find.text('打开 Pixiv 作品后会显示在这里').hitTestable(), findsOneWidget);
    await tester.tap(find.text('返回浏览').hitTestable());
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('work-hit-12345')).hitTestable(),
      findsOneWidget,
    );
    expect(source.requests, [('', 1)]);
  });

  testWidgets('Artwork bookmarks update cached scopes and support retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
    final olderBookmark = PixivWork(
      id: '7890',
      title: '下一页收藏',
      author: '示例作者',
      width: 500,
      height: 650,
      pageCount: 1,
      cover: work.cover,
    );
    source.personalResponse = (kind, scope, page, owner) => (
      owner: '302',
      page: page,
      entries: page == 2
          ? [olderBookmark]
          : source.bookmarkValue.visibility == scope
          ? [work]
          : [],
      more: scope == PixivVisibility.public && page == 1,
    );
    await tester.pumpWidget(
      PixureApp(
        source: source,
        localLibrary: source,
        layouts: GalleryLayouts(),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      await tester.tap(find.text(label).hitTestable());
      await tester.pumpAndSettle();
    }

    Future<void> openWork() async {
      await tester.tap(find.byKey(const ValueKey('work-hit-12345')));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tap('打开大图');
    }

    Future<void> back() async {
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
    }

    await tap('我的收藏');
    await tap('私密');
    await tap('公开');
    expect(source.personalRequests, hasLength(2));
    await tap('返回浏览');
    await openWork();
    await tap('收藏');
    expect(find.text('公开收藏'), findsOneWidget);
    await tap('私密收藏');
    await back();
    await tap('我的收藏');
    expect(find.byKey(const ValueKey('work-hit-12345')), findsNothing);
    await tap('私密');
    expect(source.personalRequests, hasLength(2));
    await openWork();
    source.failBookmarkWrite = true;
    await tap('已收藏 · 私密');
    await tap('取消收藏');
    expect(find.text('已收藏 · 私密'), findsOneWidget);
    expect(find.text('收藏请求失败，请重试。'), findsOneWidget);
    source.failBookmarkWrite = false;
    await tap('已收藏 · 私密');
    await tap('取消收藏');
    expect(find.text('收藏请求失败，请重试。'), findsNothing);
    await tap('收藏');
    await tap('公开收藏');
    await back();
    expect(find.byKey(const ValueKey('work-hit-12345')), findsNothing);
    await tap('公开');
    expect(find.byKey(const ValueKey('work-hit-12345')), findsOneWidget);
    expect(source.personalRequests, hasLength(2));
    expect(source.bookmarkWrites, [
      PixivVisibility.private,
      null,
      null,
      PixivVisibility.public,
    ]);
    await tap('加载更多');
    expect(source.personalRequests.skip(2).map((request) => request.$3), [
      1,
      2,
    ]);
    expect(find.byKey(const ValueKey('work-hit-7890')), findsOneWidget);
  });

  testWidgets(
    'Personal tabs retain their positions and reauthenticate the exact page',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var owner = '302';
      final source = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
      source
          .personalResponse = (kind, visibility, requestedPage, expectedOwner) {
        final page = expectedOwner == owner ? requestedPage : 1;
        return (
          owner: owner,
          page: page,
          more: page == 1,
          entries: kind == PixivFeedKind.following
              ? List.generate(
                  28,
                  (i) =>
                      PixivArtist(id: '${i + 1}', title: '作者 $i', avatar: ''),
                )
              : List.generate(
                  28,
                  (i) => PixivWork(
                    id: '$owner-${visibility.name}-$page-$i',
                    title: '${visibility.label}作品 $page-$i',
                    author: work.author,
                    width: 500,
                    height: 560,
                    pageCount: 3,
                    cover: work.cover,
                  ),
                ),
        );
      };
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> openPersonal(String label) async {
        final entry = find.descendant(
          of: find.byKey(const ValueKey('pixiv-personal-navigation')),
          matching: find.text(label),
        );
        expect(entry.hitTestable(), findsOneWidget);
        await tester.tap(entry);
        await tester.pumpAndSettle();
      }

      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;

      await openPersonal('我的收藏');
      expect(source.personalRequests.single, (
        PixivFeedKind.bookmarks,
        PixivVisibility.public,
        1,
        null,
      ));
      position().jumpTo(470);
      await tester.pumpAndSettle();
      final publicOffset = position().pixels;
      await tester.tap(find.text('私密'));
      await tester.pumpAndSettle();
      expect(source.personalRequests.last, (
        PixivFeedKind.bookmarks,
        PixivVisibility.private,
        1,
        '302',
      ));
      position().jumpTo(810);
      await tester.pumpAndSettle();
      final privateOffset = position().pixels;
      await tester.tap(find.text('公开'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(publicOffset, 1));
      await tester.tap(find.text('私密'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(privateOffset, 1));
      expect(source.personalRequests, hasLength(2));

      for (var i = 0; i < 2; i++) {
        position().jumpTo(position().maxScrollExtent);
        await tester.pumpAndSettle();
      }
      final failedOffset = position().pixels;
      source.loginState = PixivLoginStatus.signedOut;
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(find.text('重新登录'), findsOneWidget);
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(find.text('已取消 Pixiv 登录'), findsOneWidget);
      expect(source.personalRequests, hasLength(3));
      source.nextLoginState = PixivLoginStatus.signedIn;
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(source.personalRequests.last, (
        PixivFeedKind.bookmarks,
        PixivVisibility.private,
        2,
        '302',
      ));
      expect(position().pixels, closeTo(failedOffset, 1));

      await openPersonal('我的关注');
      expect(source.personalRequests.last, (
        PixivFeedKind.following,
        PixivVisibility.public,
        1,
        '302',
      ));
      final artist = find.byKey(const ValueKey('artist-1'));
      await tester.tap(artist);
      await tester.pumpAndSettle();
      expect(source.feedRequests.last, (PixivFeedKind.author, '1', 1));
      await tester.tap(find.byTooltip('返回关注'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('artist-1')), findsOneWidget);
      expect(source.personalRequests, hasLength(5));

      await openPersonal('我的收藏');
      expect(position().pixels, closeTo(failedOffset, 1));
      owner = '867';
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      await tester.tap(find.text('公开'));
      await tester.pumpAndSettle();
      expect(source.personalRequests.last, (
        PixivFeedKind.bookmarks,
        PixivVisibility.public,
        1,
        '867',
      ));

      source
        ..pagesNeedLogin = true
        ..loginState = PixivLoginStatus.signedOut;
      await tester.tap(find.byKey(const ValueKey('work-hit-867-public-1-0')));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      final beforeReturn = source.personalRequests.length;
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      expect(source.personalRequests.length, beforeReturn + 1);
      expect(
        find.byKey(const ValueKey('work-hit-867-public-1-0')),
        findsOneWidget,
      );
    },
  );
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
    await tester.tap(find.text('下载全部'));
    await tester.pumpAndSettle();
    expect(source.downloadedId, work.id);
    expect(source.downloadedDirectory, destination);
    expect(source.downloadPages, [null]);
    expect(find.textContaining('原图已保存'), findsOneWidget);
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

  testWidgets(
    'Pixiv feeds restore scroll and keep results on request failure',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      (String, int)? failure;
      final source = _FixtureSource()
        ..feedResponse = (query, page) {
          if ((query, page) == failure) throw const PixivException('连接中断');
          if (query == '空结果') return (works: <PixivWork>[], more: false);
          return (
            works: List.generate(24, (index) {
              final number = (page - 1) * 23 + index;
              return PixivWork(
                id: '$query-$number',
                title: '$query 作品 $number',
                author: work.author,
                width: 500,
                height: 720 - index * 8,
                pageCount: work.pageCount,
                cover: work.cover,
              );
            }),
            more: page < 2,
          );
        };
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;

      position().jumpTo(position().maxScrollExtent);
      await tester.pumpAndSettle();
      // Masonry estimates the extent until the final row is laid out.
      position().jumpTo(position().maxScrollExtent);
      await tester.pumpAndSettle();
      final beforeAppend = position().pixels;
      failure = ('', 2);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(find.text('连接中断'), findsOneWidget);
      await tester.tap(find.byTooltip('下载队列'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('下载队列'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(beforeAppend, 1));
      expect(find.byKey(const ValueKey('work-hit--23')), findsOneWidget);

      failure = null;
      await tester.tap(find.text('重试加载更多'));
      await tester.pumpAndSettle();
      expect(source.requests, [('', 1), ('', 2), ('', 2)]);
      expect(find.byKey(const ValueKey('work-hit--23')), findsOneWidget);
      // Locate the same page-two work independently of column count and tile density.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('work-hit--32')),
        180,
        scrollable: find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      final dailyOffset = position().pixels;
      expect(dailyOffset, greaterThan(beforeAppend));
      expect(find.byKey(const ValueKey('work-hit--32')), findsOneWidget);

      failure = ('', 1);
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(dailyOffset, 1));
      expect(find.text('重试刷新'), findsOneWidget);
      expect(find.byKey(const ValueKey('work-hit--32')), findsOneWidget);

      Future<void> submit(String value) async {
        await tester.enterText(find.byType(TextField), value);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      await submit('初音ミク');
      position().jumpTo(340);
      await tester.pumpAndSettle();
      final searchOffset = position().pixels;
      await tester.tap(find.text('返回日榜'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(dailyOffset, 1));
      expect(find.text('重试刷新'), findsOneWidget);
      await tester.tap(find.text('返回搜索'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(searchOffset, 1));
      await tester.tap(find.text('本地图库'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pixiv'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(searchOffset, 1));
      expect(source.requests, [
        ('', 1),
        ('', 2),
        ('', 2),
        ('', 1),
        ('初音ミク', 1),
      ]);

      for (final reference in [work.url, work.id]) {
        await submit(reference);
        expect(find.text('1 / 3'), findsOneWidget);
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('2 / 3'), findsOneWidget);
        await tester.tap(find.byTooltip('返回图库'));
        await tester.pumpAndSettle();
        expect(position().pixels, closeTo(searchOffset, 1));
      }
      await submit('https://www.pixiv.net/users/12345');
      expect(find.text('请输入 Pixiv 作品链接或作品 ID。'), findsOneWidget);
      expect(position().pixels, closeTo(searchOffset, 1));
      expect(source.artworkRequests, [
        work.url,
        work.id,
        'https://www.pixiv.net/users/12345',
      ]);
      expect(source.pageRequests, [work.id, work.id]);

      await tester.tap(find.text('返回日榜'));
      await tester.pumpAndSettle();
      failure = null;
      await tester.tap(find.text('重试刷新'));
      await tester.pumpAndSettle();
      expect(source.requests.last, ('', 1));
      expect(find.text('重试刷新'), findsNothing);

      await submit('空结果');
      expect(find.text('没有找到作品'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    },
  );

  testWidgets(
    'Author, tag and similar work paging return to the same artwork and rank position',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()
        ..feedResponse = (query, page) => (
          works: List.generate(
            36,
            (index) => PixivWork(
              id: '$query-$page-$index',
              title: '作品 $page-$index',
              author: work.author,
              authorId: work.authorId,
              tags: work.tags,
              width: 500,
              height: 670 - index * 5,
              pageCount: 3,
              cover: work.cover,
            ),
          ),
          more: page == 1,
        );
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;

      Future<void> goTo(double offset) async {
        position().jumpTo(offset);
        await tester.pumpAndSettle();
      }

      await goTo(500);
      final dailyOffset = position().pixels;
      await _chooseRanking(tester, '周榜');
      expect(find.text('Pixiv 周榜'), findsOneWidget);
      expect(position().pixels, 0);
      await goTo(950);
      final weeklyOffset = position().pixels;
      await _chooseRanking(tester, '日榜');
      expect(position().pixels, closeTo(dailyOffset, 1));
      await _chooseRanking(tester, '周榜');
      expect(position().pixels, closeTo(weeklyOffset, 1));
      expect(source.feedRequests, [
        (PixivFeedKind.daily, '', 1),
        (PixivFeedKind.weekly, '', 1),
      ]);

      final card = find
          .byWidgetPredicate(
            (widget) =>
                widget is InkWell &&
                widget.key.toString().contains('work-hit-'),
          )
          .hitTestable()
          .first;
      await tester.tap(card);
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      final originalId = source.pageRequests.single;

      for (final target in [
        (
          label: work.author,
          title: '作者 · ${work.author}',
          kind: PixivFeedKind.author,
          query: work.authorId,
        ),
        (
          label: '#${work.tags.single}',
          title: '标签 · ${work.tags.single}',
          kind: PixivFeedKind.tag,
          query: work.tags.single,
        ),
      ]) {
        await tester.tap(find.text(target.label));
        await tester.pumpAndSettle();
        expect(find.text(target.title), findsOneWidget);
        expect(source.feedRequests.last, (target.kind, target.query, 1));
        await goTo(position().maxScrollExtent);
        await goTo(position().maxScrollExtent);
        await tester.tap(find.text('加载更多'));
        await tester.pumpAndSettle();
        expect(source.feedRequests.last, (target.kind, target.query, 2));
        await tester.tap(find.byTooltip('返回作品'));
        await tester.pumpAndSettle();
        expect(find.text('2 / 3'), findsOneWidget);
        expect(source.pageRequests, [originalId]);
      }
      await tester.tap(find.text('相似作品'));
      await tester.pumpAndSettle();
      expect(source.feedRequests.last, (PixivFeedKind.similar, originalId, 1));
      await goTo(position().maxScrollExtent);
      await goTo(position().maxScrollExtent);
      source.failSimilarPage = true;
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(find.text('重试加载更多'), findsOneWidget);
      expect(card, findsOneWidget);
      source.failSimilarPage = false;
      await tester.tap(find.text('重试加载更多'));
      await tester.pumpAndSettle();
      expect(source.feedRequests.last, (PixivFeedKind.similar, originalId, 2));
      await goTo(position().maxScrollExtent);
      await goTo(position().maxScrollExtent);
      expect(find.text('已看完相似作品'), findsOneWidget);
      final relatedOffset = position().pixels;
      await tester.tap(card);
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开大图'));
      await tester.pumpAndSettle();
      expect(source.pageRequests, hasLength(2));
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(relatedOffset, 1));
      await tester.tap(find.byTooltip('返回作品'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      expect(find.text('Pixiv 周榜'), findsOneWidget);
      expect(position().pixels, closeTo(weeklyOffset, 1));
      expect(source.loginChecks, 1);
      expect(source.feedRequests, hasLength(9));
    },
  );

  testWidgets(
    'Thumbnail selection and a retryable download stay independent of browsing',
    (tester) async {
      tester.view.physicalSize = const Size(1240, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _FixtureSource()..downloadAttempt = Completer<String>();
      await tester.pumpWidget(
        PixureApp(
          source: source,
          localLibrary: source,
          layouts: GalleryLayouts(),
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byType(TextField);
      await tester.enterText(field, work.id);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip('跳到第 3 页'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      await tester.tap(find.text('下载原图'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载当前页'));
      await tester.pumpAndSettle();
      expect(source.downloadPages, [2]);
      expect(find.textContaining('正在下载'), findsOneWidget);

      await tester.tap(find.byTooltip('上一页'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('返回图库'));
      await tester.pumpAndSettle();
      await _chooseRanking(tester, '周榜');
      expect(source.feedRequests.last, (PixivFeedKind.weekly, '', 1));
      expect(find.textContaining('正在下载'), findsOneWidget);

      source.downloadAttempt!.completeError(const PixivException('连接中断'));
      await tester.pumpAndSettle();
      expect(find.text('连接中断'), findsOneWidget);
      await tester.tap(find.byTooltip('下载队列'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('下载队列'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      source.downloadAttempt = null;
      await tester.tap(find.text('重试下载'));
      await tester.pumpAndSettle();
      expect(source.downloadPages, [2, 2]);
      expect(find.textContaining('原图已保存'), findsOneWidget);
      expect(find.textContaining('1/1 页'), findsOneWidget);
      expect(find.text('Pixiv 周榜'), findsOneWidget);
    },
  );
}
