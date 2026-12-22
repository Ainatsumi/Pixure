import 'gallery_entry.dart';
import 'operation_cancellation.dart';

typedef DownloadResult = ({String folder, bool allowHistory});
typedef Json = Map<String, dynamic>;
typedef PixivImageRef = ({String url, String fallback});

abstract interface class UgoiraSource {
  Future<({String path, List<int> delays})> animation(
    String id,
    OperationCancellation cancellation, {
    bool refresh = false,
  });
}

class PixivWork extends GalleryEntry {
  const PixivWork({
    required this.id,
    required this.title,
    required this.author,
    required this.width,
    required this.height,
    required this.pageCount,
    required this.cover,
    this.bookmarked,
    this.restricted = false,
    this.animated = false,
    this.preloadEligible = false,
    this.authorId = '',
    this.tags = const [],
    this.thumbnailUrl = '',
    this.originalUrl = '',
  });

  factory PixivWork.fromJson(Json json) {
    final cover = json['cover'] as Json;
    return PixivWork(
      id: json['id'] as String,
      title: json['title'] as String,
      author: json['author'] as String,
      animated: json['animated'] == true,
      preloadEligible: json['preloadEligible'] == true,
      restricted: json['restricted'] == true,
      bookmarked: json['bookmarked'] as bool?,
      authorId: json['authorId'] as String? ?? '',
      tags: (json['tags'] as List?)?.cast<String>() ?? const [],
      thumbnailUrl: json['thumbnail'] as String? ?? '',
      originalUrl: json['original'] as String? ?? '',
      width: json['width'] as int,
      height: json['height'] as int,
      pageCount: json['pageCount'] as int,
      cover: (
        url: cover['url'] as String,
        fallback: cover['fallback'] as String,
      ),
    );
  }

  @override
  final String id;
  @override
  final String title;
  final String author;
  final bool? bookmarked;
  final bool restricted;
  final bool animated;
  // List metadata explicitly marks the work safe for speculative preview.
  final bool preloadEligible;
  bool get privateWork =>
      restricted ||
      tags.any((tag) => const {'R-18', 'R-18G'}.contains(tag.toUpperCase()));
  final String authorId;
  final List<String> tags;
  @override
  String get subtitle => author;
  @override
  final int width;
  @override
  final int height;
  @override
  final int pageCount;
  final PixivImageRef cover;
  final String thumbnailUrl;
  final String originalUrl;

  Json toHistoryJson() => {
    'id': id,
    'title': title,
    'author': author,
    'authorId': authorId,
    'width': width,
    'height': height,
    'pageCount': pageCount,
    'cover': {'url': cover.url, 'fallback': cover.fallback},
    'thumbnail': thumbnailUrl,
    if (animated) 'animated': true,
    'tags': tags,
  };

  PixivImageRef get thumbnail =>
      thumbnailUrl.isEmpty ? cover : (url: thumbnailUrl, fallback: cover.url);

  String get url => 'https://www.pixiv.net/artworks/$id';
}

class PixivArtist extends GalleryEntry {
  const PixivArtist({
    required this.id,
    required this.title,
    required this.avatar,
  });

  factory PixivArtist.fromJson(Json json) => PixivArtist(
    id: json['id'] as String,
    title: json['name'] as String,
    avatar: json['avatar'] as String,
  );

  @override
  final String id;
  @override
  final String title;
  final String avatar;
  @override
  String get subtitle => '';
  @override
  int get width => 1;
  @override
  int get height => 1;
}

typedef ArtistProfile = ({
  PixivArtist artist,
  String bio,
  String? owner,
  bool followed,
});

typedef SimilarBatch = ({List<PixivWork> works, List<String> remaining});
typedef PixivBatch = ({List<PixivWork> works, bool more});
typedef PixivPersonalBatch = ({
  String owner,
  int page,
  List<GalleryEntry> entries,
  bool more,
});
typedef PixivArtwork = ({PixivWork work, List<PixivWork> pages});
typedef PixivBookmark = ({
  String owner,
  String? id,
  PixivVisibility? visibility,
});
typedef PixivDiscovery = ({PixivFeedKind kind, String query, String title});
typedef PixivDownloadProgress = ({int done, int total, String? folder});
typedef DownloadProgress = void Function(PixivDownloadProgress progress);
typedef PixivSearchFilters = ({
  PixivSearchType type,
  DateTime? start,
  DateTime? end,
  bool exactTag,
  bool oldest,
  bool safe,
  bool excludeAI,
  int minWidth,
});

enum PixivSearchType {
  illustrations('插画'),
  manga('漫画'),
  all('插画和漫画');

  const PixivSearchType(this.label);
  final String label;
}

const PixivSearchFilters defaultPixivSearchFilters = (
  type: PixivSearchType.illustrations,
  start: null,
  end: null,
  exactTag: false,
  oldest: false,
  safe: false,
  excludeAI: false,
  minWidth: 0,
);

enum PixivFeedKind {
  daily('日榜'),
  weekly('周榜'),
  monthly('月榜'),
  rookie('新人榜'),
  original('原创榜'),
  male('男性向'),
  female('女性向'),
  ugoira('动图日榜'),
  dailyR18('R-18 日榜', 'daily_r18'),
  weeklyR18('R-18 周榜', 'weekly_r18'),
  maleR18('R-18 男性向', 'male_r18'),
  femaleR18('R-18 女性向', 'female_r18'),
  search,
  author,
  similar,
  tag,
  bookmarks,
  following,
  followUpdates,
  recommendations,
  history;

  const PixivFeedKind([this.rankingLabel, this._restrictedMode]);

  final String? rankingLabel;
  final String? _restrictedMode;
  String get wireName => _restrictedMode ?? name;
  bool get isAgeRestricted => _restrictedMode != null;
  bool get hasPersonalVisibility => this == bookmarks || this == following;
  bool get isPersonal =>
      hasPersonalVisibility || this == followUpdates || this == recommendations;
  bool get needsAccount => isPersonal || isAgeRestricted;
}

enum PixivVisibility {
  public('公开'),
  private('私密');

  const PixivVisibility(this.label);
  final String label;
}

enum PixivLoginStatus {
  signedIn,
  signedOut,
  unknown;

  static PixivLoginStatus fromWire(Object? value) => switch (value) {
    'signed_in' => signedIn,
    'signed_out' => signedOut,
    _ => unknown,
  };
}

abstract interface class AccountSwitcher {
  Future<PixivLoginStatus> switchAccount();
}

abstract interface class PixivSource {
  Future<List<String>> searchTags({
    String? word,
    OperationCancellation? cancellation,
  });
  Future<String> downloadRoot();
  Future<PixivLoginStatus> loginStatus();
  Future<PixivLoginStatus> login();
  Future<ArtistProfile> profile(String author);
  Future<ArtistProfile> setFollow(
    ArtistProfile profile,
    PixivVisibility? visibility,
  );
  Future<SimilarBatch> similar(String work, List<String>? remaining);
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
    PixivSearchFilters filters = defaultPixivSearchFilters,
    OperationCancellation? cancellation,
  });
  Future<PixivPersonalBatch> personal(
    PixivFeedKind kind,
    PixivVisibility visibility,
    int page, {
    String? expectedOwner,
  });
  Future<PixivWork> artwork(
    String reference, {
    OperationCancellation? cancellation,
  });
  Future<PixivArtwork> details(
    PixivWork work, {
    OperationCancellation? cancellation,
  });
  Future<PixivBookmark> bookmark(PixivWork work);
  Future<PixivBookmark> setBookmark(
    PixivWork work,
    PixivBookmark expected,
    PixivVisibility? visibility,
  );
  Future<String> accountId();
  Future<String> image(
    PixivImageRef image, {
    bool refresh = false,
    bool foreground = false,
    OperationCancellation? cancellation,
  });
  Future<DownloadResult> download(
    PixivWork work, {
    String? directory,
    int? pageIndex,
    bool saveCopy = false,
    String nameTemplate = '',
    OperationCancellation? cancellation,
    required DownloadProgress onProgress,
  });
  void close();
}

class PixivException implements Exception {
  const PixivException(this.message, {this.code});

  final String message;
  final String? code;
  bool get requiresLogin => code == 'login_required';
  bool get rankingRestricted => code == 'ranking_restricted';

  @override
  String toString() => message;
}
