import 'package:material_ui/material_ui.dart';

import 'src/gallery.dart';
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
    ),
  );
}

class PixureApp extends StatelessWidget {
  const PixureApp({
    required this.source,
    required this.localLibrary,
    required this.layouts,
    this.history,
    super.key,
  });

  final PixivSource source;
  final LocalLibrary localLibrary;
  final GalleryLayouts layouts;
  final PixivHistory? history;

  @override
  Widget build(BuildContext context) {
    final palette =
        ColorScheme.fromSeed(
          brightness: Brightness.dark,
          seedColor: const Color(0xffab8df6),
          surface: const Color(0xff131118),
        ).copyWith(
          primary: const Color(0xffceb9ff),
          onPrimary: const Color(0xff24143b),
          surfaceContainer: const Color(0xff1d1926),
          surfaceContainerHigh: const Color(0xff262132),
          outlineVariant: const Color(0xff3c314e),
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
          borderRadius: BorderRadius.circular(14),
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
      ),
    );
  }
}
