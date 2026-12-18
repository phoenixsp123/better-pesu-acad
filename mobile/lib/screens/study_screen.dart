import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import '../widgets/ai_rich_text.dart';
import '../widgets/study_set_sheet.dart';
import 'login_dialog.dart';

class StudyScreen extends StatefulWidget {
  final AppState state;
  final VoidCallback onOpenAiForDoc;

  const StudyScreen({
    super.key,
    required this.state,
    required this.onOpenAiForDoc,
  });

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  String? _loadedPath;
  int _pageCount = 1;
  final Map<int, Uint8List> _pageCache = {};
  final Set<int> _loadingPages = {};
  final PageController _pageController = PageController();
  final ScrollController _sideCopilotScrollCtrl = ScrollController();
  bool _timerExpanded = false;
  bool _sideCopilotOpen = false;
  String _displayFilter = 'day'; // day, night, eye, vintage, invert
  String _fitMode = 'contain'; // contain, width, height
  bool _continuousScroll = false;

  static const _nightMatrix = <double>[
    -0.88, 0, 0, 0, 232,
    0, -0.88, 0, 0, 232,
    0, 0, -0.86, 0, 235,
    0, 0, 0, 1, 0,
  ];
  static const _eyeMatrix = <double>[
    0.96, 0.04, 0, 0, 4,
    0.02, 0.92, 0.02, 0, 0,
    0, 0.04, 0.78, 0, 0,
    0, 0, 0, 1, 0,
  ];
  static const _vintageMatrix = <double>[
    0.88, 0.14, 0.05, 0, 6,
    0.10, 0.80, 0.05, 0, 2,
    0.04, 0.10, 0.64, 0, 0,
    0, 0, 0, 1, 0,
  ];
  static const _invertMatrix = <double>[
    -1, 0, 0, 0, 255,
    0, -1, 0, 0, 255,
    0, 0, -1, 0, 255,
    0, 0, 0, 1, 0,
  ];

  @override
  void initState() {
    super.initState();
    _displayFilter = widget.state.storage.getString('pdf_display_filter') ?? 'day';
    _fitMode = widget.state.storage.getString('pdf_fit_mode') ?? 'contain';
    _continuousScroll = widget.state.storage.getBool('pdf_continuous', fallback: false);
    _syncLoadedPdf();
  }

  @override
  void didUpdateWidget(covariant StudyScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncLoadedPdf();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _sideCopilotScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _syncLoadedPdf() async {
    final path = widget.state.currentDocPath;
    if (path == null) return;
    if (_loadedPath == path) {
      final targetIdx = (widget.state.currentPdfPage - 1).clamp(0, _pageCount - 1);
      if (_pageController.hasClients && _pageController.page?.round() != targetIdx) {
        _pageController.jumpToPage(targetIdx);
      }
      return;
    }

    _loadedPath = path;
    _pageCache.clear();
    _loadingPages.clear();
    final abs = widget.state.storage.resolveSlideAbsolutePath(path);
    final count = await widget.state.pdfService.getPageCount(abs);
    if (!mounted) return;
    setState(() {
      _pageCount = count > 0 ? count : 1;
    });
    final targetIdx = (widget.state.currentPdfPage - 1).clamp(0, _pageCount - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(targetIdx);
      }
    });
    _ensurePageLoaded(targetIdx);
    if (targetIdx + 1 < _pageCount) _ensurePageLoaded(targetIdx + 1);
  }

  Future<void> _ensurePageLoaded(int pageIdx) async {
    if (_pageCache.containsKey(pageIdx) || _loadingPages.contains(pageIdx)) return;
    final path = widget.state.currentDocPath;
    if (path == null) return;
    _loadingPages.add(pageIdx);
    final abs = widget.state.storage.resolveSlideAbsolutePath(path);
    final bytes = await widget.state.pdfService.renderPage(abs, pageIdx, width: 1400);
    _loadingPages.remove(pageIdx);
    if (!mounted || _loadedPath != path) return;
    if (bytes != null) {
      setState(() {
        _pageCache[pageIdx] = bytes;
        // Trim distant pages to preserve memory on large combined PDFs
        if (_pageCache.length > 10) {
          final keys = _pageCache.keys.toList()
            ..sort((a, b) => (b - pageIdx).abs().compareTo((a - pageIdx).abs()));
          for (final k in keys.take(_pageCache.length - 8)) {
            _pageCache.remove(k);
          }
        }
      });
    }
  }

  void _goToPage(int oneBasedPage) {
    final target = (oneBasedPage - 1).clamp(0, _pageCount - 1);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
    widget.state.updateCurrentPdfPage(target + 1);
  }

  Widget _buildFilteredPageWidget(int idx, Uint8List? bytes) {
    final fit = _fitMode == 'width'
        ? BoxFit.fitWidth
        : (_fitMode == 'height' ? BoxFit.fitHeight : BoxFit.contain);
    final bgColor = switch (_displayFilter) {
      'night' => const Color(0xFF14161B),
      'invert' => Colors.black,
      'eye' => const Color(0xFFF6EFDE),
      'vintage' => const Color(0xFFEDE0C8),
      _ => Colors.white,
    };

    Widget imgWidget = bytes != null
        ? ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(bytes, fit: fit),
          )
        : SizedBox(
            height: _continuousScroll ? 320 : null,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 8),
                  Text(
                    'Slide ${idx + 1} / $_pageCount',
                    style: const TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                ],
              ),
            ),
          );

    if (bytes != null && _displayFilter != 'day') {
      final matrix = switch (_displayFilter) {
        'night' => _nightMatrix,
        'eye' => _eyeMatrix,
        'vintage' => _vintageMatrix,
        'invert' => _invertMatrix,
        _ => null,
      };
      if (matrix != null) {
        imgWidget = ColorFiltered(
          colorFilter: ColorFilter.matrix(matrix),
          child: imgWidget,
        );
      }
    }

    return Container(
      margin: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        boxShadow: const [
          BoxShadow(color: Colors.black45, blurRadius: 8, offset: Offset(0, 2)),
        ],
      ),
      child: imgWidget,
    );
  }

  Future<void> _showJumpToPageDialog() async {
    final ctrl = TextEditingController(text: '${widget.state.currentPdfPage}');
    final res = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: const Text('Jump to Slide'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(labelText: 'Page (1 - $_pageCount)'),
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(ctrl.text)),
            child: const Text('Go'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res != null) _goToPage(res);
  }

  void _toggleOrOpenCopilot() {
    final mq = MediaQuery.of(context);
    final isLandscape = mq.orientation == Orientation.landscape;
    if (isLandscape && mq.size.width >= 600) {
      setState(() => _sideCopilotOpen = !_sideCopilotOpen);
      return;
    }
    if (_sideCopilotOpen) {
      setState(() => _sideCopilotOpen = false);
    }
    _openStudyCopilotSheet();
  }

  void _openStudyCopilotSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: widget.state.theme.bgApp,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.94,
          builder: (_, scrollCtrl) => _StudyCopilotSheet(
            state: widget.state,
            pageCount: _pageCount,
            scrollController: scrollCtrl,
            onJumpPage: (pg) {
              Navigator.pop(ctx);
              _goToPage(pg);
            },
            onOpenFullAi: () {
              Navigator.pop(ctx);
              widget.state.promoteStudyAiToMainAi();
              widget.onOpenAiForDoc();
            },
          ),
        ),
      ),
    );
  }

  Future<void> _openPageNoteDialog() async {
    final s = widget.state;
    final path = s.currentDocPath;
    if (path == null) return;
    final pg = s.currentPdfPage;
    final existing = s.pageNoteFor(path, pg);
    var pinned = existing?.pinned ?? false;
    final ctrl = TextEditingController(text: existing?.noteText ?? '');
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setDlgState) => AlertDialog(
          backgroundColor: s.theme.bgCard,
          title: Text('Page $pg Sticky Note'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Pin this slide page', style: TextStyle(fontSize: 13.5)),
                value: pinned,
                onChanged: (v) => setDlgState(() => pinned = v),
              ),
              TextField(
                controller: ctrl,
                minLines: 3,
                maxLines: 6,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Jot formulas, definitions, or key reminders…',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                await s.savePageNote(
                  filePath: path,
                  pageNumber: pg,
                  pinned: pinned || ctrl.text.trim().isNotEmpty,
                  noteText: ctrl.text,
                );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  void _openLibrarySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: widget.state.theme.bgSidebar,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => _LibrarySheet(
          state: widget.state,
          scrollController: scrollCtrl,
          onSelectSlide: (relPath, title, crumb, page) {
            Navigator.pop(ctx);
            widget.state.openSlide(
              relPath,
              title: title,
              breadcrumb: crumb,
              page: page,
              switchToStudyTab: false,
            );
          },
        ),
      ),
    );
  }

  Future<void> _showCustomMinutesDialog() async {
    final ctrl = TextEditingController(text: '${widget.state.focusMinutes}');
    final mins = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: const Text('Focus Duration'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Minutes (1 - 180)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(ctrl.text)),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (mins != null && mins >= 1 && mins <= 180) {
      await widget.state.setCustomFocusMinutes(mins);
    }
  }

  String _formatClock(int secs) {
    final m = (secs ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  List<Widget> _buildPdfControlWidgets(
    AppState s,
    BetterThemeTokens t, {
    required bool showSideCopilot,
  }) {
    final noteRec = s.pageNoteFor(s.currentDocPath, s.currentPdfPage);
    final isPinned = noteRec?.pinned ?? false;
    final hasNote = (noteRec?.noteText ?? '').trim().isNotEmpty;

    return [
      IconButton(
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.chevron_left, size: 20),
        onPressed: s.currentPdfPage > 1 ? () => _goToPage(s.currentPdfPage - 1) : null,
      ),
      InkWell(
        onTap: _showJumpToPageDialog,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: t.bgSurface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: t.borderSubtle),
          ),
          child: Text(
            'Page ${s.currentPdfPage} / $_pageCount',
            style: TextStyle(fontSize: 12, color: t.textMain, fontWeight: FontWeight.w600),
          ),
        ),
      ),
      IconButton(
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.chevron_right, size: 20),
        onPressed: s.currentPdfPage < _pageCount ? () => _goToPage(s.currentPdfPage + 1) : null,
      ),
      const SizedBox(width: 6),
      OutlinedButton.icon(
        onPressed: _toggleOrOpenCopilot,
        icon: Icon(Icons.auto_awesome, size: 14, color: showSideCopilot ? t.accent : null),
        label: const Text('Ask AI'),
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          backgroundColor: showSideCopilot ? t.accentSubtle : null,
          foregroundColor: showSideCopilot ? t.accent : null,
          side: showSideCopilot ? BorderSide(color: t.accent.withValues(alpha: 0.6)) : null,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        ),
      ),
      const SizedBox(width: 4),
      PopupMenuButton<String>(
        tooltip: 'Reader Display & Filters',
        onSelected: (val) async {
          if (val.startsWith('filter:')) {
            final f = val.substring(7);
            setState(() => _displayFilter = f);
            await widget.state.storage.setString('pdf_display_filter', f);
          } else if (val.startsWith('fit:')) {
            final fit = val.substring(4);
            setState(() => _fitMode = fit);
            await widget.state.storage.setString('pdf_fit_mode', fit);
          } else if (val.startsWith('layout:')) {
            final cont = val == 'layout:continuous';
            setState(() => _continuousScroll = cont);
            await widget.state.storage.setBool('pdf_continuous', cont);
          }
        },
        itemBuilder: (ctx) => [
          PopupMenuItem(
            value: 'filter:day',
            child: Text('${_displayFilter == 'day' ? '✓ ' : '   '}Day'),
          ),
          PopupMenuItem(
            value: 'filter:night',
            child: Text('${_displayFilter == 'night' ? '✓ ' : '   '}Night'),
          ),
          PopupMenuItem(
            value: 'filter:eye',
            child: Text('${_displayFilter == 'eye' ? '✓ ' : '   '}Eye Protection'),
          ),
          PopupMenuItem(
            value: 'filter:vintage',
            child: Text('${_displayFilter == 'vintage' ? '✓ ' : '   '}Vintage'),
          ),
          PopupMenuItem(
            value: 'filter:invert',
            child: Text('${_displayFilter == 'invert' ? '✓ ' : '   '}Invert Colors'),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'fit:width',
            child: Text('${_fitMode == 'width' ? '✓ ' : '   '}Fit Width'),
          ),
          PopupMenuItem(
            value: 'fit:height',
            child: Text('${_fitMode == 'height' ? '✓ ' : '   '}Fit Height'),
          ),
          PopupMenuItem(
            value: 'fit:contain',
            child: Text('${_fitMode == 'contain' ? '✓ ' : '   '}Fit Screen'),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'layout:single',
            child: Text('${!_continuousScroll ? '✓ ' : '   '}Single Page'),
          ),
          PopupMenuItem(
            value: 'layout:continuous',
            child: Text('${_continuousScroll ? '✓ ' : '   '}Continuous Scroll'),
          ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: t.bgSurface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: t.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.brightness_6_outlined, size: 15, color: t.textSubtle),
              const SizedBox(width: 4),
              Text('Display', style: TextStyle(fontSize: 12, color: t.textMain)),
            ],
          ),
        ),
      ),
      const SizedBox(width: 4),
      IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: isPinned ? 'Unpin slide page' : 'Pin slide page',
        icon: Icon(
          isPinned ? Icons.push_pin : Icons.push_pin_outlined,
          color: isPinned ? BetterThemeTokens.warnText : t.textSubtle,
          size: 19,
        ),
        onPressed: () => s.savePageNote(
          filePath: s.currentDocPath!,
          pageNumber: s.currentPdfPage,
          pinned: !isPinned,
          noteText: noteRec?.noteText ?? '',
        ),
      ),
      IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: 'Page sticky note',
        icon: Icon(
          hasNote ? Icons.sticky_note_2 : Icons.sticky_note_2_outlined,
          color: hasNote ? t.accent : t.textSubtle,
          size: 19,
        ),
        onPressed: _openPageNoteDialog,
      ),
      IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: 'Bookmark slide',
        icon: Icon(
          s.isBookmarked(s.currentDocPath) ? Icons.star : Icons.star_border,
          color: s.isBookmarked(s.currentDocPath) ? BetterThemeTokens.warnText : t.textSubtle,
          size: 20,
        ),
        onPressed: s.toggleBookmarkCurrent,
      ),
      IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: 'Share / Save PDF copy',
        icon: Icon(Icons.ios_share, size: 18, color: t.textSubtle),
        onPressed: () {
          final abs = s.storage.resolveSlideAbsolutePath(s.currentDocPath!);
          s.pdfService.shareFile(abs);
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    final hasDoc = s.currentDocPath != null;
    final mq = MediaQuery.of(context);
    final isLandscape = mq.orientation == Orientation.landscape;
    final compactLandscape = isLandscape && mq.size.height < 520;
    final showSideCopilot = hasDoc && isLandscape && mq.size.width >= 600 && _sideCopilotOpen;
    final sidePanelWidth = (mq.size.width * 0.42).clamp(290.0, 420.0);

    final viewerWidget = !hasDoc
        ? _EmptyStudyView(
            theme: t,
            onBrowse: _openLibrarySheet,
            onSync: () => _openLibrarySheet(),
          )
        : _continuousScroll
            ? InteractiveViewer(
                minScale: 1.0,
                maxScale: 4.5,
                child: ListView.builder(
                  itemCount: _pageCount,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemBuilder: (ctx, idx) {
                    _ensurePageLoaded(idx);
                    return Center(child: _buildFilteredPageWidget(idx, _pageCache[idx]));
                  },
                ),
              )
            : PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                itemCount: _pageCount,
                onPageChanged: (idx) {
                  widget.state.updateCurrentPdfPage(idx + 1);
                  _ensurePageLoaded(idx);
                  if (idx + 1 < _pageCount) _ensurePageLoaded(idx + 1);
                },
                itemBuilder: (ctx, idx) {
                  _ensurePageLoaded(idx);
                  return InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 4.5,
                    child: Center(child: _buildFilteredPageWidget(idx, _pageCache[idx])),
                  );
                },
              );

    return Stack(
      children: [
        Column(
          children: [
            // Workspace Header Bar (single ultra-compact strip in horizontal mode)
            Container(
              padding: EdgeInsets.fromLTRB(
                10,
                compactLandscape ? 5 : 8,
                10,
                compactLandscape ? 5 : 8,
              ),
              decoration: BoxDecoration(
                color: t.bgCard,
                border: Border(bottom: BorderSide(color: t.borderSubtle)),
              ),
              child: isLandscape
                  ? Row(
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _openLibrarySheet,
                          icon: const Icon(Icons.folder_copy_outlined, size: 16),
                          label: const Text('Slides', style: TextStyle(fontSize: 12.5)),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: hasDoc
                              ? SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 180),
                                        child: Text(
                                          s.currentDocTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: t.textMain,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      ..._buildPdfControlWidgets(s, t, showSideCopilot: showSideCopilot),
                                    ],
                                  ),
                                )
                              : Text(
                                  s.currentDocTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: t.textMain,
                                  ),
                                ),
                        ),
                        if (hasDoc)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Focus Mode',
                            icon: Icon(
                              s.isFocusMode ? Icons.fullscreen_exit : Icons.fullscreen,
                              color: s.isFocusMode ? t.accent : t.textSubtle,
                            ),
                            onPressed: () => s.setFocusMode(!s.isFocusMode),
                          ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: _openLibrarySheet,
                              icon: const Icon(Icons.folder_copy_outlined, size: 17),
                              label: const Text('Slides'),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.currentDocTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: t.textMain,
                                    ),
                                  ),
                                  Text(
                                    s.currentDocBreadcrumb,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11, color: t.textDim),
                                  ),
                                ],
                              ),
                            ),
                            if (hasDoc)
                              IconButton(
                                tooltip: 'Focus Mode',
                                icon: Icon(
                                  s.isFocusMode ? Icons.fullscreen_exit : Icons.fullscreen,
                                  color: s.isFocusMode ? t.accent : t.textSubtle,
                                ),
                                onPressed: () => s.setFocusMode(!s.isFocusMode),
                              ),
                          ],
                        ),
                        if (hasDoc) ...[
                          const SizedBox(height: 6),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: _buildPdfControlWidgets(s, t, showSideCopilot: showSideCopilot),
                            ),
                          ),
                        ],
                      ],
                    ),
            ),

            // PDF Viewer Body (side-by-side split view with Slide Copilot in landscape)
            Expanded(
              child: showSideCopilot
                  ? Row(
                      children: [
                        Expanded(child: viewerWidget),
                        Container(
                          width: sidePanelWidth,
                          decoration: BoxDecoration(
                            color: t.bgSidebar,
                            border: Border(left: BorderSide(color: t.borderSubtle)),
                          ),
                          child: _StudyCopilotSheet(
                            state: s,
                            pageCount: _pageCount,
                            scrollController: _sideCopilotScrollCtrl,
                            isSidePanel: true,
                            onClose: () => setState(() => _sideCopilotOpen = false),
                            onJumpPage: _goToPage,
                            onOpenFullAi: () {
                              setState(() => _sideCopilotOpen = false);
                              s.promoteStudyAiToMainAi();
                              widget.onOpenAiForDoc();
                            },
                          ),
                        ),
                      ],
                    )
                  : viewerWidget,
            ),
          ],
        ),

        // Floating Pomodoro Timer Pill & Expandable Panel
        Positioned(
          right: showSideCopilot ? sidePanelWidth + 12 : 12,
          bottom: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (_timerExpanded)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (mq.size.height - 130).clamp(180.0, 340.0),
                  ),
                  child: SingleChildScrollView(
                    child: Container(
                      width: compactLandscape ? 248 : 260,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: EdgeInsets.all(compactLandscape ? 10 : 14),
                      decoration: BoxDecoration(
                        color: t.bgCard,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: t.borderSubtle),
                        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 18)],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('STAY IN THE ZONE',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: t.textDim)),
                              IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: () => setState(() => _timerExpanded = false),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(value: 'focus', label: Text('Focus', style: TextStyle(fontSize: 11))),
                              ButtonSegment(value: 'short', label: Text('Short', style: TextStyle(fontSize: 11))),
                              ButtonSegment(value: 'long', label: Text('Long', style: TextStyle(fontSize: 11))),
                            ],
                            selected: {s.timerMode},
                            onSelectionChanged: (val) => s.setTimerMode(val.first),
                            showSelectedIcon: false,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _formatClock(s.remainingSeconds),
                            style: TextStyle(
                              fontSize: compactLandscape ? 28 : 34,
                              fontWeight: FontWeight.w700,
                              color: t.textMain,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              OutlinedButton(
                                onPressed: () => s.setTimerMode(s.timerMode),
                                child: const Text('Reset'),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: s.toggleTimer,
                                child: Text(s.timerRunning ? 'Pause' : 'Start'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          TextButton(
                            onPressed: _showCustomMinutesDialog,
                            child: Text('Focus length: ${s.focusMinutes} min (Edit)',
                                style: const TextStyle(fontSize: 11.5)),
                          ),
                          Text(
                            '${s.completedFocusCount} focus session${s.completedFocusCount == 1 ? '' : 's'} completed',
                            style: TextStyle(fontSize: 11, color: t.textDim),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Material(
                color: t.bgCard,
                borderRadius: BorderRadius.circular(24),
                elevation: 4,
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () => setState(() => _timerExpanded = !_timerExpanded),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: s.timerRunning ? t.accent : t.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.timer_outlined, size: 16, color: t.accent),
                        const SizedBox(width: 6),
                        Text(
                          _formatClock(s.remainingSeconds),
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: t.textMain),
                        ),
                        const SizedBox(width: 6),
                        Icon(s.timerRunning ? Icons.pause : Icons.play_arrow, size: 16, color: t.textSubtle),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EmptyStudyView extends StatelessWidget {
  final BetterThemeTokens theme;
  final VoidCallback onBrowse;
  final VoidCallback onSync;

  const _EmptyStudyView({
    required this.theme,
    required this.onBrowse,
    required this.onSync,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_rounded, size: 52, color: theme.accent),
            const SizedBox(height: 12),
            Text(
              'Your study session starts here',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: theme.textMain),
            ),
            const SizedBox(height: 6),
            Text(
              'Browse your synced PESU slides or connect your PESU Academy account to download course PDFs.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: theme.textSubtle),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: onBrowse,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Open Slides Library'),
                ),
                OutlinedButton.icon(
                  onPressed: onSync,
                  icon: const Icon(Icons.sync),
                  label: const Text('Sync Materials'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LibrarySheet extends StatefulWidget {
  final AppState state;
  final ScrollController scrollController;
  final void Function(String relPath, String title, String crumb, int page) onSelectSlide;

  const _LibrarySheet({
    required this.state,
    required this.scrollController,
    required this.onSelectSlide,
  });

  @override
  State<_LibrarySheet> createState() => _LibrarySheetState();
}

class _LibrarySheetState extends State<_LibrarySheet> {
  String _tab = 'library'; // library, saved, recent
  String _query = '';
  String _syncSem = '';

  @override
  void initState() {
    super.initState();
    if (widget.state.semesters.isNotEmpty) {
      _syncSem = widget.state.semesters.last;
    }
  }

  Future<void> _startSync({String? subjectId}) async {
    if (!widget.state.isAuthenticated) {
      await showPesuLoginDialog(context, widget.state);
      if (!widget.state.isAuthenticated) return;
    }
    try {
      await widget.state.startMaterialsSync(
        semester: _syncSem.isEmpty ? null : _syncSem,
        subjectId: subjectId,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sync error: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final s = widget.state;
        final t = s.theme;

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: t.textDim,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Sync Materials Card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: t.bgCard,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: ValueKey('sync_sem_${s.semesters.length}_$_syncSem'),
                            initialValue: s.semesters.contains(_syncSem) ? _syncSem : '',
                            decoration: const InputDecoration(
                              labelText: 'Semester to Sync',
                              isDense: true,
                            ),
                            items: [
                              const DropdownMenuItem(value: '', child: Text('All Semesters')),
                              ...s.semesters.map((sem) => DropdownMenuItem(value: sem, child: Text(sem))),
                            ],
                            onChanged: s.syncRunning ? null : (v) => setState(() => _syncSem = v ?? ''),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: s.syncRunning ? s.cancelMaterialsSync : () => _startSync(),
                          icon: Icon(s.syncRunning ? Icons.stop : Icons.sync, size: 16),
                          label: Text(s.syncRunning ? 'Stop' : 'Sync'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(s.syncStatusText, style: TextStyle(fontSize: 11.5, color: t.textSubtle)),
                    if (s.syncRunning && s.syncProgress != null) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: (s.syncProgress!.progress / 100).clamp(0.0, 1.0)),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Tabs: Library / Saved / Recent
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'library', label: Text('Library')),
                  ButtonSegment(value: 'saved', label: Text('Saved')),
                  ButtonSegment(value: 'recent', label: Text('Recent')),
                ],
                selected: {_tab},
                onSelectionChanged: (v) => setState(() => _tab = v.first),
                showSelectedIcon: false,
              ),
              if (_tab == 'library') ...[
                const SizedBox(height: 8),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Search courses & slides…',
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                ),
              ],
              const SizedBox(height: 8),
              Expanded(
                child: _tab == 'library'
                    ? _buildLibraryTree(s, t)
                    : _buildBookmarkOrRecentList(s, t, _tab == 'saved'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBookmarkOrRecentList(AppState s, BetterThemeTokens t, bool isSaved) {
    final items = isSaved ? s.bookmarks : s.recentFiles;
    final pins = isSaved ? s.pageNotes.where((n) => n.pinned || n.noteText.trim().isNotEmpty).toList() : const <PageNoteRecord>[];
    if (items.isEmpty && pins.isEmpty) {
      return Center(
        child: Text(
          isSaved ? 'No saved or pinned slides yet.' : 'No recently viewed slides yet.',
          style: TextStyle(color: t.textDim),
        ),
      );
    }
    return ListView(
      controller: widget.scrollController,
      children: [
        if (pins.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
            child: Text('PINNED PAGES & NOTES', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: t.textDim)),
          ),
          ...pins.map((pn) => ListTile(
                leading: Icon(pn.pinned ? Icons.push_pin : Icons.sticky_note_2, color: BetterThemeTokens.warnText, size: 19),
                title: Text('${pn.title.isNotEmpty ? pn.title : pn.filePath.split('/').last} · p.${pn.pageNumber}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: pn.noteText.isNotEmpty
                    ? Text(pn.noteText, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: t.textSubtle))
                    : null,
                onTap: () => widget.onSelectSlide(pn.filePath, pn.title, pn.breadcrumb, pn.pageNumber),
              )),
          const Divider(height: 16),
        ],
        ...items.map((bm) => ListTile(
              leading: Icon(isSaved ? Icons.star : Icons.history, color: t.accent),
              title: Text(bm.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${bm.breadcrumb} · p.${bm.pageNumber}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: t.textDim)),
              onTap: () => widget.onSelectSlide(bm.filePath, bm.title, bm.breadcrumb, bm.pageNumber),
            )),
      ],
    );
  }

  Widget _buildLibraryTree(AppState s, BetterThemeTokens t) {
    if (s.courses.isEmpty) {
      return Center(
        child: Text(
          'No slides downloaded yet.\nTap Sync above or sync from your Mac in Settings.',
          textAlign: TextAlign.center,
          style: TextStyle(color: t.textDim),
        ),
      );
    }

    final semWidgets = <Widget>[];
    s.courses.forEach((semName, subjectsObj) {
      if (subjectsObj is! Map) return;
      final subjWidgets = <Widget>[];
      subjectsObj.forEach((subjKey, subjMap) {
        if (subjMap is! Map) return;
        final subjTitle = (subjMap['title'] ?? subjKey).toString();
        final subjId = subjMap['id']?.toString();
        final units = subjMap['units'];
        if (units is! Map) return;

        final unitWidgets = <Widget>[];
        units.forEach((unitName, classesList) {
          if (classesList is! List) return;
          final fileTiles = <Widget>[];
          for (final lec in classesList) {
            if (lec is! Map || lec['files'] is! List) continue;
            for (final f in lec['files'] as List) {
              if (f is! Map) continue;
              final fname = (f['name'] ?? '').toString();
              final fpath = (f['path'] ?? '').toString();
              if (!fname.toLowerCase().endsWith('.pdf') && !fpath.toLowerCase().endsWith('.pdf')) continue;
              final haystack = '$semName $subjKey $subjTitle $unitName ${lec['title']} $fname'.toLowerCase();
              if (_query.isNotEmpty && !haystack.contains(_query)) continue;
              final isComb = lec['class_no'] == 0 || fname.contains('[Combined]');
              final displayTitle = isComb ? '📚 All Lectures Combined ($unitName)' : fname;
              final existsLocally = File(s.storage.resolveSlideAbsolutePath(fpath)).existsSync();

              fileTiles.add(ListTile(
                dense: true,
                leading: Icon(
                  isComb ? Icons.library_books : Icons.picture_as_pdf,
                  size: 18,
                  color: existsLocally ? t.accent : t.textDim,
                ),
                title: Text(displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                subtitle: existsLocally ? null : Text('Not on device (Sync needed)', style: TextStyle(fontSize: 10, color: t.textDim)),
                onTap: () {
                  if (!existsLocally) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('File not downloaded to this device yet. Run Sync first.')),
                    );
                    return;
                  }
                  widget.onSelectSlide(fpath, displayTitle, '$semName / $subjTitle / $unitName', 1);
                },
              ));
            }
          }
          if (fileTiles.isNotEmpty) {
            unitWidgets.add(ExpansionTile(
              initiallyExpanded: _query.isNotEmpty,
              title: Text(unitName.toString(), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              children: fileTiles,
            ));
          }
        });

        if (unitWidgets.isNotEmpty) {
          subjWidgets.add(ExpansionTile(
            initiallyExpanded: _query.isNotEmpty,
            title: Text(subjTitle, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            trailing: subjId != null
                ? IconButton(
                    icon: const Icon(Icons.sync, size: 18),
                    tooltip: 'Sync subject',
                    onPressed: s.syncRunning ? null : () => _startSync(subjectId: subjId),
                  )
                : null,
            children: unitWidgets,
          ));
        }
      });

      if (subjWidgets.isNotEmpty) {
        semWidgets.add(ExpansionTile(
          initiallyExpanded: true,
          title: Text(semName, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.accent)),
          children: subjWidgets,
        ));
      }
    });

    if (semWidgets.isEmpty) {
      return Center(child: Text('No matching PDFs found.', style: TextStyle(color: t.textDim)));
    }
    return ListView(controller: widget.scrollController, children: semWidgets);
  }
}

class _StudyCopilotSheet extends StatefulWidget {
  final AppState state;
  final int pageCount;
  final ScrollController scrollController;
  final ValueChanged<int> onJumpPage;
  final VoidCallback onOpenFullAi;
  final bool isSidePanel;
  final VoidCallback? onClose;

  const _StudyCopilotSheet({
    required this.state,
    required this.pageCount,
    required this.scrollController,
    required this.onJumpPage,
    required this.onOpenFullAi,
    this.isSidePanel = false,
    this.onClose,
  });

  @override
  State<_StudyCopilotSheet> createState() => _StudyCopilotSheetState();
}

class _StudyCopilotSheetState extends State<_StudyCopilotSheet> {
  final _ctrl = TextEditingController();
  String _mode = 'page'; // page | file | subject
  bool _listening = false;

  @override
  void dispose() {
    widget.state.speechService.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _ctrl.text).trim();
    if (text.isEmpty) return;
    if (preset == null) _ctrl.clear();
    await widget.state.askStudySlideAi(question: text, mode: _mode);
  }

  Future<void> _toggleVoice() async {
    try {
      final spoken = await widget.state.speechService.toggleDictation(
        onPartial: (txt) {
          if (!mounted) return;
          setState(() {
            _ctrl.text = txt;
            _ctrl.selection = TextSelection.collapsed(offset: txt.length);
          });
        },
        onStateChanged: (listening) {
          if (mounted) setState(() => _listening = listening);
        },
      );
      if (spoken != null && spoken.isNotEmpty) {
        _ctrl.text = spoken;
        await _send();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  void _openVisualLightbox(AiVisualAttachment vis) {
    final t = widget.state.theme;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: t.bgCard,
        insetPadding: const EdgeInsets.all(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      vis.caption.isNotEmpty ? vis.caption : vis.sourceLabel,
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: t.textMain),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.0,
                  child: vis.localBytes != null
                      ? Image.memory(vis.localBytes!, fit: BoxFit.contain)
                      : Image.network(vis.url, fit: BoxFit.contain),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (ctx, _) {
        final s = widget.state;
        final t = s.theme;
        return Column(
          children: [
            if (!widget.isSidePanel) ...[
              const SizedBox(height: 8),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: t.borderSubtle,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
            Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                widget.isSidePanel ? 6 : 8,
                8,
                widget.isSidePanel ? 4 : 6,
              ),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome, size: 17, color: t.accent),
                  const SizedBox(width: 7),
                  Text('Slide Copilot', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: t.textMain)),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: t.bgSurface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: t.borderSubtle),
                    ),
                    child: Text(
                      'Page ${s.currentPdfPage} / ${widget.pageCount}',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: t.textSubtle),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Quiz / Flashcards',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.quiz_outlined, size: 18, color: t.accent),
                    onPressed: () {
                      final docPath = s.currentDocPath ?? '';
                      final parts = docPath.replaceAll('\\', '/').split('/');
                      showStudySetModalSheet(
                        context: context,
                        state: s,
                        scope: _mode == 'subject' ? 'subject' : 'file',
                        semester: parts.length >= 2 ? parts[0] : '',
                        subject: parts.length >= 3 ? parts[1] : '',
                        filePath: docPath,
                        currentPage: s.currentPdfPage,
                      );
                    },
                  ),
                  if (s.studyAiMessages.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear chat',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.delete_outline, size: 18, color: t.textDim),
                      onPressed: s.clearStudyAiChat,
                    ),
                  IconButton(
                    tooltip: 'Open full Ask AI tab',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.open_in_new, size: 18, color: t.textSubtle),
                    onPressed: widget.onOpenFullAi,
                  ),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close, size: 19, color: t.textSubtle),
                    onPressed: widget.onClose ?? () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: t.borderSubtle),
            Expanded(
              child: s.studyAiMessages.isEmpty && !s.studyAiAsking
                  ? ListView(
                      controller: widget.scrollController,
                      padding: const EdgeInsets.all(16),
                      children: [
                        Text(
                          'Ask about the exact slide you are viewing (diagrams & text attached), or tell the AI to add an assignment.',
                          style: TextStyle(fontSize: 13, height: 1.45, color: t.textSubtle),
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ActionChip(
                              label: const Text("What's on this slide?"),
                              onPressed: () => _send("What's this thing I'm looking at? Explain this slide clearly."),
                            ),
                            ActionChip(
                              label: const Text('Key takeaways'),
                              onPressed: () => _send('Summarize the key points and formulas on this page.'),
                            ),
                            ActionChip(
                              label: const Text('Quiz me'),
                              onPressed: () => _send('Create 3 exam-style questions with answers from this slide.'),
                            ),
                          ],
                        ),
                      ],
                    )
                  : ListView.builder(
                      controller: widget.scrollController,
                      padding: const EdgeInsets.all(14),
                      itemCount: s.studyAiMessages.length + (s.studyAiAsking ? 1 : 0),
                      itemBuilder: (c, idx) {
                        if (idx >= s.studyAiMessages.length) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                                const SizedBox(width: 10),
                                Text('Inspecting slide page ${s.currentPdfPage}…', style: TextStyle(fontSize: 13, color: t.textSubtle)),
                              ],
                            ),
                          );
                        }
                        final msg = s.studyAiMessages[idx];
                        if (msg.role == 'user') {
                          return Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                              constraints: BoxConstraints(
                                maxWidth: widget.isSidePanel
                                    ? 270
                                    : MediaQuery.of(context).size.width * 0.78,
                              ),
                              decoration: BoxDecoration(
                                color: t.bgSurface,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: t.borderSubtle),
                              ),
                              child: SelectableText(msg.text, style: TextStyle(fontSize: 13.5, color: t.textMain)),
                            ),
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (msg.meta.isNotEmpty) ...[
                                Text(msg.meta, style: TextStyle(fontSize: 10.5, color: t.textDim)),
                                const SizedBox(height: 4),
                              ],
                              AiRichText(
                                text: msg.text,
                                theme: t,
                                sources: msg.sources,
                                activeDocPath: s.currentDocPath,
                                fontSize: 13.5,
                                onTapCitation: (fp, title, crumb, page) {
                                  if (fp == null || fp == s.currentDocPath) {
                                    widget.onJumpPage(page);
                                  } else {
                                    Navigator.pop(context);
                                    s.openSlide(fp, title: title ?? '', breadcrumb: crumb ?? '', page: page);
                                  }
                                },
                              ),
                              if (msg.addedAssignments.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: msg.addedAssignments.map((asg) {
                                    return Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: BetterThemeTokens.safe.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(color: BetterThemeTokens.safe.withValues(alpha: 0.35)),
                                      ),
                                      child: Text(
                                        '✓ Added: ${asg.title} (${asg.subject} · Due ${asg.dueDate})',
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: BetterThemeTokens.safeText),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                              if (msg.visuals.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                SizedBox(
                                  height: 155,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: msg.visuals.length,
                                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                                    itemBuilder: (c2, vi) {
                                      final vis = msg.visuals[vi];
                                      return GestureDetector(
                                        onTap: () => _openVisualLightbox(vis),
                                        child: Container(
                                          width: 195,
                                          decoration: BoxDecoration(
                                            color: t.bgCard,
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: t.borderSubtle),
                                          ),
                                          clipBehavior: Clip.antiAlias,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Expanded(
                                                child: Container(
                                                  width: double.infinity,
                                                  color: const Color(0xFF0D0F14),
                                                  child: vis.localBytes != null
                                                      ? Image.memory(vis.localBytes!, fit: BoxFit.cover)
                                                      : Image.network(vis.url, fit: BoxFit.cover),
                                                ),
                                              ),
                                              Padding(
                                                padding: const EdgeInsets.all(6),
                                                child: Text(
                                                  vis.caption,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(fontSize: 11, color: t.textSubtle),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
            Container(
              margin: EdgeInsets.fromLTRB(
                widget.isSidePanel ? 10 : 12,
                4,
                widget.isSidePanel ? 10 : 12,
                widget.isSidePanel ? 8 : 12,
              ),
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              decoration: BoxDecoration(
                color: t.bgCard,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: t.borderSubtle),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _ctrl,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    style: TextStyle(fontSize: 13.5, color: t.textMain),
                    decoration: InputDecoration(
                      hintText: 'Ask what you are looking at, or add an assignment…',
                      hintStyle: TextStyle(fontSize: 13, color: t.textDim),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _mode,
                          isDense: true,
                          style: TextStyle(fontSize: 11.5, color: t.textSubtle),
                          dropdownColor: t.bgCard,
                          items: const [
                            DropdownMenuItem(value: 'page', child: Text('This Page + Visual')),
                            DropdownMenuItem(value: 'file', child: Text('Whole PDF')),
                            DropdownMenuItem(value: 'subject', child: Text('Subject')),
                          ],
                          onChanged: (v) => setState(() => _mode = v ?? 'page'),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: _listening ? 'Stop & send voice' : 'Speak question',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          _listening ? Icons.stop_circle : Icons.mic_none_outlined,
                          size: 20,
                          color: _listening ? BetterThemeTokens.dangerText : t.textSubtle,
                        ),
                        onPressed: s.studyAiAsking ? null : _toggleVoice,
                      ),
                      IconButton.filled(
                        onPressed: s.studyAiAsking ? null : () => _send(),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(32, 32),
                          padding: EdgeInsets.zero,
                        ),
                        icon: const Icon(Icons.arrow_upward, size: 17),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
