import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../theme/app_themes.dart';

typedef SlideCitationTapCallback = void Function(
  String? filePath,
  String? title,
  String? breadcrumb,
  int page,
);

/// Renders AI assistant responses cleanly on mobile:
/// - Fenced ASCII / bracket / box diagrams inside monospace scrollable cards
/// - Simple inline LaTeX ($H_0$, $x^2$, \alpha, \le, etc.) formatted cleanly without raw `$`
/// - Clickable inline citations ([Filename | Page X], [Page X], Page X) jumping directly to slides
class AiRichText extends StatelessWidget {
  final String text;
  final List<SlideSourceRef> sources;
  final String? activeDocPath;
  final BetterThemeTokens theme;
  final double fontSize;
  final SlideCitationTapCallback? onTapCitation;

  const AiRichText({
    super.key,
    required this.text,
    required this.theme,
    this.sources = const [],
    this.activeDocPath,
    this.fontSize = 13.8,
    this.onTapCitation,
  });

  static String formatInlineLatex(String expr) {
    var out = expr;
    const syms = {
      r'\alpha': 'α',
      r'\beta': 'β',
      r'\gamma': 'γ',
      r'\delta': 'δ',
      r'\epsilon': 'ε',
      r'\theta': 'θ',
      r'\lambda': 'λ',
      r'\mu': 'μ',
      r'\pi': 'π',
      r'\sigma': 'σ',
      r'\phi': 'φ',
      r'\omega': 'ω',
      r'\Sigma': 'Σ',
      r'\Delta': 'Δ',
      r'\Omega': 'Ω',
      r'\leq': '≤',
      r'\le': '≤',
      r'\geq': '≥',
      r'\ge': '≥',
      r'\neq': '≠',
      r'\approx': '≈',
      r'\times': '×',
      r'\cdot': '·',
      r'\pm': '±',
      r'\rightarrow': '→',
      r'\to': '→',
      r'\infty': '∞',
    };
    syms.forEach((k, v) => out = out.replaceAll(k, v));

    const subMap = {
      '0': '₀', '1': '₁', '2': '₂', '3': '₃', '4': '₄',
      '5': '₅', '6': '₆', '7': '₇', '8': '₈', '9': '₉',
      'i': 'ᵢ', 'j': 'ⱼ', 'n': 'ₙ', 'k': 'ₖ', 'x': 'ₓ',
    };
    const supMap = {
      '0': '⁰', '1': '¹', '2': '²', '3': '³', '4': '⁴',
      '5': '⁵', '6': '⁶', '7': '⁷', '8': '⁸', '9': '⁹',
      'n': 'ⁿ', 'i': 'ⁱ', '+': '⁺', '-': '⁻',
    };

    out = out.replaceAllMapped(RegExp(r'_\{?([A-Za-z0-9]+)\}?'), (m) {
      final raw = m.group(1) ?? '';
      return raw.split('').map((c) => subMap[c] ?? c).join();
    });
    out = out.replaceAllMapped(RegExp(r'\^\{?([A-Za-z0-9+\-]+)\}?'), (m) {
      final raw = m.group(1) ?? '';
      return raw.split('').map((c) => supMap[c] ?? c).join();
    });
    return out;
  }

  SlideSourceRef? _resolveTarget(String hint) {
    final clean = hint.trim().toLowerCase();
    if (clean.isNotEmpty) {
      for (final s in sources) {
        if (s.title.toLowerCase().contains(clean) || s.filePath.toLowerCase().contains(clean)) {
          return s;
        }
      }
    }
    if (activeDocPath != null && activeDocPath!.isNotEmpty) {
      return SlideSourceRef(
        filePath: activeDocPath!,
        title: activeDocPath!.split('/').last,
        breadcrumb: '',
        page: 1,
        snippet: '',
      );
    }
    return sources.isNotEmpty ? sources.first : null;
  }

  List<InlineSpan> _buildInlineSpans(String segment) {
    // Format math expressions first cleanly
    final normalized = segment.replaceAllMapped(
      RegExp(r'\$([^$\n]{1,120})\$'),
      (m) => formatInlineLatex(m.group(1) ?? ''),
    );

    final tokenReg = RegExp(
      r'(\*\*[^*]+\*\*|`[^`]+`|\[[^\[\]|]+?\s*\|\s*(?:Pages?|p\.?)\s*\d+(?:\s*,\s*\d+)*\]|\[(?:Pages?|p\.?)\s*\d+(?:\s*,\s*\d+)*\]|\bPage\s+\d{1,4}\b)',
      caseSensitive: false,
    );

    final spans = <InlineSpan>[];
    var cursor = 0;
    final baseStyle = TextStyle(fontSize: fontSize, height: 1.5, color: theme.textMain);

    for (final m in tokenReg.allMatches(normalized)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: normalized.substring(cursor, m.start), style: baseStyle));
      }
      final tok = m.group(0) ?? '';
      if (tok.startsWith('**') && tok.endsWith('**') && tok.length > 4) {
        spans.add(TextSpan(
          text: tok.substring(2, tok.length - 2),
          style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        ));
      } else if (tok.startsWith('`') && tok.endsWith('`') && tok.length > 2) {
        spans.add(TextSpan(
          text: tok.substring(1, tok.length - 1),
          style: baseStyle.copyWith(
            fontFamily: 'monospace',
            fontSize: fontSize - 1,
            backgroundColor: theme.bgSurface,
          ),
        ));
      } else {
        // Slide / Page citation hyperlink
        var fileHint = '';
        var pageNum = 1;
        final bracketFull = RegExp(r'^\[([^\[\]|]+?)\s*\|\s*(?:Pages?|p\.?)\s*(\d+)', caseSensitive: false).firstMatch(tok);
        if (bracketFull != null) {
          fileHint = (bracketFull.group(1) ?? '').trim();
          pageNum = int.tryParse(bracketFull.group(2) ?? '1') ?? 1;
        } else {
          final pgMatch = RegExp(r'(\d+)').firstMatch(tok);
          pageNum = int.tryParse(pgMatch?.group(1) ?? '1') ?? 1;
        }
        final target = _resolveTarget(fileHint);
        if (target != null && onTapCitation != null) {
          final rec = TapGestureRecognizer()
            ..onTap = () => onTapCitation!(target.filePath, target.title, target.breadcrumb, pageNum);
          spans.add(TextSpan(
            text: tok,
            style: baseStyle.copyWith(
              color: theme.accent,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
            ),
            recognizer: rec,
          ));
        } else {
          spans.add(TextSpan(text: tok, style: baseStyle));
        }
      }
      cursor = m.end;
    }

    if (cursor < normalized.length) {
      spans.add(TextSpan(text: normalized.substring(cursor), style: baseStyle));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final parts = text.replaceAll('\r\n', '\n').split('```');
    final children = <Widget>[];

    for (var i = 0; i < parts.length; i++) {
      final seg = parts[i];
      if (i.isOdd) {
        final nl = seg.indexOf('\n');
        final code = (nl >= 0 ? seg.substring(nl + 1) : seg).trimRight();
        if (code.isNotEmpty) {
          children.add(Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.bgSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.borderSubtle),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(
                code,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.35,
                  color: theme.textMain,
                ),
              ),
            ),
          ));
        }
      } else {
        final trimmed = seg.trim();
        if (trimmed.isNotEmpty) {
          children.add(Text.rich(TextSpan(children: _buildInlineSpans(trimmed))));
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
