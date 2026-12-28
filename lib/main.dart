import 'dart:async';
import 'dart:ui' show FontVariation;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'ai.dart' show geminiMessenger;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/translations.dart' show FlutterQuillLocalizations;

import 'io.dart' show Platform;
import 'web_init.dart';
import 'package:pdfrx/src/web/pdf_js_configuration.dart';

import 'package:quick_actions/quick_actions.dart';


import 'doc_screen.dart';
import 'sheet_screen.dart';
import 'slides_screen.dart';
import 'prefs.dart';
import 'more_features.dart' show PenSettings;
import 'editor_screen.dart';
import 'extras.dart';
import 'smart_ink.dart';
import 'library_screen.dart';
import 'storage.dart';
import 'german_tools.dart';
import 'report.dart';
import 'reading_modes.dart';
import 'v33_tools.dart' show WeeklyNotice;
import 'v34_tools.dart' show DailyQuestion, GuidelineUpdates;
import 'sync.dart';

/// File passati all'avvio (Windows: "Apri con" / doppio clic su un PDF).
List<String> startupFiles = [];

Future<void> main(List<String> args) async {
  // Finestra del pubblico sul secondo schermo (presentazione su Windows)
  if (args.contains('--folio-present')) {
    WidgetsFlutterBinding.ensureInitialized();
    String arg(String k) => args.firstWhere((a) => a.startsWith('--$k='), orElse: () => '').split('=').skip(1).join('=');
    runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: AudienceScreen(port: int.tryParse(arg('port')) ?? 0, deckId: arg('deck')),
    ));
    return;
  }
  startupFiles = args.where((a) {
    final l = a.toLowerCase();
    return l.endsWith('.pdf') || l.endsWith('.docx') || l.endsWith('.xlsx') || l.endsWith('.xlsm') || l.endsWith('.pptx') || l.endsWith('.csv');
  }).toList();
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    await initWebFs(); // iPhone/Safari: file salvati nel browser
    final b = Uri.base.resolve('pdfjs/');
    PdfJsConfiguration.configuration = PdfJsConfiguration(
      pdfJsSrc: b.resolve('pdf.min.mjs').toString(),
      workerSrc: b.resolve('pdf.worker.min.mjs').toString(),
      cMapUrl: b.resolve('cmaps/').toString(),
      cMapPacked: true,
      standardFontDataUrl: b.resolve('standard_fonts/').toString(),
    );
  }
  SystemChrome.setEnabledSystemUIMode(Platform.isAndroid ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  AppLifecycleListener(onResume: AppPrefs.applySystemUi);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
  ));
  AppPrefs.load();
  ProblemReport.install();
  ReadingMode.load();
  PenSettings.load();
  Timer.periodic(const Duration(minutes: 5), (_) => AppPrefs.version.value++);
  runApp(const AppStudio());
  SyncService.instance.init();
  if (kIsWeb) return; // sul web niente backup settimanale, scorciatoie e notifiche
  Timer(const Duration(minutes: 2), () => SyncService.instance.weeklyBackup());
  _setupShortcuts();
  StudyReminder.refresh();
  // parola del giorno: riprogrammo i prossimi 7 giorni con parole nuove
  Storage.instance.loadSettings().then((st) {
    if (st['wotd'] == true) GermanTools.scheduleWordOfDay();
    if (st['weeklyNotice'] == true) WeeklyNotice.schedule(true);
    if (st['dq'] == true) DailyQuestion.schedule();
    Future.delayed(const Duration(seconds: 20), GuidelineUpdates.autoCheck);
  });
}

final GlobalKey<NavigatorState> appNavigator = GlobalKey<NavigatorState>();

/// Tenendo premuta l'icona dell'app: "Nota rapida".
void _setupShortcuts() {
  if (!Platform.isAndroid) return;
  const ch = MethodChannel('app_studio/launch');
  ch.setMethodCallHandler((call) async {
    if (call.method == 'action') await _handleLaunch('${call.arguments}');
  });
  ch.invokeMethod<String>('takeAction').then((a) {
    if (a != null) _handleLaunch(a);
  }).catchError((_) {});
  const qa = QuickActions();
  qa.initialize((type) async {
    if (type != 'quick_note') return;
    final (nb, page) = await Storage.instance.quickNotePage();
    // aspetta che l'app sia pronta
    for (var i = 0; i < 40 && appNavigator.currentState == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    appNavigator.currentState?.push(MaterialPageRoute(
        builder: (_) => EditorScreen(notebookId: nb.id, initialPage: page)));
  });
  qa.setShortcutItems(const [
    ShortcutItem(type: 'quick_note', localizedTitle: 'Nota rapida', icon: 'ic_launcher'),
  ]);
}

/// Dal widget nella schermata Home: apre l'ultimo quaderno usato.
Future<void> _handleLaunch(String action) async {
  if (action != 'open_last' && action != 'record_last') return;
  final record = action == 'record_last';
  for (var i = 0; i < 60 && appNavigator.currentState == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  final metas = (await Storage.instance.list()).where((m) => !record || (!m.isDoc && !m.isSheet && !m.isSlides && m.kind != 'folder')).toList();
  if (metas.isEmpty) return;
  metas.sort((a, b) => b.updated.compareTo(a.updated));
  final m = metas.first;
  final ctx = appNavigator.currentContext;
  if (ctx == null || !ctx.mounted) return;
  if (m.locked) {
    final nb = await Storage.instance.load(m.id);
    if (!ctx.mounted || !await NotebookLock.unlock(ctx, nb)) return;
  }
  appNavigator.currentState?.push(MaterialPageRoute(
      builder: (_) => m.isDoc
          ? DocScreen(notebookId: m.id)
          : m.isSheet
              ? SheetScreen(notebookId: m.id)
              : m.isSlides
                  ? SlidesScreen(notebookId: m.id)
                  : EditorScreen(notebookId: m.id, autoRecord: record)));
}

/// Avvio separato per la nota rapida dalla schermata di blocco (Android):
/// mostra solo una pagina nuova, senza accesso agli altri quaderni.
@pragma('vm:entry-point')
Future<void> quickNoteMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final (nb, page) = await Storage.instance.quickNotePage();
  runApp(AppStudio(home: EditorScreen(notebookId: nb.id, initialPage: page, restricted: true)));
  SyncService.instance.init();
}

/// Palette "inchiostro e ottone": carta avorio, blu inchiostro, accenti ottone.
class AppColors {
  static const ink = Color(0xFF1B2A4A);
  static const brass = Color(0xFFB08D57);
  static const brassLight = Color(0xFFD4B47E);
  static const ivory = Color(0xFFF4F1EA);
  static const night = Color(0xFF0F1115);
  static const deskLight = Color(0xFFE7E2D8);
  static const deskDark = Color(0xFF0B0C10);
}

/// Stile di testo con il peso reso dal font variabile.
TextStyle font(double size, double weight,
        {String? family, Color? color, double? height, double spacing = 0}) =>
    TextStyle(
      fontFamily: family ?? (AppPrefs.readableFont ? 'Atkinson' : 'Jakarta'),
      fontSize: size,
      fontWeight: FontWeight.values[((weight / 100).round() - 1).clamp(0, 8)],
      fontVariations: [FontVariation('wght', weight)],
      color: color,
      height: height,
      letterSpacing: spacing,
    );

/// Titoli eleganti in serif.
TextStyle display(double size, {Color? color, double weight = 560}) =>
    font(size, weight, family: 'Fraunces', color: color, height: 1.08, spacing: -0.5);

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final base = ColorScheme.fromSeed(seedColor: AppColors.ink, brightness: b);
  final onSurface = dark ? const Color(0xFFECE7DD) : const Color(0xFF1A1F2B);
  final scheme = base.copyWith(
    primary: dark ? AppColors.brassLight : AppColors.ink,
    onPrimary: dark ? const Color(0xFF1A1405) : Colors.white,
    primaryContainer: dark ? const Color(0xFF3A3020) : const Color(0xFFE3E7F1),
    onPrimaryContainer: dark ? AppColors.brassLight : AppColors.ink,
    secondary: AppColors.brass,
    tertiary: AppColors.brass,
    surface: dark ? AppColors.night : AppColors.ivory,
    onSurface: onSurface,
    onSurfaceVariant: dark ? const Color(0xFF9EA3AD) : const Color(0xFF6B6F78),
    surfaceContainerLowest: dark ? const Color(0xFF15181E) : Colors.white,
    surfaceContainerLow: dark ? const Color(0xFF181B22) : const Color(0xFFFBF9F4),
    surfaceContainer: dark ? const Color(0xFF1C2028) : const Color(0xFFF0ECE3),
    surfaceContainerHigh: dark ? const Color(0xFF22262F) : const Color(0xFFEAE5DB),
    surfaceContainerHighest: dark ? const Color(0xFF2A2F39) : const Color(0xFFE2DCD0),
    outlineVariant: dark ? const Color(0xFF2E333D) : const Color(0xFFDDD6C8),
  );
  final t = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: b, fontFamily: AppPrefs.readableFont ? 'Atkinson' : 'Jakarta');
  final text = TextTheme(
    displayLarge: display(52, color: onSurface),
    displayMedium: display(42, color: onSurface),
    displaySmall: display(36, color: onSurface),
    headlineLarge: display(30, color: onSurface),
    headlineMedium: display(26, color: onSurface),
    headlineSmall: display(22, color: onSurface),
    titleLarge: font(19, 650, color: onSurface, spacing: -0.2),
    titleMedium: font(16, 650, color: onSurface),
    titleSmall: font(14, 650, color: onSurface),
    bodyLarge: font(16, 420, color: onSurface, height: 1.45),
    bodyMedium: font(14.5, 420, color: onSurface, height: 1.45),
    bodySmall: font(12.5, 450, color: scheme.onSurfaceVariant, height: 1.35),
    labelLarge: font(14, 600, color: onSurface),
    labelMedium: font(12.5, 600, color: onSurface),
    labelSmall: font(11.5, 600, color: onSurface),
  );
  return t.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: text.titleLarge,
      iconTheme: IconThemeData(color: onSurface),
    ),
    cardTheme: CardTheme(
      elevation: 0,
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: scheme.outlineVariant.withOpacity(0.6))),
      margin: EdgeInsets.zero,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: Colors.black.withOpacity(0.45),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
      showDragHandle: true,
      dragHandleColor: scheme.outlineVariant,
    ),
    dialogTheme: DialogTheme(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      titleTextStyle: display(24, color: onSurface),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black38,
      textStyle: text.bodyMedium,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18), side: BorderSide(color: scheme.outlineVariant)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 15),
        textStyle: font(15, 650),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const StadiumBorder(),
        side: BorderSide(color: scheme.outlineVariant),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        textStyle: font(14.5, 600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(textStyle: font(14.5, 600))),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: dark ? AppColors.brassLight : AppColors.ink,
      foregroundColor: dark ? const Color(0xFF1A1405) : Colors.white,
      shape: const StadiumBorder(),
      elevation: 6,
      highlightElevation: 10,
      extendedTextStyle: font(15, 650),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLowest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: scheme.outlineVariant)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: scheme.primary, width: 1.6)),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide(color: scheme.outlineVariant),
      labelStyle: font(13, 600, color: onSurface),
    ),
    tabBarTheme: TabBarTheme(
      labelStyle: font(14, 650),
      unselectedLabelStyle: font(14, 500),
      indicatorColor: scheme.primary,
      labelColor: scheme.primary,
      dividerColor: Colors.transparent,
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: text.titleSmall,
      subtitleTextStyle: text.bodySmall,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2A2F39) : AppColors.ink,
      contentTextStyle: font(14, 500, color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: scheme.primary,
      thumbColor: scheme.primary,
      inactiveTrackColor: scheme.outlineVariant,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant.withOpacity(0.6), space: 1),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
  );
}

class AppStudio extends StatelessWidget {
  const AppStudio({super.key, this.home});
  final Widget? home;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AppPrefs.version,
      builder: (context, _, __) => _app(context),
    );
  }

  Widget _app(BuildContext context) {
    return MaterialApp(
      scaffoldMessengerKey: geminiMessenger,
      title: 'Folio',
      themeMode: AppPrefs.mode,
      builder: (context, child) {
        Widget c = MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear((MediaQuery.of(context).textScaler.scale(1) * AppPrefs.textScale).clamp(0.8, 2.2))),
          child: child ?? const SizedBox(),
        );
        if (AppPrefs.redActive) c = ColorFiltered(colorFilter: const ColorFilter.matrix(AppPrefs.redMatrix), child: c);
        c = RepaintBoundary(key: ProblemReport.shotKey, child: c);
        if (kIsWeb) {
          // iPhone/Mac: l'accesso a Drive dura un'ora; lo rinnovo al primo tocco dopo la scadenza
          c = Listener(
            behavior: HitTestBehavior.translucent,
            onPointerUp: (_) => SyncService.instance.renewDriveOnTap(),
            child: c,
          );
        }
        return c;
      },
      navigatorKey: home == null ? appNavigator : null,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      locale: const Locale('it'),
      supportedLocales: const [Locale('it'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      home: home ?? const LibraryScreen(),
    );
  }
}
