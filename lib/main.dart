import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'app_state.dart';
import 'pages.dart';
import 'store.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  final settings = await SettingsStore.load();
  final historyStore = await HistoryStore.load();
  final appState = AppState(settings: settings, historyStore: historyStore);
  await appState.init();

  const windowOptions = WindowOptions(
    size: Size(1080, 720),
    minimumSize: Size(720, 520),
    center: true,
    title: 'UrVoice — Voice to Text',
  );
  windowManager.waitUntilReadyToShow(windowOptions, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  runApp(UrVoiceApp(appState: appState));
}

class UrVoiceApp extends StatelessWidget {
  const UrVoiceApp({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: appState,
      child: AnimatedBuilder(
        animation: appState,
        builder: (context, _) {
          final themeMode = switch (appState.settings.themeMode) {
            'light' => ThemeMode.light,
            'system' => ThemeMode.system,
            _ => ThemeMode.dark,
          };
          return MaterialApp(
            title: 'UrVoice — Voice to Text',
            debugShowCheckedModeBanner: false,
            themeMode: themeMode,
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF0E7490),
                brightness: Brightness.light,
              ),
              useMaterial3: true,
            ),
            darkTheme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF0E7490),
                brightness: Brightness.dark,
              ),
              useMaterial3: true,
            ),
            home: const AppShell(),
          );
        },
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _navIndex = 0;

  static const _titles = [
    'UrVoice — Voice to Text',
    'History',
    'Models',
    'Settings',
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        if (app.compactMode) {
          // Floating widget: a tiny 72x72 mic bubble, draggable anywhere.
          // The window is exactly the bubble — no padding, no text.
          return Material(
            color: Colors.transparent,
            child: DragToMoveArea(
              child: Container(
                color: Colors.transparent,
                child: const FloatingPill(),
              ),
            ),
          );
        }

        final pages = const [
          HomePage(),
          HistoryPage(),
          ModelsPage(),
          SettingsPage(),
        ];

        return Scaffold(
          appBar: AppBar(
            title: Text(_titles[_navIndex]),
            actions: [
              IconButton(
                tooltip: app.settings.themeMode == 'dark'
                    ? 'Switch to light theme'
                    : 'Switch to dark theme',
                icon: Icon(
                  app.settings.themeMode == 'dark'
                      ? Icons.light_mode
                      : Icons.dark_mode,
                ),
                onPressed: () {
                  setState(() {
                    app.settings.themeMode =
                        app.settings.themeMode == 'dark' ? 'light' : 'dark';
                  });
                },
              ),
              IconButton(
                tooltip: 'Switch to floating widget',
                icon: const Icon(Icons.picture_in_picture_alt),
                onPressed: () => app.setCompactMode(true),
              ),
            ],
          ),
          body: Row(
            children: [
              NavigationRail(
                selectedIndex: _navIndex,
                onDestinationSelected: (i) =>
                    setState(() => _navIndex = i),
                labelType: NavigationRailLabelType.all,
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.mic),
                    label: Text('Transcribe'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.history),
                    label: Text('History'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.psychology),
                    label: Text('Models'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.settings),
                    label: Text('Settings'),
                  ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(child: pages[_navIndex]),
            ],
          ),
        );
      },
    );
  }
}
