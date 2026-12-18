import 'gallery_entry.dart';
import 'operation_cancellation.dart';

class LocalImage extends GalleryEntry {
  const LocalImage({
    required this.path,
    required this.title,
    required this.width,
    required this.height,
    required this.revision,
    this.staticPreview = false,
    this.previewError,
  });

  factory LocalImage.fromJson(Map<String, dynamic> json) => LocalImage(
    path: json['path'] as String,
    title: json['title'] as String,
    width: json['width'] as int,
    height: json['height'] as int,
    revision: json['revision'] as String,
    staticPreview: json['staticPreview'] == true,
    previewError: json['previewError'] as String?,
  );

  final String path;
  final String revision;
  final bool staticPreview;
  final String? previewError;

  @override
  String get id => path;
  @override
  String get subtitle => previewError != null
      ? '无法预览'
      : staticPreview
      ? '静态预览'
      : '';
  @override
  final String title;
  @override
  final int width;
  @override
  final int height;
}

abstract interface class DuplicateSource {
  Future<List<List<String>>> duplicates(
    String first,
    String second,
    OperationCancellation cancellation,
  );
}

abstract interface class LocalLibrary {
  Future<void> scanFolder(
    String path, {
    required void Function(List<LocalImage>) onBatch,
    required OperationCancellation cancellation,
  });

  /// A null edge requests the full, orientation-corrected image.
  Future<String> localPreview(
    LocalImage image,
    int? maxEdge, {
    OperationCancellation? cancellation,
  });
}
