import 'package:material_ui/material_ui.dart';

import 'download_queue.dart';
import 'gallery_entry.dart';
import 'operation_cancellation.dart';
import 'pixiv_history.dart';
import 'pixiv_source.dart';
import 'search_preferences.dart';

class GalleryFeed {
  GalleryFeed(
    this.kind,
    this.title, {
    this.query = '',
    this.searchFilters = defaultPixivSearchFilters,
    this.visibility = PixivVisibility.public,
  });

  final PixivFeedKind kind;
  final String title;
  final String query;
  final PixivSearchFilters searchFilters;
  final PixivVisibility visibility;
  var scroll = ScrollController(keepScrollOffset: false);
  List<GalleryEntry> entries = [];
  OperationCancellation? loadCancellation;
  GalleryEntry? selected;
  ({int page, Object error})? failure;
  List<String>? remainingSimilarIds;
  var page = 0;
  var loading = false;
  var more = false;
  var generation = 0;
  var bookmarkRevision = 0;
  var bookmarkOffsetsChanged = false;
}

typedef GalleryBookmarkChange = ({
  PixivWork work,
  PixivBookmark before,
  PixivBookmark after,
});

class GallerySession extends ChangeNotifier {
  GallerySession(this.history, this.download, this.preferences);
  final SearchPreferences preferences;

  final PixivHistory history;
  final DownloadQueue download;
  bool hideStatus = false;
  bool privateBrowsing = false;
  String? directory;
  PixivLoginStatus? loginStatus;
  var loginCheckId = 0;
  var loginRequired = false;
  var loggingIn = false;
  String? personalOwner;
  var personalVerified = false;
  ArtistProfile? followChange;
  GalleryBookmarkChange? bookmarkChange;
  final knownBookmarks = <String, bool>{};
  var _disposed = false;

  void update(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    download.dispose();
    super.dispose();
  }
}
