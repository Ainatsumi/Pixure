import 'package:material_ui/material_ui.dart';

import 'src/gallery.dart';
import 'src/search_preferences.dart';
import 'src/download_queue.dart';
import 'src/gallery_layouts.dart';
import 'src/local_library.dart';
import 'src/pixiv_history.dart';
import 'src/pixiv_source.dart';
import 'src/python_pixiv.dart';

Future<void> main() async {
  final bridge = PythonPixiv();
  final layouts = await GalleryLayouts.load();
  final history = await PixivHistory.load();
  runApp(
    PixureApp(
      source: bridge,
      localLibrary: bridge,
      layouts: layouts,
      history: history,
      preferences: await SearchPreferences.load(),
      downloads: await DownloadQueue.load(bridge),
    ),
  );
}

class PixureApp extends StatelessWidget {
  const PixureApp({
    required this.source,
    required this.localLibrary,
    required this.layouts,
    this.history,
    this.preferences,
    this.downloads,
    super.key,
  });

  final PixivSource source;
  final LocalLibrary localLibrary;
  final GalleryLayouts layouts;
  final PixivHistory? history;
  final SearchPreferences? preferences;
  final DownloadQueue? downloads;

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: layouts, builder: (context, _) => _app());

  Widget _app() {
    final accent = const [
      Color(0xffc5a3ff),
      Color(0xffffa4bd),
      Color(0xff83dcdf),
    ][layouts.accent];
    final palette =
        ColorScheme.fromSeed(
          brightness: Brightness.dark,
          seedColor: accent,
          surface: const Color(0xff100f19),
        ).copyWith(
          primary: accent,
          onPrimary: const Color(0xff24143b),
          surfaceContainer: const Color(0xff191824),
          surfaceContainerHigh: const Color(0xff211f30),
          outlineVariant: const Color(0xff312e42),
        );
    final theme = ThemeData(
      colorScheme: palette,
      scaffoldBackgroundColor: palette.surface,
      fontFamily: 'Microsoft YaHei UI',
      fontFamilyFallback: const ['Segoe UI'],
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.surfaceContainerHigh,
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
      ),
    );
    return MaterialApp(
      title: 'Pixure',
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: GalleryHome(
        source: source,
        localLibrary: localLibrary,
        layouts: layouts,
        history: history,
        preferences: preferences,
        downloads: downloads,
      ),
    );
  }
}
