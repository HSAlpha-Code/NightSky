import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'curated.dart';
import 'reports.dart';
import 'screens/camera_screen.dart';
import 'settings.dart';
import 'legal_notices.dart';
import 'observing.dart';
import 'screens/events_screen.dart';
import 'screens/sky_view_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerDataLicences();
  await SystemChrome.setPreferredOrientations(ScreenOrientationMode.auto.orientations);
  final page = androidObserving ? await observingChannel.invokeMethod<String>('destination') : null;
  runApp(ProviderScope(child: NightSkyApp(initialPage: page)));
}

class NightSkyApp extends ConsumerWidget {
  const NightSkyApp({super.key, this.initialPage});
  final String? initialPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final restored = ref.watch(settingsRestoredProvider);
    return NightSkyAppShell(
      home: restored.isLoading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _destination(initialPage) ?? const CameraScreen(),
    );
  }
}

/// Theme and app-wide settings (font size, screen orientation) around [home]; separate so
/// tests can use it without the camera.
class NightSkyAppShell extends ConsumerStatefulWidget {
  const NightSkyAppShell({super.key, required this.home});

  final Widget home;

  @override
  ConsumerState<NightSkyAppShell> createState() => _NightSkyAppShellState();
}

class _NightSkyAppShellState extends ConsumerState<NightSkyAppShell> {
  final navigator = GlobalKey<NavigatorState>();
  late final AppLifecycleListener _lifecycle;

  void _checkFeedback() {
    ref.read(feedbackReminderProvider.notifier).onForeground(DateTime.now());
  }

  @override
  void initState() {
    super.initState();
    _checkFeedback();
    _lifecycle = AppLifecycleListener(onResume: _checkFeedback);
    if (androidObserving) {
      observingChannel.setMethodCallHandler((call) async {
        if (call.method == 'destinationReady') await _openPending();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _openPending());
    }
    SystemChrome.setPreferredOrientations(ref.read(settingsProvider).orientationMode.orientations);
  }

  Future<void> _openPending() async {
    try {
      final page = _destination(await observingChannel.invokeMethod<String>('destination'));
      if (mounted && page != null) {
        navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => page));
      }
    } on MissingPluginException {
      // Embedders without the Android integration have no widget launch intent.
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    if (androidObserving) observingChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fontScale = ref.watch(settingsProvider.select((s) => s.fontSize.scale));
    ref.listen<ScreenOrientationMode>(
      settingsProvider.select((s) => s.orientationMode),
      (prev, next) {
        if (prev != next) {
          SystemChrome.setPreferredOrientations(next.orientations);
        }
      },
    );
    // Download the curated-highlights index in the background (app start and whenever the
    // server address changes). Never blocks anything; failures are silent.
    ref.listen(curatedIndexProvider, (_, _) {});
    return MaterialApp(
      navigatorKey: navigator,
      title: 'NightSky',
      debugShowCheckedModeBanner: false,
      // The app's font size setting multiplies the phone's own text size.
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final phone = media.textScaler.scale(1);
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.linear(phone * fontScale)),
          child: child!,
        );
      },
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF3F51B5), brightness: Brightness.dark),
        scaffoldBackgroundColor: Colors.black,
        useMaterial3: true,
      ),
      home: widget.home,
    );
  }
}

Widget? _destination(String? page) => switch (page) {
  'events' => const EventsScreen(),
  'moon' => const EventsScreen(moonOnly: true),
  'sky' => const SkyViewScreen(),
  _ => null,
};
