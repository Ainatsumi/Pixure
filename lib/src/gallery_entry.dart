import 'operation_cancellation.dart';

abstract class GalleryEntry {
  const GalleryEntry();

  String get id;
  String get title;
  String get subtitle;
  int get width;
  int get height;
  int get pageCount => 1;

  double get aspect => height > 0 && width > 0 ? width / height : 0.78;
}

typedef GalleryPicture = ({
  Object key,
  Future<String> Function(OperationCancellation, bool) load,
  Future<String> Function(OperationCancellation, bool)? refresh,
});
