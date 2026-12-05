import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'services/grading_service.dart';
import 'services/store.dart';
import 'services/sync/sync_manager.dart';
import 'ui/classes_screen.dart';
import 'ui/exams_screen.dart';
import 'ui/home_screen.dart';
import 'ui/papers_screen.dart';
import 'ui/reports_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/sync_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = AppStore();
  await store.init();
  final sync = SyncManager(store);
  final grader = BatchGrader(store);
  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: store),
      ChangeNotifierProvider.value(value: sync),
      ChangeNotifierProvider.value(value: grader),
    ],
    child: const TeachersAidApp(),
  ));
  // Start networking after the first frame so the UI appears immediately.
  // Platform plugins can fail asynchronously (e.g. no Bluetooth or mDNS
  // daemon on a Linux PC); keep such errors in the sync log, not a crash.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    runZonedGuarded(sync.start, (e, _) => sync.reportError(e));
  });
}

class TeachersAidApp extends StatelessWidget {
  const TeachersAidApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1F6F5C);
    return MaterialApp(
      title: "Teacher's Aid",
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, useMaterial3: true),
      home: const HomeShell(),
    );
  }
}

class _Dest {
  final String label;
  final IconData icon;
  final IconData selected;
  final Widget Function() build;
  const _Dest(this.label, this.icon, this.selected, this.build);
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int index = 0;

  late final List<_Dest> dests = [
    _Dest('Home', Icons.space_dashboard_outlined, Icons.space_dashboard,
        () => HomeScreen(onNavigate: (i) => setState(() => index = i))),
    _Dest('Classes', Icons.groups_outlined, Icons.groups, () => const ClassesScreen()),
    _Dest('Checking', Icons.fact_check_outlined, Icons.fact_check, () => const ExamsScreen()),
    _Dest('Papers', Icons.edit_note_outlined, Icons.edit_note, () => const PapersScreen()),
    _Dest('Reports', Icons.table_chart_outlined, Icons.table_chart, () => const ReportsScreen()),
    _Dest('Devices', Icons.devices_outlined, Icons.devices, () => const SyncScreen()),
    _Dest('Settings', Icons.settings_outlined, Icons.settings, () => const SettingsScreen()),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final body = dests[index].build();
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: index,
            labelType: NavigationRailLabelType.all,
            onDestinationSelected: (i) => setState(() => index = i),
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Icon(Icons.school, size: 32, color: Theme.of(context).colorScheme.primary),
            ),
            destinations: [
              for (final d in dests)
                NavigationRailDestination(
                    icon: Icon(d.icon), selectedIcon: Icon(d.selected), label: Text(d.label)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    // Phones: five tabs at the bottom, Devices and Settings in the top bar.
    final bottomIndex = index < 5 ? index : 0;
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: bottomIndex,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: [
          for (final d in dests.take(5))
            NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selected), label: d.label),
        ],
      ),
    );
  }
}

