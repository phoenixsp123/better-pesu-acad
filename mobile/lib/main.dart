import 'package:flutter/material.dart';

import 'screens/home_shell.dart';
import 'state/app_state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BetterPesuApp());
}

class BetterPesuApp extends StatefulWidget {
  const BetterPesuApp({super.key});

  @override
  State<BetterPesuApp> createState() => _BetterPesuAppState();
}

class _BetterPesuAppState extends State<BetterPesuApp> {
  final AppState _state = AppState();

  @override
  void initState() {
    super.initState();
    _state.init();
  }

  @override
  void dispose() {
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _state,
      builder: (context, _) {
        return MaterialApp(
          title: 'Better PESU Acad',
          debugShowCheckedModeBanner: false,
          theme: _state.theme.toThemeData(),
          home: _state.initialized
              ? HomeShell(state: _state)
              : Scaffold(
                  backgroundColor: _state.theme.bgApp,
                  body: const Center(child: CircularProgressIndicator()),
                ),
        );
      },
    );
  }
}
