import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'library_screen.dart';
import 'sync.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const AppStudio());
  SyncService.instance.init();
}

/// Palette dell'app: inchiostro blu profondo su carta calda.
class AppColors {
  static const ink = Color(0xFF1F3A8A);
  static const paperLight = Color(0xFFF5F2EC);
  static const paperDark = Color(0xFF14161A);
  static const deskLight = Color(0xFFE8E4DC);
  static const deskDark = Color(0xFF0E1013);
}

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final base = ColorScheme.fromSeed(seedColor: AppColors.ink, brightness: b);
  final scheme = base.copyWith(
    surface: dark ? AppColors.paperDark : AppColors.paperLight,
    surfaceContainerLowest: dark ? const Color(0xFF101215) : Colors.white,
    surfaceContainerLow: dark ? const Color(0xFF1A1D22) : const Color(0xFFFBF9F5),
    surfaceContainer: dark ? const Color(0xFF1E2127) : const Color(0xFFF0ECE5),
    surfaceContainerHigh: dark ? const Color(0xFF24282F) : const Color(0xFFEAE5DD),
    surfaceContainerHighest: dark ? const Color(0xFF2B3038) : const Color(0xFFE3DED5),
  );
  final t = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: b);
  final text = t.textTheme.copyWith(
    displaySmall: t.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.8),
    headlineMedium: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.6),
    headlineSmall: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4),
    titleLarge: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.2),
    titleMedium: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    titleSmall: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
  );
  return t.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
    ),
    cardTheme: CardTheme(
      elevation: 0,
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      margin: EdgeInsets.zero,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      showDragHandle: true,
    ),
    dialogTheme: DialogTheme(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      shape: const StadiumBorder(),
      elevation: 2,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLowest,
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    sliderTheme: const SliderThemeData(trackHeight: 3),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant.withOpacity(0.5)),
  );
}

class AppStudio extends StatelessWidget {
  const AppStudio({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'App Studio',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      home: const LibraryScreen(),
    );
  }
}
