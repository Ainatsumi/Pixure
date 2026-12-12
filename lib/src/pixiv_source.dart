import 'gallery_entry.dart';

typedef Json = Map<String, dynamic>;
typedef PixivImageRef = ({String url, String fallback});

class PixivWork extends GalleryEntry {
  const PixivWork({
    required this.id,
    required this.title,
    required this.author,
    required this.width,
    required this.height,
    required this.pageCount,
    required this.cover,
    this.authorId = '',
    this.tags = const [],
    this.thumbnailUrl = '',
  });

  factory PixivWork.fromJson(Json json) {
    final cover = json['cover'] as Json;
    return PixivWork(
      id: json['id'] as String,
      title: json['title'] as String,
      author: json['author'] as String,
      authorId: json['authorId'] as String? ?? '',
      tags: (json['tags'] as List?)?.cast<String>() ?? const [],
      thumbnailUrl: json['thumbnail'] as String? ?? '',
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

  PixivImageRef get thumbnail =>
      thumbnailUrl.isEmpty ? cover : (url: thumbnailUrl, fallback: cover.url);

  String get url => 'https://www.pixiv.net/artworks/$id';
}

typedef PixivBatch = ({List<PixivWork> works, bool more});
typedef PixivArtwork = ({PixivWork work, List<PixivWork> pages});
typedef PixivDiscovery = ({PixivFeedKind kind, String query, String title});
typedef PixivDownloadProgress = ({int done, int total, String? folder});
typedef DownloadProgress = void Function(PixivDownloadProgress progress);

enum PixivFeedKind { daily, weekly, search, author, tag }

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

abstract interface class PixivSource {
  Future<String> downloadRoot();
  Future<PixivLoginStatus> loginStatus();
  Future<PixivLoginStatus> login();
  Future<PixivBatch> works(
    String query,
    int page, {
    required PixivFeedKind kind,
  });
  Future<PixivWork> artwork(String reference);
  Future<PixivArtwork> details(PixivWork work);
  Future<String> image(PixivImageRef image);
  Future<String> download(
    PixivWork work, {
    String? directory,
    int? pageIndex,
    required DownloadProgress onProgress,
  });
  void close();
}

class PixivException implements Exception {
  const PixivException(this.message, {this.code});

  final String message;
  final String? code;
  bool get requiresLogin => code == 'login_required';

  @override
  String toString() => message;
}
