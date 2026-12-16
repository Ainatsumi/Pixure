typedef PreviewCacheState = ({
  Map<String, int> bytes,
  int limit,
  int count,
  int skipped,
});

abstract interface class PreviewCacheSource {
  Future<PreviewCacheState> previewCache({String? clear, int? limit});
}
