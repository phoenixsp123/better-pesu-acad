import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../theme/app_themes.dart';
import 'ai_screen.dart';
import 'attendance_screen.dart';
import 'grades_screen.dart';
import 'login_dialog.dart';
import 'planner_screen.dart';
import 'settings_screen.dart';
import 'study_screen.dart';

class HomeShell extends StatefulWidget {
  final AppState state;
  const HomeShell({super.key, required this.state});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  String? _aiInitialScope;

  static const _titles = [
    'Study Space',
    'Ask AI',
    'Attendance',
    'Timetable & Tasks',
    'GPA & ISA Predictor',
    'Settings',
  ];

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    final mq = MediaQuery.of(context);
    final isLandscape = mq.orientation == Orientation.landscape;
    final compactLandscape = isLandscape && mq.size.height < 520;
    final useRail = mq.size.width >= 600 || isLandscape;

    final pages = [
      StudyScreen(
        state: s,
        onOpenAiForDoc: () {
          setState(() => _aiInitialScope = 'file');
          s.setTab(1);
        },
      ),
      AiScreen(
        state: s,
        initialScope: _aiInitialScope,
        onOpenSettings: () => s.setTab(5),
      ),
      AttendanceScreen(state: s),
      PlannerScreen(state: s),
      GradesScreen(state: s),
      SettingsScreen(state: s),
    ];

    final currentTab = s.activeTab.clamp(0, pages.length - 1);
    final hideChrome = s.isFocusMode && currentTab == 0;

    return Scaffold(
      appBar: hideChrome
          ? null
          : AppBar(
              toolbarHeight: compactLandscape ? 42 : kToolbarHeight,
              titleSpacing: 12,
              title: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: t.accentSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: t.accent.withValues(alpha: 0.35)),
                    ),
                    child: Icon(Icons.menu_book_rounded, size: 15, color: t.accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _titles[currentTab],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              actions: [
                if (!useRail)
                  IconButton(
                    tooltip: 'Settings & AI Keys',
                    icon: Icon(
                      Icons.settings_outlined,
                      color: currentTab == 5 ? t.accent : t.textSubtle,
                    ),
                    onPressed: () => s.setTab(5),
                  ),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: TextButton(
                    onPressed: () {
                      if (s.isAuthenticated) {
                        s.setTab(5);
                      } else {
                        showPesuLoginDialog(context, s);
                      }
                    },
                    style: TextButton.styleFrom(
                      backgroundColor: s.isAuthenticated
                          ? BetterThemeTokens.safe.withValues(alpha: 0.14)
                          : t.accentSubtle,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                    child: Text(
                      s.isAuthenticated
                          ? (s.profile?.name.split(' ').first ?? 'PESU')
                          : 'Connect',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: s.isAuthenticated ? BetterThemeTokens.safeText : t.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
      body: Row(
        children: [
          if (useRail && !hideChrome)
            SafeArea(
              right: false,
              top: false,
              bottom: false,
              child: LayoutBuilder(
                builder: (ctx, constraints) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight),
                    child: IntrinsicHeight(
                      child: NavigationRail(
                        backgroundColor: t.bgSidebar,
                        selectedIndex: currentTab,
                        onDestinationSelected: s.setTab,
                        minWidth: compactLandscape ? 60 : 72,
                        labelType: compactLandscape
                            ? NavigationRailLabelType.selected
                            : NavigationRailLabelType.all,
                        destinations: const [
                          NavigationRailDestination(icon: Icon(Icons.menu_book_outlined), label: Text('Study')),
                          NavigationRailDestination(icon: Icon(Icons.auto_awesome), label: Text('Ask AI')),
                          NavigationRailDestination(icon: Icon(Icons.fact_check_outlined), label: Text('Attend')),
                          NavigationRailDestination(icon: Icon(Icons.calendar_today_outlined), label: Text('Planner')),
                          NavigationRailDestination(icon: Icon(Icons.school_outlined), label: Text('Grades')),
                          NavigationRailDestination(icon: Icon(Icons.settings_outlined), label: Text('Settings')),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: SafeArea(
              left: !useRail || hideChrome,
              top: hideChrome,
              bottom: useRail,
              child: pages[currentTab],
            ),
          ),
        ],
      ),
      bottomNavigationBar: (useRail || hideChrome)
          ? null
          : NavigationBar(
              selectedIndex: currentTab <= 4 ? currentTab : 0,
              onDestinationSelected: (idx) {
                if (idx == 1 && _aiInitialScope == 'file') {
                  // Keep existing scope
                }
                s.setTab(idx);
              },
              destinations: const [
                NavigationDestination(icon: Icon(Icons.menu_book_outlined), label: 'Study'),
                NavigationDestination(icon: Icon(Icons.auto_awesome), label: 'Ask AI'),
                NavigationDestination(icon: Icon(Icons.fact_check_outlined), label: 'Attend'),
                NavigationDestination(icon: Icon(Icons.calendar_today_outlined), label: 'Planner'),
                NavigationDestination(icon: Icon(Icons.school_outlined), label: 'Grades'),
              ],
            ),
    );
  }
}
