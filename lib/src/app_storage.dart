import 'dart:io';

File appStateFile(String name) {
  final environment = Platform.environment;
  final customHome = environment['IMAGE_ORGANIZER_HOME'];
  final localData = environment['LOCALAPPDATA'];
  final home = customHome != null && customHome.isNotEmpty
      ? customHome
      : localData != null
      ? '$localData/ImageOrganizer'
      : '${Directory.systemTemp.path}/Pixure';
  return File('$home/pixure_flutter/$name');
}

Future<void> replaceStateFile(File file, String data) async {
  await file.parent.create(recursive: true);
  final staging = await file.parent.createTemp('.pixure-');
  final saved = File('${staging.path}/${file.uri.pathSegments.last}');
  try {
    await saved.writeAsString(data, flush: true);
    await saved.rename(file.path);
  } finally {
    if (await saved.exists()) await saved.delete();
    await staging.delete();
  }
}
