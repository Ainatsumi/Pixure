import 'operation_cancellation.dart';

enum UpdateStatus {
  update,
  current,
  noRelease,
  incomplete;

  static UpdateStatus fromWire(Object? value) =>
      values.where((status) => status.name == value).firstOrNull ?? incomplete;
}

class UpdateCheck {
  const UpdateCheck(this.status, [this.release]);

  factory UpdateCheck.fromWire(Map<String, dynamic> wire) => UpdateCheck(
    UpdateStatus.fromWire(wire['status']),
    wire['release'] is Map<String, dynamic>
        ? UpdateRelease.fromWire(wire['release'] as Map<String, dynamic>)
        : null,
  );

  final UpdateStatus status;
  final UpdateRelease? release;
}

class UpdateRelease {
  const UpdateRelease({
    required this.tag,
    required this.version,
    required this.prerelease,
    required this.notes,
    required this.immutable,
    this.asset,
  });

  factory UpdateRelease.fromWire(Map<String, dynamic> wire) => UpdateRelease(
    tag: wire['tag'] as String,
    version: wire['version'] as String,
    prerelease: wire['prerelease'] == true,
    notes: wire['notes'] as String? ?? '',
    immutable: wire['immutable'] == true,
    asset: wire['asset'] is Map<String, dynamic>
        ? UpdateAsset.fromWire(wire['asset'] as Map<String, dynamic>)
        : null,
  );

  final String tag, version, notes;
  final bool prerelease, immutable;
  final UpdateAsset? asset;
}

class UpdateAsset {
  const UpdateAsset(this.name, this.size, this.checkable);

  factory UpdateAsset.fromWire(Map<String, dynamic> wire) => UpdateAsset(
    wire['name'] as String,
    wire['size'] as int,
    wire['checkable'] == true,
  );

  final String name;
  final int size;
  final bool checkable;
}

typedef UpdateVerification = ({int files, String sha256});

abstract interface class UpdateSource {
  Future<UpdateCheck> checkUpdates(
    String current,
    bool includePreviews,
    OperationCancellation cancellation,
  );

  Future<UpdateVerification> verifyUpdate(
    String tag,
    String localZip,
    OperationCancellation cancellation,
  );
}
