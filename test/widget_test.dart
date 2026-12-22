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
import 'package:pixure/src/network_route.dart';
import 'package:pixure/src/operation_cancellation.dart';
import 'package:pixure/src/manga_reader.dart';
import 'package:pixure/src/pixiv_history.dart';
import 'package:pixure/src/pixiv_source.dart';
import 'package:pixure/src/update_source.dart';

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
  Completer<PixivWork>? lookup;
  int availablePages = 3;
  List<PixivWork>? detailPages;
  String? downloadedId;
  String? downloadedDirectory;
  final templates = <String>[];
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

  Future<void> Function(
    String directory,
    void Function(List<LocalImage>) onBatch,
    OperationCancellation cancellation,
  )?
  onScan;
  final localPreviews = <(String, int?)>[];

  @override
  Future<void> scanFolder(
    String directory, {
    required void Function(List<LocalImage>) onBatch,
    required OperationCancellation cancellation,
  }) async {
    scanned.add(directory);
    if (onScan case final scan?) {
      await scan(directory, onBatch, cancellation);
      return;
    }
    onBatch([
      LocalImage(
        path: '$directory${Platform.pathSeparator}本地样例.png',
        title: '本地样例.png',
        width: 128,
        height: 192,
        revision: '1',
      ),
    ]);
  }

  @override
  Future<String> localPreview(
    LocalImage image,
    int? maxEdge, {
    OperationCancellation? cancellation,
  }) async {
    localPreviews.add((image.path, maxEdge));
    return File('assets/pixure.png').absolute.path;
  }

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

  final tagRequests = <String?>[];
  Future<List<String>> Function(String)? tagResponse;

  @override
  Future<List<String>> searchTags({
    String? word,
    OperationCancellation? cancellation,
  }) async {
    tagRequests.add(word);
    return word == null
        ? ['热门测试']
        : tagResponse == null
        ? ['在线测试']
        : await tagResponse!(word);
  }

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
    OperationCancellation? cancellation,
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
  Future<PixivWork> artwork(
    String reference, {
    OperationCancellation? cancellation,
  }) async {
    artworkRequests.add(reference);
    if (lookup case final pending?) return pending.future;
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
  Future<PixivArtwork> details(
    PixivWork value, {
    OperationCancellation? cancellation,
  }) async {
    pageRequests.add(value.id);
    if (pagesNeedLogin && loginState != PixivLoginStatus.signedIn) {
      throw const PixivException('Pixiv 要求登录。请登录后重试。', code: 'login_required');
    }
    return (
      work: restrictedDetail
          ? PixivWork.fromJson({...value.toHistoryJson(), 'restricted': true})
          : value,
      pages: detailPages ?? List.filled(availablePages, value),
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
  Future<String> image(
    PixivImageRef image, {
    bool refresh = false,
    bool foreground = false,
    OperationCancellation? cancellation,
  }) async {
    imageRequests.add(image.url);
    return File('assets/pixure.png').absolute.path;
  }

  final imageRequests = <String>[];

  @override
  Future<DownloadResult> download(
    PixivWork value, {
    String? directory,
    int? pageIndex,
    bool saveCopy = false,
    String nameTemplate = '',
    OperationCancellation? cancellation,
    required DownloadProgress onProgress,
  }) async {
    downloadedId = value.id;
    downloadedDirectory = directory;
    templates.add(nameTemplate);
    downloadPages.add(pageIndex);
    final folder = File('downloads/${value.id}').absolute.path;
    final total = pageIndex == null ? value.pageCount : 1;
    final attempt = downloadAttempt;
    onProgress((
      done: attempt == null ? total : 0,
      total: total,
      folder: folder,
    ));
    final saved = attempt == null
        ? folder
        : await (cancellation == null
              ? attempt.future
              : Future.any([
                  attempt.future,
                  cancellation.whenCancelled.then<String>(
                    (_) => throw const PixivException(
                      '测试下载已取消',
                      code: 'cancelled',
                    ),
                  ),
                ]));
    return (folder: saved, allowHistory: !restrictedDetail);
  }
}

Future<void> _chooseRanking(WidgetTester tester, String label) async {
  await tester.tap(find.text('榜单').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).hitTestable());
  await tester.pumpAndSettle();
}

class _WorkNavigationFixture extends _FixtureSource {
  int count = 34;
  int blocked = 12;
  int manga = 13;
  static const _base = 'https://i.pximg.net';
  static const _date = '/img/2026/12/12/12/12/12';

  static String id(int index) => '${400000 + index}';

  PixivWork row(int index, {int page = 0, bool detail = false}) {
    final file = '$_date/${id(index)}_p${page}_master1200.jpg';
    final cropped = '$_base/c/480x960/img-master$file';
    return PixivWork(
      id: id(index),
      title: '导航样例 $index',
      author: '样例作者',
      authorId: '302',
      width: 640,
      height: 640,
      pageCount: index == manga ? 3 : 1,
      tags: index == blocked ? ['fixture-blocked'] : const [],
      cover: (url: detail ? '$_base/img-master$file' : cropped, fallback: ''),
      thumbnailUrl: cropped,
      preloadEligible: true,
    );
  }

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
    OperationCancellation? cancellation,
  }) async {
    feedRequests.add((kind, query, page));
    return (
      works: [
        if (page == 1)
          for (var index = 0; index < count; index++) row(index),
      ],
      more: page == 1,
    );
  }

  @override
  Future<PixivArtwork> details(
    PixivWork work, {
    OperationCancellation? cancellation,
  }) async {
    pageRequests.add(work.id);
    final index = int.parse(work.id) - 400000;
    return (
      work: work,
      pages: [
        for (var page = 0; page < work.pageCount; page++)
          row(index, detail: true, page: page),
      ],
    );
  }
}

class _UpdateFixture extends _FixtureSource implements UpdateSource {
  static const sample = UpdateRelease(
    tag: 'v0.1.0-beta.13',
    version: '0.1.0-beta.13',
    prerelease: true,
    notes: 'Synthetic release notes',
    immutable: false,
    asset: UpdateAsset('Pixure-0.1.0-beta.13-windows-x64.zip', 123456, true),
  );
  final checks = <(String, bool)>[];
  final verifications = <(String, String)>[];
  UpdateCheck report = const UpdateCheck(UpdateStatus.update, sample);
  PixivException? checkError;
  PixivException? verifyError;
  OperationCancellation? lastCheck;
  Completer<UpdateCheck>? pending;

  @override
  Future<UpdateCheck> checkUpdates(
    String current,
    bool includePreviews,
    OperationCancellation cancellation,
  ) async {
    checks.add((current, includePreviews));
    lastCheck = cancellation;
    if (checkError case final error?) throw error;
    if (pending case final wait?) return wait.future;
    return report;
  }

  @override
  Future<UpdateVerification> verifyUpdate(
    String tag,
    String localZip,
    OperationCancellation cancellation,
  ) async {
    verifications.add((tag, localZip));
    if (verifyError case final error?) throw error;
    return (
      files: 17,
      sha256:
          '10a9f77c7e6d5453b459a66f703b7029c40da1e7d8eb435e8a745caaaaabdb01',
    );
  }
}

class _NetworkFixture extends _FixtureSource implements NetworkSettingsSource {
  NetworkRoute stored = const NetworkRoute(NetworkMode.system);
  final drafts = <NetworkRoute>[];
  final saves = <NetworkRoute>[];
  OperationCancellation? lastCheck;
  Completer<List<NetworkCheck>>? wait;
  final checks = const [
    NetworkCheck(NetworkTarget.pixiv, NetworkStatus.reachable, 92, 204),
    NetworkCheck(NetworkTarget.images, NetworkStatus.proxyError, 11, null),
    NetworkCheck(NetworkTarget.github, NetworkStatus.timeout, 5001, null),
  ];

  @override
  Future<NetworkRoute> networkRoute() async => stored;

  @override
  Future<NetworkRoute> saveNetworkRoute(NetworkRoute route) async {
    saves.add(route);
    return stored = route;
  }

  @override
  Future<List<NetworkCheck>> checkNetwork(
    NetworkRoute route,
    OperationCancellation cancellation,
  ) async {
    drafts.add(route);
    lastCheck = cancellation;
    if (wait case final pending?) return pending.future;
    return checks;
  }
}

class _AdjacentFixture extends _FixtureSource {
  static const _base = 'https://i.pximg.net';
  static const _date = '/img/2026/12/01/02/03/04';
  final large = <(String, bool, OperationCancellation?)>[];
  final foregroundGate = Completer<String>();
  Completer<String>? neighborGate;
  static String get _file => File('assets/pixure.png').absolute.path;

  static String _filename(int id) => '$_date/${id}_p0_master1200.jpg';

  static PixivWork _entry(int id, {bool preview = false}) => PixivWork(
    id: '$id',
    title: '邻图样例 $id',
    author: '邻图作者',
    authorId: '11111',
    width: 520,
    height: 550,
    pageCount: 1,
    preloadEligible: true,
    cover: (
      url: '$_base${preview ? '' : '/c/480x960'}/img-master${_filename(id)}',
      fallback: '',
    ),
  );

  @override
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
    OperationCancellation? cancellation,
  }) async => (works: [_entry(1), _entry(2), _entry(3)], more: false);

  @override
  Future<PixivArtwork> details(
    PixivWork work, {
    OperationCancellation? cancellation,
  }) async {
    pageRequests.add(work.id);
    final picture = _entry(int.parse(work.id), preview: true);
    return (
      work: restrictedDetail
          ? PixivWork.fromJson({...picture.toHistoryJson(), 'restricted': true})
          : picture,
      pages: [picture],
    );
  }

  @override
  Future<String> image(
    PixivImageRef image, {
    bool refresh = false,
    bool foreground = false,
    OperationCancellation? cancellation,
  }) async {
    if (!image.url.startsWith('$_base/img-master/')) return _file;
    final id = image.url.split('/').last.split('_').first;
    large.add((id, foreground, cancellation));
    if (id == '2' && foreground) return foregroundGate.future;
    if (id == '3' && !foreground && neighborGate != null) {
      return neighborGate!.future;
    }
    return _file;
  }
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
    GalleryLayouts? alternateLayouts,
  }) async {
    t.view.physicalSize = const Size(1240, 750);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      PixureApp(
        source: src,
        localLibrary: src,
        layouts: alternateLayouts ?? GalleryLayouts(),
        history: history,
        preferences: prefs,
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> submitArtwork(WidgetTester t, String reference) async {
    await t.enterText(find.byType(TextField), reference);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
  }

  Future<void> galleryOpenByCard(WidgetTester t, Finder card) async {
    await t.tap(card.hitTestable().first);
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    await t.tap(find.text('打开大图').hitTestable().first);
    await t.pumpAndSettle();
  }

  Future<void> viewerAltArrow(
    WidgetTester t,
    LogicalKeyboardKey direction,
  ) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await t.sendKeyEvent(direction);
    await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await t.pumpAndSettle();
  }

  testWidgets(
    'viewer moves across visible search works without paging or disturbing the list',
    (t) async {
      final src = _WorkNavigationFixture();
      final history = PixivHistory();
      final prefs = SearchPreferences()..blocked.add('fixture-blocked');
      final layouts = GalleryLayouts();
      await layouts.change(GalleryOption.manualPaging);
      expect(layouts.enabled(GalleryOption.preloadAdjacent), isFalse);
      await start(
        t,
        src,
        history: history,
        prefs: prefs,
        alternateLayouts: layouts,
      );
      await submitArtwork(t, 'search fixture');
      await t.pumpAndSettle();
      final gallery = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      final card = find.byKey(
        ValueKey('work-hit-${_WorkNavigationFixture.id(11)}'),
      );
      await t.scrollUntilVisible(card, 150, scrollable: gallery);
      await t.pumpAndSettle();
      final before = t.state<ScrollableState>(gallery).position.pixels;
      expect(before, greaterThan(0));
      await galleryOpenByCard(t, card);
      expect(src.pageRequests, [_WorkNavigationFixture.id(11)]);

      await t.tap(find.text('下一部作品'));
      await t.pumpAndSettle();
      expect(src.pageRequests, [
        _WorkNavigationFixture.id(11),
        _WorkNavigationFixture.id(13),
      ]);
      expect(find.text('1 / 3'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(src.pageRequests, hasLength(2));
      expect(history.lastPage(_WorkNavigationFixture.id(13)), 1);

      await viewerAltArrow(t, LogicalKeyboardKey.arrowLeft);
      expect(src.pageRequests.last, _WorkNavigationFixture.id(11));
      await viewerAltArrow(t, LogicalKeyboardKey.arrowRight);
      expect(src.pageRequests.last, _WorkNavigationFixture.id(13));
      expect(find.text('2 / 3'), findsOneWidget);
      expect(src.pageRequests, hasLength(4));
      expect(
        history.entries.map((visit) => visit.work.id),
        unorderedEquals([
          _WorkNavigationFixture.id(11),
          _WorkNavigationFixture.id(13),
        ]),
      );

      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(card.hitTestable(), findsOneWidget);
      expect(
        t.state<ScrollableState>(gallery).position.pixels,
        closeTo(before, 1),
      );
      expect(
        src.feedRequests
            .where((record) => record.$1 == PixivFeedKind.search)
            .map((record) => record.$3),
        [1],
      );
    },
  );

  testWidgets(
    'ranking work navigation stops at the loaded edge and keeps immersion',
    (t) async {
      final src = _WorkNavigationFixture()
        ..count = 2
        ..blocked = -1
        ..manga = 1;
      final layouts = GalleryLayouts();
      await layouts.change(GalleryOption.manualPaging);
      await start(t, src, alternateLayouts: layouts);
      await galleryOpenByCard(
        t,
        find.byKey(ValueKey('work-hit-${_WorkNavigationFixture.id(0)}')),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(find.text('下一部作品'), findsNothing);
      await viewerAltArrow(t, LogicalKeyboardKey.arrowRight);
      expect(src.pageRequests, [
        _WorkNavigationFixture.id(0),
        _WorkNavigationFixture.id(1),
      ]);
      expect(find.byTooltip('退出沉浸 (F / Esc)'), findsOneWidget);
      await viewerAltArrow(t, LogicalKeyboardKey.arrowRight);
      expect(src.pageRequests, hasLength(2));
      expect(src.feedRequests.map((record) => record.$3), [1]);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      final next = find
          .ancestor(
            of: find.text('下一部作品'),
            matching: find.byWidgetPredicate((widget) => widget is TextButton),
          )
          .first;
      expect(t.widget<TextButton>(next).onPressed, isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byTooltip('榜单'), findsOneWidget);
    },
  );

  Future<void> openAbout(WidgetTester t) async {
    await t.tap(find.byTooltip('设置').hitTestable().first);
    await t.pumpAndSettle();
    final link = find.widgetWithText(ListTile, '关于');
    await t.ensureVisible(link);
    await t.tap(link);
    await t.pumpAndSettle();
  }

  testWidgets(
    'About only checks on request and can attest a selected ZIP without running it',
    (t) async {
      final calls = <MethodCall>[];
      const desktop = MethodChannel('pixure/desktop');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(desktop, (call) async {
        calls.add(call);
        return switch (call.method) {
          'pixureVersion' => '0.1.0-beta.12+23',
          'pickUpdateZip' => 'C:/synthetic/inert.zip',
          'openPixureRelease' => true,
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(desktop, null));

      final source = _UpdateFixture()
        ..verifyError = const PixivException('fixture', code: 'wrongDigest');
      final layouts = GalleryLayouts();
      await start(t, source, alternateLayouts: layouts);
      await openAbout(t);
      expect(find.text('当前版本：0.1.0-beta.12+23'), findsOneWidget);
      expect(source.checks, isEmpty);
      final previews = find.byKey(const ValueKey('updates-preview'));
      expect(t.widget<SwitchListTile>(previews).value, isFalse);
      await t.tap(previews);
      await t.pumpAndSettle();
      expect(layouts.enabled(GalleryOption.previewUpdates), isTrue);
      expect(source.checks, isEmpty);
      await t.tap(find.text('检查更新'));
      await t.pumpAndSettle();
      expect(source.checks, [('0.1.0-beta.12+23', true)]);
      expect(find.text('Synthetic release notes'), findsOneWidget);

      final verify = find.text('核验本地 ZIP');
      await t.ensureVisible(verify);
      await t.tap(verify);
      await t.pumpAndSettle();
      expect(find.textContaining('SHA-256 与官方 ZIP 不一致'), findsOneWidget);
      expect(source.verifications, [
        ('v0.1.0-beta.13', 'C:/synthetic/inert.zip'),
      ]);

      source.verifyError = null;
      await t.ensureVisible(verify);
      await t.tap(verify);
      await t.pumpAndSettle();
      expect(find.textContaining('17 个文件'), findsOneWidget);

      final download = find.text('在 GitHub 手动下载');
      await t.ensureVisible(download);
      await t.tap(download);
      await t.pumpAndSettle();
      expect(calls.last.method, 'openPixureRelease');
      expect(calls.last.arguments, 'v0.1.0-beta.13');
      expect(calls.map((call) => call.method), [
        'pixureVersion',
        'pickUpdateZip',
        'pickUpdateZip',
        'openPixureRelease',
      ]);
    },
  );

  testWidgets(
    'About retries unavailable updates and closing cancels pending requests',
    (t) async {
      const desktop = MethodChannel('pixure/desktop');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        desktop,
        (call) async => '0.1.0-beta.12+23',
      );
      addTearDown(() => messenger.setMockMethodCallHandler(desktop, null));
      final source = _UpdateFixture()
        ..checkError = const PixivException('fixture');
      await start(t, source);
      await openAbout(t);
      await t.tap(find.text('检查更新'));
      await t.pumpAndSettle();
      expect(find.textContaining('现有版本没有改变'), findsOneWidget);
      expect(find.text('核验本地 ZIP'), findsNothing);
      source.checkError = null;
      source.report = const UpdateCheck(UpdateStatus.current);
      await t.tap(find.text('检查更新'));
      await t.pumpAndSettle();
      expect(find.text('所选通道没有更新版本。'), findsOneWidget);
      expect(source.checks.every((call) => !call.$2), isTrue);

      source.pending = Completer<UpdateCheck>();
      await t.tap(find.text('检查更新'));
      await t.pumpAndSettle();
      expect(source.lastCheck?.cancelled, isFalse);
      await t.tap(find.text('关闭').hitTestable().last);
      await t.pumpAndSettle();
      expect(source.lastCheck?.cancelled, isTrue);
      source.pending!.complete(const UpdateCheck(UpdateStatus.noRelease));
      await t.pumpAndSettle();
      expect(find.text('关于 Pixure'), findsNothing);
    },
  );

  Future<void> openNetwork(WidgetTester t) async {
    final settings = find.byTooltip('设置').hitTestable().first;
    await t.tap(settings);
    await t.pumpAndSettle();
    final tile = find.widgetWithText(ListTile, '网络');
    await t.ensureVisible(tile);
    await t.tap(tile);
    await t.pumpAndSettle();
  }

  testWidgets(
    'network settings test drafts, reject credentials and copy redacted results',
    (t) async {
      final clipboard = <String>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final src = _NetworkFixture()..loginState = PixivLoginStatus.signedIn;
      await start(t, src);
      await openNetwork(t);

      await t.tap(find.byKey(const ValueKey('network-mode')));
      await t.pumpAndSettle();
      await t.tap(find.text('手动代理').last);
      await t.pumpAndSettle();
      final proxy = find.byKey(const ValueKey('network-proxy'));
      final testConnection = find.text('检测连接');
      await t.enterText(
        proxy,
        'http://account:fixture-password@private.test:8080',
      );
      await t.ensureVisible(testConnection);
      await t.tap(testConnection);
      await t.pumpAndSettle();
      expect(src.drafts, isEmpty);
      await t.enterText(proxy, 'proxy.private.test:8080');
      await t.ensureVisible(testConnection);
      await t.tap(testConnection);
      await t.pumpAndSettle();
      expect(src.drafts.single.server, 'proxy.private.test:8080');
      expect(src.saves, isEmpty);
      expect(src.stored.mode, NetworkMode.system);
      expect(find.textContaining('代理连接失败'), findsOneWidget);
      expect(find.textContaining('暂时无法验证'), findsNothing);
      expect(find.textContaining('最近已确认：Pixiv 已登录'), findsOneWidget);

      final copy = find.text('复制诊断');
      await t.ensureVisible(copy);
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(clipboard.single, contains('GitHub 更新源'));
      expect(clipboard.single, isNot(contains('proxy.private.test')));
      expect(clipboard.single, isNot(contains('fixture-password')));

      await t.tap(find.text('保存网络设置'));
      await t.pumpAndSettle();
      expect(src.stored.mode, NetworkMode.manual);
      final restore = find.text('恢复默认');
      await t.ensureVisible(restore);
      await t.tap(restore);
      await t.pumpAndSettle();
      expect(src.stored.mode, NetworkMode.system);
      expect(src.stored.server, isNull);
      expect(src.loginChecks, 1);
    },
  );

  testWidgets(
    'closing network settings cancels diagnostics without changing login or settings',
    (t) async {
      final src = _NetworkFixture()..wait = Completer<List<NetworkCheck>>();
      await start(t, src);
      await openNetwork(t);
      final testConnection = find.text('检测连接');
      await t.ensureVisible(testConnection);
      await t.tap(testConnection);
      await t.pumpAndSettle();
      expect(src.lastCheck?.cancelled, isFalse);
      await t.tap(find.text('关闭').hitTestable().last);
      await t.pumpAndSettle();
      expect(src.lastCheck?.cancelled, isTrue);
      src.wait!.complete(src.checks);
      await t.pumpAndSettle();
      expect(find.text('网络'), findsNothing);
      expect(src.saves, isEmpty);
      expect(src.loginChecks, 1);
    },
  );

  Future<void> openNeighbor(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('work-hit-2')).hitTestable().first);
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    await t.tap(find.text('打开大图').hitTestable().first);
    await t.pumpAndSettle();
  }

  Future<void> releaseNeighborFrame(
    WidgetTester t,
    _AdjacentFixture src,
  ) async {
    if (!src.foregroundGate.isCompleted) {
      src.foregroundGate.complete(_AdjacentFixture._file);
    }
    await t.pumpAndSettle();
    final viewImage = find
        .descendant(
          of: find.byKey(const ValueKey('artwork-viewport')),
          matching: find.byType(Image),
        )
        .first;
    // In Flutter's fake clock explicitly deliver the decoder's frame. The
    // Windows smoke also exercises actual file decoding and painting.
    t.widget<Image>(viewImage).frameBuilder!(
      t.element(viewImage),
      const SizedBox.shrink(),
      0,
      false,
    );
    t.binding.scheduleFrame();
    await t.pump();
  }

  testWidgets(
    'gallery opt-in waits for the visible frame and cancels on return',
    (t) async {
      final src = _AdjacentFixture()..neighborGate = Completer<String>();
      final layout = GalleryLayouts();
      final history = PixivHistory();
      await start(t, src, history: history, alternateLayouts: layout);
      await t.tap(find.byTooltip('设置').hitTestable());
      await t.pumpAndSettle();
      final option = find.widgetWithText(SwitchListTile, '预加载相邻作品');
      expect(t.widget<SwitchListTile>(option).value, isFalse);
      await t.ensureVisible(option);
      await t.tap(option);
      await t.pumpAndSettle();
      expect(layout.enabled(GalleryOption.preloadAdjacent), isTrue);
      await t.tap(find.text('完成'));
      await t.pumpAndSettle();
      await openNeighbor(t);

      await t.pump(const Duration(seconds: 1));
      expect(src.large.map((request) => (request.$1, request.$2)), [
        ('2', true),
      ]);
      await releaseNeighborFrame(t, src);
      await t.pump(const Duration(milliseconds: 500));
      expect(src.large.map((request) => (request.$1, request.$2)), [
        ('2', true),
        ('3', false),
      ]);
      final active = src.large.last.$3!;
      expect(active.cancelled, isFalse);
      expect(src.pageRequests, ['2']);
      expect(history.entries.map((visit) => visit.work.id), ['2']);

      await t.tap(find.byTooltip('返回图库'));
      await t.pumpAndSettle();
      expect(active.cancelled, isTrue);
      src.neighborGate!.complete(_AdjacentFixture._file);
      await t.pump(const Duration(seconds: 1));
      expect(src.large, hasLength(2));
    },
  );

  testWidgets(
    'gallery does not preload with opt-in off or hidden restricted detail',
    (t) async {
      final src = _AdjacentFixture();
      final layout = GalleryLayouts();
      final history = PixivHistory();
      await start(t, src, history: history, alternateLayouts: layout);
      await openNeighbor(t);
      await releaseNeighborFrame(t, src);
      await t.pump(const Duration(milliseconds: 500));
      expect(src.large.every((request) => request.$2), isTrue);

      await t.tap(find.byTooltip('返回图库'));
      await t.pumpAndSettle();
      await layout.change(GalleryOption.preloadAdjacent);
      src.restrictedDetail = true;
      await openNeighbor(t);
      await releaseNeighborFrame(t, src);
      await t.pump(const Duration(milliseconds: 500));
      expect(src.large.every((request) => request.$2), isTrue);
      expect(src.pageRequests, ['2', '2']);
    },
  );

  test(
    'Batch deduplicates and persists naming and non-private successes',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/queue.json');
      final src = _FixtureSource();
      final queue = await DownloadQueue.load(src, storage: file);
      addTearDown(queue.dispose);
      queue.setTemplate('{id}_{page}');
      expect(queue.addBatch([work, work], dir.path, record: true), 1);
      queue.setTemplate('{title}_{page}');
      expect(
        queue.addBatch(
          [work],
          Directory('${dir.path}/private').path,
          record: false,
        ),
        1,
      );
      final done = Completer<void>();
      queue.addListener(() {
        if (queue.current == null && !done.isCompleted) done.complete();
      });
      await done.future.timeout(const Duration(seconds: 5));
      await queue.flushed;
      final restored = await DownloadQueue.load(src, storage: file);
      addTearDown(restored.dispose);
      expect(src.templates, ['{id}_{page}', '{title}_{page}']);
      expect(restored.template, '{title}_{page}');
      expect(restored.history.single.matches(work.author), isTrue);
      expect(restored.history.single.id, work.id);
      expect(restored.tasks, isEmpty);
      restored.clearHistory();
      await restored.flushed;
      expect(restored.history, isEmpty);
    },
  );

  testWidgets('Personal center reopens a saved page and counts opens only', (
    t,
  ) async {
    final history = PixivHistory();
    final src = _FixtureSource()..loginState = PixivLoginStatus.signedIn;
    await start(t, src, history: history);
    await submitArtwork(t, work.id);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('加入稍后再看'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    expect(history.library.current!.visits, 1);
    expect(history.library.current!.later[work.id]!.page, 1);
    await t.tap(find.byTooltip('返回图库'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('个人中心').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('作者资料'), findsOneWidget);
    expect(find.textContaining('Pixiv ID  302'), findsOneWidget);
    await t.tap(find.textContaining('续看第 2 页').hitTestable());
    await t.pumpAndSettle();
    expect(history.library.current!.visits, 2);
    expect(history.lastPage(work.id), 1);
    await t.tap(find.byTooltip('移出稍后再看'));
    await t.pumpAndSettle();
    expect(history.library.current!.later, isEmpty);
  });

  testWidgets('Private browsing ignores statistics and watch later', (t) async {
    final history = PixivHistory();
    await start(t, _FixtureSource(), history: history);
    await t.tap(find.text('登录 Pixiv').hitTestable().first);
    await t.pumpAndSettle();
    await t.tap(find.text('私密浏览').hitTestable());
    await t.pumpAndSettle();
    await submitArtwork(t, work.id);
    await t.pumpAndSettle();
    expect(history.library.current!.visits, 0);
    expect(find.byTooltip('加入稍后再看'), findsNothing);
  });

  testWidgets(
    'Local suggestions show immediately before a slow online result',
    (t) async {
      final response = Completer<List<String>>();
      final src = _FixtureSource()..tagResponse = (_) => response.future;
      final prefs = SearchPreferences()
        ..online = true
        ..history.add('初音绘画')
        ..blocked.add('隐藏候选');
      await start(t, src, prefs: prefs);
      final input = find.byType(TextField);
      await t.enterText(input, '初音');
      await t.pump();
      expect(find.text('初音绘画').hitTestable(), findsOneWidget);
      expect(find.text('初音ミク').hitTestable(), findsOneWidget);
      expect(find.text('在线联想会将输入词发送到 Pixiv'), findsOneWidget);
      expect(src.tagRequests, isEmpty);
      await t.pump(const Duration(milliseconds: 350));
      expect(src.tagRequests, ['初音']);
      expect(find.text('初音ミク').hitTestable(), findsOneWidget);
      response.complete(['初音ミク', '隐藏候选', '初音联想', '初音']);
      await t.pumpAndSettle();
      expect(find.text('初音ミク'), findsOneWidget);
      expect(find.text('隐藏候选'), findsNothing);
      expect(find.text('初音联想').hitTestable(), findsOneWidget);
      expect(
        t.getTopLeft(find.text('初音ミク')).dy,
        lessThan(t.getTopLeft(find.text('初音联想')).dy),
      );
      await t.tap(find.text('初音联想'));
      await t.pumpAndSettle();
      expect(src.searchRequests.single.$1, '初音联想');
    },
  );

  testWidgets('Suggestion revisions reject edited-back or disabled requests', (
    t,
  ) async {
    final first = Completer<List<String>>();
    final next = Completer<List<String>>();
    final src = _FixtureSource();
    final prefs = SearchPreferences()..online = true;
    src.tagResponse = (_) =>
        src.tagRequests.length == 1 ? first.future : next.future;
    await start(t, src, prefs: prefs);
    final input = find.byType(TextField);
    await t.enterText(input, '初音');
    await t.pump(const Duration(milliseconds: 350));
    await t.enterText(input, '星空');
    await t.enterText(input, '初音');
    first.complete(['失效旧候选']);
    await t.pump(const Duration(milliseconds: 350));
    expect(src.tagRequests, ['初音', '初音']);
    expect(find.text('失效旧候选'), findsNothing);
    await t.tap(find.widgetWithText(SwitchListTile, 'Pixiv 在线联想'));
    await t.pump();
    next.complete(['关闭后的候选']);
    await t.pumpAndSettle();
    expect(prefs.online, isFalse);
    expect(find.text('关闭后的候选'), findsNothing);
    expect(find.text('初音ミク').hitTestable(), findsOneWidget);
    await t.enterText(input, '风景');
    await t.pump(const Duration(milliseconds: 500));
    expect(src.tagRequests, ['初音', '初音']);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(src.searchRequests.single.$1, '风景');
  });

  testWidgets(
    'Online suggestions opt in and ignore composition, IDs and URLs',
    (t) async {
      final src = _FixtureSource()..tagResponse = (_) async => ['远端候选'];
      final prefs = SearchPreferences();
      await start(t, src, prefs: prefs);
      final input = find.byType(TextField);
      await t.enterText(input, '初音');
      await t.pump(const Duration(milliseconds: 500));
      expect(src.tagRequests, isEmpty);
      expect(find.text('初音ミク').hitTestable(), findsOneWidget);
      await t.tap(find.widgetWithText(SwitchListTile, 'Pixiv 在线联想'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      expect(src.tagRequests, ['初音']);
      await t.enterText(input, work.id);
      await t.pump(const Duration(milliseconds: 500));
      await t.enterText(input, work.url);
      await t.pump(const Duration(milliseconds: 500));
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '测试',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(src.tagRequests, ['初音']);
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '测试',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await t.pump(const Duration(milliseconds: 350));
      expect(src.tagRequests, ['初音', '测试']);
    },
  );

  testWidgets('Cursor motion does not re-query and Enter respects selection', (
    t,
  ) async {
    final online = Completer<List<String>>();
    final src = _FixtureSource()..tagResponse = (_) => online.future;
    final prefs = SearchPreferences()..online = true;
    await start(t, src, prefs: prefs);
    final input = find.byType(TextField);
    await t.enterText(input, '初音');
    await t.pump(const Duration(milliseconds: 350));
    t.widget<TextField>(input).controller!.selection =
        const TextSelection.collapsed(offset: 1);
    await t.pump(const Duration(milliseconds: 500));
    expect(src.tagRequests, ['初音']);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    online.complete(['初音远端']);
    await t.pumpAndSettle();
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(src.searchRequests.single.$1, '初音ミク');
  });

  testWidgets('Failed suggestions preserve local candidates', (t) async {
    final src = _FixtureSource()
      ..tagResponse = (_) async => throw const PixivException('联想失败');
    final prefs = SearchPreferences()..online = true;
    await start(t, src, prefs: prefs);
    final input = find.byType(TextField);
    await t.enterText(input, '初音');
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(find.text('初音ミク').hitTestable(), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(src.searchRequests.single.$1, '初音');
  });

  for (final width in [420, 480, 540, 640, 820]) {
    testWidgets('Narrow window ${width}px search, view, download and return', (
      t,
    ) async {
      final src = _FixtureSource();
      await start(t, src);
      final input = find.byType(TextField);
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        t.view.devicePixelRatio = scale;
        t.view.physicalSize = Size(width * scale, 480 * scale);
        await t.pumpAndSettle();
        expect(t.getSize(input).width, greaterThanOrEqualTo(220));
        final keyword = '窄窗 ${width}px $scale';
        await t.enterText(input, keyword);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pumpAndSettle();
        expect(src.searchRequests.last.$1, keyword);
        final card = find.byKey(ValueKey('work-hit-${work.id}'));
        await t.ensureVisible(card);
        await t.tap(card.hitTestable());
        await t.pump(kDoubleTapTimeout);
        await t.pumpAndSettle();
        await t.tap(find.text('打开大图').hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        await t.tap(find.byTooltip('下一页').hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.text('下载原图').hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.textContaining('下载当前页 · 第').hitTestable());
        await t.pumpAndSettle();
        expect(src.downloadPages.last, isNotNull);
        await t.tap(find.byTooltip('返回图库').hitTestable());
        await t.pumpAndSettle();
        expect(find.text('搜索 · $keyword'), findsOneWidget);
      }
      expect(src.downloadPages, hasLength(4));
    });
  }

  testWidgets('Narrow window retains filter, login and save location actions', (
    t,
  ) async {
    final src = _FixtureSource();
    await start(t, src);
    t.view.devicePixelRatio = 1.5;
    t.view.physicalSize = const Size(630, 720);
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('搜索筛选').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('应用筛选').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();

    final controls = find.byTooltip('账号与原图保存位置');
    await t.tap(controls);
    await t.pumpAndSettle();
    expect(find.text('在 Edge 登录').hitTestable(), findsOneWidget);
    await t.tap(find.text('原图保存位置').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('原图保存位置'), findsOneWidget);
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(t.widget<TextField>(field).controller!.text, isNotEmpty);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Narrow window resize preserves typing and the suggestion anchor',
    (t) async {
      final src = _FixtureSource();
      await start(t, src);
      final input = find.byType(TextField);
      await t.enterText(input, '初音');
      await t.pumpAndSettle();
      for (final width in [420.0, 820.0, 1240.0]) {
        t.view.physicalSize = Size(width * 1.5, 720);
        t.view.devicePixelRatio = 1.5;
        await t.pumpAndSettle();
        final candidate = find.text('初音ミク').hitTestable();
        expect(candidate, findsOneWidget);
        expect(
          t.getTopLeft(candidate).dy,
          greaterThan(t.getBottomLeft(input).dy),
        );
        expect(t.getTopRight(candidate).dx, lessThan(width));
        expect(t.widget<TextField>(input).controller!.text, '初音');
        expect(t.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      }
      expect(src.tagRequests, isEmpty);
      await t.tap(find.text('初音ミク').hitTestable());
      await t.pumpAndSettle();
      expect(src.searchRequests.single.$1, '初音ミク');
    },
  );

  testWidgets('Narrow window keeps both options for a download conflict', (
    t,
  ) async {
    final src = _FixtureSource()..downloadAttempt = Completer<String>();
    await start(t, src);
    t.view.physicalSize = const Size(630, 720);
    t.view.devicePixelRatio = 1.5;
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), work.id);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    await t.tap(find.text('下载原图').hitTestable());
    await t.pumpAndSettle();
    await t.tap(find.textContaining('下载当前页 · 第').hitTestable());
    await t.pumpAndSettle();
    src.downloadAttempt!.completeError(
      const PixivException('源文件同名冲突', code: 'exists'),
    );
    await t.pumpAndSettle();
    final actions = find.byTooltip('下载操作').hitTestable();
    await t.tap(actions);
    await t.pumpAndSettle();
    expect(find.text('另存副本').hitTestable(), findsOneWidget);
    expect(find.text('重新核验').hitTestable(), findsOneWidget);
    expect(find.text('下载队列 · 1').hitTestable(), findsOneWidget);
    src.downloadAttempt = null;
    await t.tap(find.text('重新核验').hitTestable());
    await t.pumpAndSettle();
    expect(src.downloadPages, [0, 0]);
  });

  test(
    'Launch preferences retain only the explicitly saved default directory',
    () async {
      final scratch = await Directory.systemTemp.createTemp('pixure-layout-');
      addTearDown(() => scratch.delete(recursive: true));
      final path = File('${scratch.path}/layouts.json');
      final layouts = await GalleryLayouts.load(storage: path);
      expect(layouts.downloadDirectory, isNull);
      await layouts.setDownloadDirectory(scratch.path);
      await layouts.change(GalleryOption.manualPaging);
      final loaded = await GalleryLayouts.load(storage: path);
      expect(loaded.downloadDirectory, scratch.path);
      expect(loaded.enabled(GalleryOption.manualPaging), isTrue);
      await loaded.setDownloadDirectory(null);
      expect(
        (await GalleryLayouts.load(storage: path)).downloadDirectory,
        isNull,
      );
    },
  );

  test('Download overlap, stop and destination changes do not affect unrelated tasks', () async {
    final source = _FixtureSource()..downloadAttempt = Completer<String>();
    final queue = DownloadQueue(source);
    addTearDown(queue.dispose);
    final common = Directory('queue-default').absolute.path;
    final other = Directory('queue-other').absolute.path;
    queue.systemDirectory = common;
    expect(queue.add(work, null, 0), isTrue);
    expect(queue.add(work, common, null), isFalse);
    expect(queue.add(work, other, null), isTrue);
    await Future<void>.delayed(Duration.zero);
    final first = queue.tasks[0];
    final second = queue.tasks[1];
    expect(queue.current, first);
    queue.pause(second);
    expect(second.state, DownloadState.paused);
    queue.pause(first);
    expect(first.state, DownloadState.pausing);
    await Future<void>.delayed(Duration.zero);
    expect(first.state, DownloadState.paused);
    expect(queue.current, isNull);
    expect(queue.relocate(first, other), isFalse);
    queue.cancel(second);
    expect(queue.tasks, [first]);
    expect(queue.relocate(first, other), isTrue);
    queue.retry(first);
    await Future<void>.delayed(Duration.zero);
    expect(source.downloadedDirectory, other);
    expect(source.downloadPages, [0, 0]);
    queue.cancel(first);
    expect(first.state, DownloadState.cancelling);
    await Future<void>.delayed(Duration.zero);
    expect(queue.tasks, isEmpty);
    expect(queue.current, isNull);
  });

  testWidgets(
    'Download folder picker separates a remembered and temporary directory',
    (t) async {
      final src = _FixtureSource();
      final layouts = GalleryLayouts();
      final channel = const MethodChannel('pixure/desktop');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var selected = Directory('remembered').absolute.path;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickDownloadFolder');
        return selected;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      t.view.physicalSize = const Size(1240, 750);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        PixureApp(source: src, localLibrary: src, layouts: layouts),
      );
      await t.pumpAndSettle();
      Future<void> click(Finder finder) async {
        await t.tap(finder.hitTestable().first);
        await t.pumpAndSettle();
      }

      await click(find.byTooltip('原图保存位置'));
      await click(find.byTooltip('选择保存文件夹'));
      await click(find.text('设为默认保存位置'));
      await click(find.text('保存'));
      final remembered = selected;
      expect(layouts.downloadDirectory, remembered);
      selected = Directory('temporary').absolute.path;
      await click(find.byTooltip('原图保存位置'));
      await click(find.byTooltip('选择保存文件夹'));
      await click(find.text('保存'));
      expect(layouts.downloadDirectory, remembered);
      await submitArtwork(t, work.id);
      await t.pumpAndSettle();
      await click(find.text('下载原图'));
      await click(find.text('下载当前页 · 第 1 页'));
      expect(src.downloadedDirectory, selected);
    },
  );

  testWidgets(
    'Local scans stream batches, cancel stale work and retain failed-rescan results',
    (t) async {
      final src = _FixtureSource();
      final picker = const MethodChannel('pixure/desktop');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final a = Directory('round-a').absolute.path;
      final b = Directory('round-b').absolute.path;
      var selected = a;
      messenger.setMockMethodCallHandler(picker, (call) async => selected);
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

      final batches = <void Function(List<LocalImage>)>[];
      final stops = <OperationCancellation>[];
      final ends = <Completer<void>>[];
      src.onScan = (directory, onBatch, cancellation) {
        batches.add(onBatch);
        stops.add(cancellation);
        final end = Completer<void>();
        ends.add(end);
        return end.future;
      };
      LocalImage entry(String folder, String name) => LocalImage(
        path: '$folder${Platform.pathSeparator}$name',
        title: name,
        width: 800,
        height: 400,
        revision: '1',
      );
      Future<void> click(Finder item) async {
        await t.tap(item.hitTestable().first);
        await t.pump();
      }

      await start(t, src);
      await click(find.byTooltip('本地图库'));
      await click(find.text('打开文件夹'));
      batches[0]([entry(a, 'a-first.png')]);
      await t.pump();
      expect(find.text('a-first.png'), findsOneWidget);
      expect(find.text('扫描中 · 已读取 1 张'), findsOneWidget);

      selected = b;
      await click(find.text('打开文件夹'));
      expect(stops[0].cancelled, isTrue);
      batches[0]([entry(a, 'a-stale.png')]);
      ends[0].complete();
      batches[1]([entry(b, 'b-first.png')]);
      await t.pump();
      expect(find.text('a-stale.png'), findsNothing);
      expect(find.text('a-first.png'), findsNothing);
      expect(find.text('b-first.png'), findsOneWidget);
      ends[1].complete();
      await t.pumpAndSettle();

      await click(find.byTooltip('刷新'));
      batches[2]([entry(b, 'b-incomplete.png')]);
      await t.pump();
      expect(find.text('b-first.png'), findsOneWidget);
      expect(find.text('b-incomplete.png'), findsNothing);
      ends[2].completeError(const PixivException('模拟读取失败'));
      await t.pumpAndSettle();
      expect(find.textContaining('重扫失败，已保留上次结果'), findsOneWidget);
      expect(find.text('b-first.png'), findsOneWidget);

      await click(find.byTooltip('刷新'));
      await click(find.text('取消扫描'));
      expect(stops[3].cancelled, isTrue);
      ends[3].complete();
      await t.pumpAndSettle();
      expect(find.text('已取消重扫，保留上次结果'), findsOneWidget);
      expect(find.text('b-first.png'), findsOneWidget);
    },
  );

  testWidgets(
    'Local image reports static GIF and loads full pixels on demand',
    (t) async {
      final src = _FixtureSource();
      final channel = const MethodChannel('pixure/desktop');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final folder = Directory('local-raw').absolute.path;
      final path = '$folder${Platform.pathSeparator}two-frames.gif';
      messenger.setMockMethodCallHandler(channel, (_) async => folder);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      src.onScan = (_, batch, _) async => batch([
        LocalImage(
          path: path,
          title: 'two-frames.gif',
          width: 2600,
          height: 1400,
          revision: '1',
          staticPreview: true,
        ),
      ]);
      await start(t, src);
      await t.tap(find.byTooltip('本地图库').hitTestable());
      await t.pumpAndSettle();
      await t.tap(find.text('打开文件夹').hitTestable().first);
      await t.pumpAndSettle();
      expect(find.text('静态预览'), findsOneWidget);
      await t.tap(find.byKey(ValueKey('work-hit-$path')).hitTestable());
      await t.pump(kDoubleTapTimeout);
      await t.pumpAndSettle();
      await t.tap(find.text('打开大图').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('2600 × 1400 px · 静态预览'), findsOneWidget);
      expect(src.localPreviews, isNot(contains((path, null))));
      await t.sendKeyEvent(LogicalKeyboardKey.digit1);
      await t.pumpAndSettle();
      expect(src.localPreviews, contains((path, null)));
      expect(find.text('原始像素 1:1'), findsOneWidget);
    },
  );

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
              load: (_, _) async => path,
              refresh: (_, _) async {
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

  test('Final download rating overrides an unrestricted list entry', () async {
    final src = _FixtureSource()..restrictedDetail = true;
    final queue = DownloadQueue(src);
    addTearDown(queue.dispose);
    final done = Completer<void>();
    queue.addListener(() {
      if (queue.tasks.isNotEmpty && queue.current == null && !done.isCompleted) {
        done.complete();
      }
    });
    queue.addBatch([work], null, record: true);
    await done.future.timeout(const Duration(seconds: 5));
    expect(queue.tasks.single.state, DownloadState.saved);
    expect(queue.history, isEmpty);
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

  testWidgets('Unsubmitted edits invalidate a direct lookup even if undone', (
    t,
  ) async {
    final src = _FixtureSource()..lookup = Completer<PixivWork>();
    await start(t, src);
    final field = find.byType(TextField);
    await submitArtwork(t, work.id);
    expect(t.widget<TextField>(field).decoration!.suffixIcon, isNotNull);
    await t.enterText(field, '猫');
    await t.pump();
    expect(t.widget<TextField>(field).decoration!.suffixIcon, isNull);
    await t.enterText(field, work.id);
    src.lookup!.complete(work);
    await t.pumpAndSettle();
    expect(src.pageRequests, isEmpty);
    expect(t.widget<TextField>(field).controller!.text, work.id);
  });

  testWidgets('Stale login errors leave new input and account alone', (
    t,
  ) async {
    final src = _FixtureSource()
      ..loginState = PixivLoginStatus.signedIn
      ..lookup = Completer<PixivWork>();
    await start(t, src);
    await submitArtwork(t, work.url);
    await t.enterText(find.byType(TextField), '猫');
    src.lookup!.completeError(
      const PixivException('旧请求过期', code: 'login_required'),
    );
    await t.pumpAndSettle();
    expect(find.text('旧请求过期'), findsNothing);
    expect(find.text('已登录 Pixiv'), findsOneWidget);
    expect(find.text('猫'), findsOneWidget);
    expect(src.pageRequests, isEmpty);
  });

  testWidgets('Only the newest direct lookup can open a viewer', (t) async {
    final first = Completer<PixivWork>();
    final src = _FixtureSource()..lookup = first;
    await start(t, src);
    await submitArtwork(t, work.id);
    src.lookup = Completer<PixivWork>();
    await submitArtwork(t, work.url);
    first.complete(work);
    await t.pump();
    expect(src.pageRequests, isEmpty);
    expect(
      t.widget<TextField>(find.byType(TextField)).decoration!.suffixIcon,
      isNotNull,
    );
    src.lookup!.complete(work);
    await t.pumpAndSettle();
    expect(src.pageRequests, [work.id]);
    expect(find.text('1 / 3'), findsOneWidget);
  });

  testWidgets('Retry cannot revive a lookup after editing the field', (
    t,
  ) async {
    final src = _FixtureSource()..lookup = Completer<PixivWork>();
    await start(t, src);
    await submitArtwork(t, work.id);
    src.lookup!.completeError(const PixivException('连接失败'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '猫');
    await t.tap(find.text('重试').hitTestable());
    await t.pumpAndSettle();
    expect(src.artworkRequests, [work.id]);
    expect(find.text('猫'), findsOneWidget);
  });

  testWidgets('A temporarily shorter page list cannot reset reading progress', (
    t,
  ) async {
    final src = _FixtureSource()..availablePages = 2;
    final history = PixivHistory();
    await history.record(work, 2);
    await start(t, src, history: history);
    await submitArtwork(t, work.id);
    await t.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(history.lastPage(work.id), 2);
    await t.tap(find.byTooltip('返回图库'));
    await t.pumpAndSettle();
    src.availablePages = 3;
    await submitArtwork(t, work.url);
    await t.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await t.tap(find.byTooltip('上一页'));
    await t.pumpAndSettle();
    expect(history.lastPage(work.id), 1);
  });

  testWidgets(
    'A restricted detail neither reads nor updates existing progress',
    (t) async {
      final src = _FixtureSource()..restrictedDetail = true;
      final history = PixivHistory();
      await history.record(work, 2);
      await start(t, src, history: history);
      await submitArtwork(t, work.id);
      await t.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      await t.tap(find.byTooltip('下一页'));
      await t.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(history.lastPage(work.id), 2);
    },
  );

  testWidgets('An unedited failed lookup can still be retried', (t) async {
    final src = _FixtureSource()..lookup = Completer<PixivWork>();
    await start(t, src);
    await submitArtwork(t, work.id);
    src.lookup!.completeError(const PixivException('连接失败'));
    await t.pumpAndSettle();
    src.lookup = null;
    await t.tap(find.text('重试').hitTestable());
    await t.pumpAndSettle();
    expect(src.artworkRequests, [work.id, work.id]);
    expect(find.text('1 / 3'), findsOneWidget);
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
  PixivWork testPage(int number, int width, int height) => PixivWork.fromJson({
    ...work.toHistoryJson(),
    'width': width,
    'height': height,
    'cover': {'url': 'preview-$number', 'fallback': ''},
    'original': 'original-$number',
  });

  testWidgets('Immersive mode keeps the same artwork and zoomed center', (
    t,
  ) async {
    final src = _FixtureSource();
    final history = PixivHistory();
    await start(t, src, history: history);
    t.view.physicalSize = const Size(1230, 720);
    t.view.devicePixelRatio = 1.5;
    await t.pumpAndSettle();
    await submitArtwork(t, work.id);
    await t.pumpAndSettle();
    expect(find.text('相似作品'), findsNothing);
    await t.tap(find.byTooltip('展开作品信息'));
    await t.pumpAndSettle();
    expect(find.text('相似作品'), findsOneWidget);
    await t.tap(find.byTooltip('收起作品信息'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    final image = find.byType(InteractiveViewer);
    final widgetState = t.state(image);
    final zoom = t.widget<InteractiveViewer>(image).transformationController!;
    final bounds = t.getSize(image);
    const pixels = Size(500, 650);
    void setCenter() {
      final center = bounds.center(Offset.zero);
      zoom.value = Matrix4.identity()
        ..translateByDouble(-center.dx + 35, -center.dy - 20, 0, 1)
        ..scaleByDouble(2, 2, 2, 1);
    }

    Offset relativeCenter() {
      final viewport = t.getSize(image);
      final center = viewport.center(Offset.zero);
      final shift = zoom.toScene(center) - center;
      final fit = applyBoxFit(BoxFit.contain, pixels, viewport).destination;
      return Offset(shift.dx / fit.width, shift.dy / fit.height);
    }

    setCenter();
    await t.pumpAndSettle();
    final anchor = relativeCenter();
    await t.tap(find.byTooltip('沉浸看图 (F)'));
    await t.pumpAndSettle();
    expect(t.state(image), same(widgetState));
    expect(t.getSize(image).height, greaterThan(bounds.height + 120));
    expect(find.byTooltip('跳到第 2 页'), findsNothing);
    expect(find.byTooltip('返回图库'), findsNothing);
    expect(find.byTooltip('退出沉浸 (F / Esc)'), findsOneWidget);
    expect(relativeCenter().dx, closeTo(anchor.dx, .001));
    expect(relativeCenter().dy, closeTo(anchor.dy, .001));
    expect(history.lastPage(work.id), 1);

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(relativeCenter().dx, closeTo(anchor.dx, .001));
    expect(relativeCenter().dy, closeTo(anchor.dy, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('退出沉浸 (F / Esc)'));
    await t.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(history.lastPage(work.id), 2);
  });

  testWidgets(
    'Continuous reading preserves its offset in an 820 × 480 window',
    (t) async {
      final src = _FixtureSource();
      final history = PixivHistory();
      await start(t, src, history: history);
      t.view.physicalSize = const Size(820, 480);
      await t.pumpAndSettle();
      await submitArtwork(t, work.id);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('连续阅读 (M)'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('跳到第 2 页'));
      await t.pumpAndSettle();
      final reader = find.byType(MangaReader);
      ScrollPosition position() => t
          .state<ScrollableState>(
            find.descendant(of: reader, matching: find.byType(Scrollable)),
          )
          .position;
      position().jumpTo(position().pixels + 130);
      await t.pumpAndSettle();
      final before = position().pixels;
      final readingHeight = t.getSize(reader).height;
      expect(find.text('2 / 3'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(position().pixels, closeTo(before, .25));
      expect(t.getSize(reader).height, greaterThan(readingHeight + 120));
      expect(history.lastPage(work.id), 1);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(position().pixels, closeTo(before, .25));
      expect(find.text('2 / 3'), findsOneWidget);
    },
  );

  testWidgets('Page dimensions and native pixels distinguish the fit scale', (
    t,
  ) async {
    final src = _FixtureSource()
      ..detailPages = [
        testPage(1, 240, 320),
        testPage(2, 1400, 1000),
        testPage(3, 820, 1130),
      ];
    await start(t, src);
    t.view.physicalSize = const Size(1230, 720);
    t.view.devicePixelRatio = 1.5;
    await t.pumpAndSettle();
    await submitArtwork(t, work.id);
    await t.pumpAndSettle();
    expect(find.text('240 × 320 px'), findsOneWidget);
    expect(find.text('适应窗口'), findsOneWidget);
    final image = find.byType(InteractiveViewer);
    double renderedScale(Size pixels) =>
        t
            .widget<InteractiveViewer>(image)
            .transformationController!
            .value
            .getMaxScaleOnAxis() *
        applyBoxFit(
          BoxFit.contain,
          pixels,
          t.getSize(image),
        ).destination.width /
        pixels.width *
        t.view.devicePixelRatio;
    await t.tap(find.byTooltip('原始像素 1:1 (1)'));
    await t.pumpAndSettle();
    expect(src.imageRequests, contains('original-1'));
    expect(find.text('原始像素 1:1'), findsOneWidget);
    expect(renderedScale(const Size(240, 320)), closeTo(1, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pumpAndSettle();
    expect(renderedScale(const Size(240, 320)), closeTo(1, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    expect(find.text('1400 × 1000 px'), findsOneWidget);
    expect(find.text('240 × 320 px'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.digit1);
    await t.pumpAndSettle();
    expect(src.imageRequests, contains('original-2'));
    expect(renderedScale(const Size(1400, 1000)), closeTo(1, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.digit0);
    await t.pumpAndSettle();
    expect(find.text('适应窗口'), findsOneWidget);
    expect(renderedScale(const Size(1400, 1000)), isNot(closeTo(1, .001)));
  });

  testWidgets(
    'Continuous download names the dominant page and freezes no stale target',
    (t) async {
      final src = _FixtureSource()
        ..detailPages = [
          testPage(1, 400, 520),
          testPage(2, 800, 950),
          testPage(3, 1200, 720),
        ];
      await start(t, src);
      t.view.physicalSize = const Size(820, 480);
      await t.pumpAndSettle();
      await submitArtwork(t, work.id);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('连续阅读 (M)'));
      await t.pumpAndSettle();
      final reader = find.byType(MangaReader);
      final scroll = t
          .state<ScrollableState>(
            find.descendant(of: reader, matching: find.byType(Scrollable)),
          )
          .position;
      final width = t.getSize(reader).width - 32;
      final firstToSecond = width * 520 / 400 + 8;
      scroll.jumpTo(firstToSecond - 25);
      await t.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text('800 × 950 px'), findsOneWidget);
      await t.tap(find.text('下载原图'));
      await t.pumpAndSettle();
      expect(find.text('下载当前页 · 第 2 页'), findsOneWidget);
      scroll.jumpTo(firstToSecond + width * 950 / 800 + 8);
      await t.pumpAndSettle();
      expect(find.text('下载当前页 · 第 2 页'), findsNothing);
      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.text('1200 × 720 px'), findsOneWidget);
      await t.tap(find.text('下载原图'));
      await t.pumpAndSettle();
      await t.tap(find.text('下载当前页 · 第 3 页'));
      await t.pumpAndSettle();
      expect(src.downloadPages, [2]);
    },
  );

  testWidgets(
    'A partially loaded multi-page work still offers page-specific download',
    (t) async {
      final src = _FixtureSource()..availablePages = 1;
      await start(t, src);
      await submitArtwork(t, work.id);
      await t.pumpAndSettle();
      await t.tap(find.text('下载原图'));
      await t.pumpAndSettle();
      await t.tap(find.text('下载当前页 · 第 1 页'));
      await t.pumpAndSettle();
      expect(src.downloadPages, [0]);
    },
  );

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
      expect(find.text('适应窗口'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.pumpAndSettle();
      expect(find.text('适应窗口'), findsOneWidget);
      await click('下一页');
      await click('连续阅读 (M)');
      expect(find.text('2 / 3'), findsOneWidget);
      await click('跳到第 3 页');
      expect(find.text('3 / 3'), findsOneWidget);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(find.byType(Scaffold).last),
          scrollDelta: const Offset(0, -430),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.tap(find.text('下载原图'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('下载当前页 · 第'));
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
    expect((await SearchPreferences.load(file: file)).online, isFalse);
    await file.writeAsString('{"history":["猫"]}');
    expect((await SearchPreferences.load(file: file)).online, isFalse);
    final prefs = SearchPreferences(file)..online = true;
    prefs.blocked.add('示例标签');
    await prefs.record('猫');
    await prefs.record('花');
    await prefs.record('猫');
    final loaded = await SearchPreferences.load(file: file);
    expect(loaded.history, ['猫', '花']);
    expect(loaded.online, isTrue);
    expect(loaded.hidden(PixivWork.fromJson(work.toHistoryJson())), isTrue);
    loaded.history.clear();
    loaded.online = false;
    await loaded.save();
    final reset = await SearchPreferences.load(file: file);
    expect(reset.history, isEmpty);
    expect(reset.online, isFalse);
  });

  testWidgets('Discover tags, unblock a full hidden page and manage history', (
    tester,
  ) async {
    final source = _FixtureSource();
    final prefs = SearchPreferences()
      ..online = true
      ..blocked.add('示例标签');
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
      final separate = Directory('${dir.path}/separate').path;
      expect(queue.add(work, dir.path, 1), isFalse);
      expect(queue.add(work, separate, 1), isTrue);
      expect(queue.add(work, separate, 2), isTrue);
      await queue.flushed;
      expect(source.downloadPages, [null]);
      final restored = await DownloadQueue.load(source, storage: file);
      expect(restored.tasks.map((t) => t.pageIndex), [null, 1, 2]);
      expect(
        restored.tasks.every((t) => t.state == DownloadState.paused),
        isTrue,
      );
      expect(restored.tasks.map((t) => t.directory), [
        dir.path,
        separate,
        separate,
      ]);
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

  testWidgets('Rank, search, URL, ID and history resume the same page', (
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

    await openWork();
    expect(find.text('3 / 3'), findsOneWidget);
    await click('返回图库');
    await tester.enterText(find.byType(TextField), '风景');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await openWork();
    expect(find.text('3 / 3'), findsOneWidget);
    await click('返回图库');
    for (final reference in [work.url, work.id]) {
      await submitArtwork(tester, reference);
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      await click('返回图库');
      expect(find.text('风景'), findsOneWidget);
      expect(history.entries.single.page, 2);
    }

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
    expect(source.requests, [('', 1), ('风景', 1)]);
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
        if (reference == work.url) {
          expect(find.text('1 / 3'), findsOneWidget);
          await tester.tap(find.byTooltip('下一页'));
          await tester.pumpAndSettle();
        }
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
      await tester.tap(find.textContaining('下载当前页 · 第'));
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
