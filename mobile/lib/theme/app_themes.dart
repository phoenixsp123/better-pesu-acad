import 'package:flutter/material.dart';

class BetterThemeTokens {
  final String id;
  final String name;
  final String description;
  final Color bgApp;
  final Color bgSidebar;
  final Color bgSurface;
  final Color bgCard;
  final Color bgInput;
  final Color borderSubtle;
  final Color textMain;
  final Color textSubtle;
  final Color textDim;
  final Color accent;
  final Color accentSubtle;

  const BetterThemeTokens({
    required this.id,
    required this.name,
    required this.description,
    required this.bgApp,
    required this.bgSidebar,
    required this.bgSurface,
    required this.bgCard,
    required this.bgInput,
    required this.borderSubtle,
    required this.textMain,
    required this.textSubtle,
    required this.textDim,
    required this.accent,
    required this.accentSubtle,
  });

  static const Color safe = Color(0xFF10B981);
  static const Color safeText = Color(0xFF34D399);
  static const Color warn = Color(0xFFF59E0B);
  static const Color warnText = Color(0xFFFBBF24);
  static const Color danger = Color(0xFFEF4444);
  static const Color dangerText = Color(0xFFF87171);

  ThemeData toThemeData() {
    final isLight = bgApp.computeLuminance() > 0.5;
    final scheme = isLight
        ? ColorScheme.light(
            primary: accent,
            secondary: accent,
            surface: bgCard,
            error: danger,
            onPrimary: Colors.white,
            onSurface: textMain,
          )
        : ColorScheme.dark(
            primary: accent,
            secondary: accent,
            surface: bgCard,
            error: danger,
            onPrimary: accent.computeLuminance() > 0.6 ? Colors.black : Colors.white,
            onSurface: textMain,
          );

    return ThemeData(
      brightness: isLight ? Brightness.light : Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: bgApp,
      colorScheme: scheme,
      cardTheme: CardThemeData(
        color: bgCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: borderSubtle),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bgSidebar,
        foregroundColor: textMain,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: bgSidebar,
        indicatorColor: accentSubtle,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? accent : textDim,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(color: selected ? accent : textDim, size: 22);
        }),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: bgInput,
        labelStyle: TextStyle(color: textSubtle, fontSize: 13),
        hintStyle: TextStyle(color: textDim, fontSize: 13),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: accent, width: 1.5),
        ),
      ),
      dividerColor: borderSubtle,
    );
  }
}

const Map<String, BetterThemeTokens> kAppThemes = {
  'dark': BetterThemeTokens(
    id: 'dark',
    name: 'Pure Black',
    description: 'OLED true black · Minimal contrast',
    bgApp: Color(0xFF000000),
    bgSidebar: Color(0xFF050507),
    bgSurface: Color(0xFF0A0A0D),
    bgCard: Color(0xFF0B0B0F),
    bgInput: Color(0xFF040406),
    borderSubtle: Color(0x16FFFFFF),
    textMain: Color(0xFFF5F5F7),
    textSubtle: Color(0xFFA1A1AA),
    textDim: Color(0xFF6B6B76),
    accent: Color(0xFFFFFFFF),
    accentSubtle: Color(0x18FFFFFF),
  ),
  'light': BetterThemeTokens(
    id: 'light',
    name: 'Minimal Light',
    description: 'Clean white & slate · High legibility',
    bgApp: Color(0xFFF7F8FA),
    bgSidebar: Color(0xFFFFFFFF),
    bgSurface: Color(0xFFFFFFFF),
    bgCard: Color(0xFFFFFFFF),
    bgInput: Color(0xFFF1F3F6),
    borderSubtle: Color(0x18000000),
    textMain: Color(0xFF09090B),
    textSubtle: Color(0xFF52525B),
    textDim: Color(0xFF71717A),
    accent: Color(0xFF18181B),
    accentSubtle: Color(0x12000000),
  ),
  'midnight': BetterThemeTokens(
    id: 'midnight',
    name: 'Midnight Blue',
    description: 'Deep navy slate · Soft sky accent',
    bgApp: Color(0xFF080D17),
    bgSidebar: Color(0xFF0C1322),
    bgSurface: Color(0xFF111B2E),
    bgCard: Color(0xFF0E1626),
    bgInput: Color(0xFF0A101D),
    borderSubtle: Color(0x2094BDFF),
    textMain: Color(0xFFEEF4FF),
    textSubtle: Color(0xFFA7B8D4),
    textDim: Color(0xFF7388A9),
    accent: Color(0xFF60A5FA),
    accentSubtle: Color(0x2660A5FA),
  ),
  'nord': BetterThemeTokens(
    id: 'nord',
    name: 'Nord Frost',
    description: 'Cool arctic grey · Frost cyan',
    bgApp: Color(0xFF181D26),
    bgSidebar: Color(0xFF1D232E),
    bgSurface: Color(0xFF242B38),
    bgCard: Color(0xFF202733),
    bgInput: Color(0xFF1A202A),
    borderSubtle: Color(0x1CD8DEE9),
    textMain: Color(0xFFECEFF4),
    textSubtle: Color(0xFFB7C2D2),
    textDim: Color(0xFF818FA3),
    accent: Color(0xFF88C0D0),
    accentSubtle: Color(0x2688C0D0),
  ),
  'forest': BetterThemeTokens(
    id: 'forest',
    name: 'Evergreen',
    description: 'Botanical dark · Emerald mint',
    bgApp: Color(0xFF07100C),
    bgSidebar: Color(0xFF0B1611),
    bgSurface: Color(0xFF101F18),
    bgCard: Color(0xFF0D1A14),
    bgInput: Color(0xFF09130E),
    borderSubtle: Color(0x1CA7F3D0),
    textMain: Color(0xFFECFDF5),
    textSubtle: Color(0xFF9EC4B2),
    textDim: Color(0xFF698D7C),
    accent: Color(0xFF34D399),
    accentSubtle: Color(0x2634D399),
  ),
  'sepia': BetterThemeTokens(
    id: 'sepia',
    name: 'Warm Paper',
    description: 'Cream parchment · Easy on eyes',
    bgApp: Color(0xFFF5EFE4),
    bgSidebar: Color(0xFFFBF7EF),
    bgSurface: Color(0xFFEFE7D8),
    bgCard: Color(0xFFFAF5EB),
    bgInput: Color(0xFFFFFDF8),
    borderSubtle: Color(0x1E78350F),
    textMain: Color(0xFF292018),
    textSubtle: Color(0xFF5C4D3E),
    textDim: Color(0xFF837260),
    accent: Color(0xFFB45309),
    accentSubtle: Color(0x1FB45309),
  ),
};
