import 'operation_cancellation.dart';

enum NetworkMode {
  system('跟随系统'),
  direct('直连'),
  manual('手动代理');

  const NetworkMode(this.label);
  final String label;

  static NetworkMode fromWire(Object? value) =>
      values.where((mode) => mode.name == value).firstOrNull ?? system;
}

class NetworkRoute {
  const NetworkRoute(this.mode, {this.server, this.recovered = false});

  factory NetworkRoute.fromWire(Map<String, dynamic> wire) => NetworkRoute(
    NetworkMode.fromWire(wire['mode']),
    server: wire['server'] is String ? wire['server'] as String : null,
    recovered: wire['recovered'] == true,
  );

  final NetworkMode mode;
  final String? server;
  final bool recovered;

  static final _address = RegExp(
    r'^(?:http://)?(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\]):[0-9]{1,5}$',
  );

  static bool looksLikeServer(String value) {
    if (value.length > 260 || !_address.hasMatch(value)) return false;
    final port = int.tryParse(value.split(':').last);
    return port != null && port >= 1 && port <= 65535;
  }

  Map<String, dynamic> toWire() => {
    'mode': mode.name,
    if (mode == NetworkMode.manual) 'server': server,
  };
}

enum NetworkTarget {
  pixiv('Pixiv 网页'),
  images('Pixiv 图片服务'),
  github('GitHub 更新源');

  const NetworkTarget(this.label);
  final String label;
}

enum NetworkStatus {
  reachable('可连接'),
  timeout('连接超时'),
  proxyAuth('代理要求认证'),
  proxyError('代理连接失败'),
  tls('TLS 证书或安全连接错误'),
  authentication('目标服务要求认证'),
  httpError('服务已回应，但返回错误'),
  networkError('网络连接失败'),
  unknown('未能判断');

  const NetworkStatus(this.label);
  final String label;
}

class NetworkCheck {
  const NetworkCheck(this.target, this.status, this.elapsedMs, this.httpStatus);

  final NetworkTarget target;
  final NetworkStatus status;
  final int elapsedMs;
  final int? httpStatus;

  static List<NetworkCheck> read(Object? value) {
    if (value is! Map || value['results'] is! List) return const [];
    final byTarget = <NetworkTarget, NetworkCheck>{};
    for (final row in value['results'] as List) {
      if (row is! Map) continue;
      final target = NetworkTarget.values
          .where((t) => t.name == row['service'])
          .firstOrNull;
      if (target == null) continue;
      final status =
          NetworkStatus.values
              .where((s) => s.name == row['status'])
              .firstOrNull ??
          NetworkStatus.unknown;
      final elapsed = row['elapsedMs'];
      final code = row['httpStatus'];
      byTarget[target] = NetworkCheck(
        target,
        status,
        elapsed is int && elapsed >= 0 && elapsed <= 120000 ? elapsed : 0,
        code is int && code >= 100 && code <= 599 ? code : null,
      );
    }
    return [for (final t in NetworkTarget.values) ?byTarget[t]];
  }

  String get summary {
    final code = httpStatus;
    return '${status.label}${code == null ? '' : '（HTTP $code）'} · $elapsedMs ms';
  }
}

abstract interface class NetworkSettingsSource {
  Future<NetworkRoute> networkRoute();
  Future<NetworkRoute> saveNetworkRoute(NetworkRoute route);
  Future<List<NetworkCheck>> checkNetwork(
    NetworkRoute route,
    OperationCancellation cancellation,
  );
}
