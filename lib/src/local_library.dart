import 'gallery_entry.dart';

class LocalImage extends GalleryEntry {
  const LocalImage({
    required this.path,
    required this.title,
    required this.width,
    required this.height,
    required this.revision,
  });

  factory LocalImage.fromJson(Map<String, dynamic> json) => LocalImage(
    path: json['path'] as String,
    title: json['title'] as String,
    width: json['width'] as int,
    height: json['height'] as int,
    revision: json['revision'] as String,
  );

  final String path;
  final String revision;

  @override
  String get id => path;
  @override
  String get subtitle => '';
  @override
  final String title;
  @override
  final int width;
  @override
  final int height;
}

abstract interface class LocalLibrary {
  Future<List<LocalImage>> scanFolder(String path);
  Future<String> localPreview(LocalImage image, int maxEdge);
}
