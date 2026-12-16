import 'package:flutter/foundation.dart';

typedef RequestTimings = ({
  double queue,
  double edge,
  double network,
  double total,
});

/// Bounded diagnostics for the settings panel; no titles, URLs, or account IDs.
class LoadingPerformance extends ChangeNotifier {
  LoadingPerformance._();

  static final current = LoadingPerformance._();
  RequestTimings? latestList;
  RequestTimings? latestImage;
  Duration? firstLargeFrame;

  void bridge(String operation, Object? values, {bool foreground = false}) {
    if (values is! Map) return;
    double number(String key) => (values[key] as num?)?.toDouble() ?? 0;
    final entry = (
      queue: number('queueMs'),
      edge: number('edgeMs'),
      network: number('networkMs'),
      total: number('elapsedMs'),
    );
    if (operation == 'works' || operation == 'detail') {
      latestList = entry;
    } else if (operation == 'image' && foreground) {
      latestImage = entry;
    } else {
      return;
    }
    notifyListeners();
  }

  void largeImage(Duration elapsed) {
    firstLargeFrame = elapsed;
    notifyListeners();
  }
}
