import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../services/ai_service.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import '../widgets/ai_rich_text.dart';
import '../widgets/study_set_sheet.dart';

class AiScreen extends StatefulWidget {
  final AppState state;
  final VoidCallback onOpenSettings;
  final String? initialScope;

  const AiScreen({
    super.key,
    required this.state,
    required this.onOpenSettings,
    this.initialScope,
  });

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  final _qCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  String _scope = 'all';
  String _semester = '';
  String _subject = '';
  String _unit = '';
  bool _indexing = false;
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialScope != null) _scope = widget.initialScope!;
    _syncScopeSelections();
  }

  @override
  void dispose() {
    widget.state.speechService.cancel();
    _qCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AiScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialScope != null && widget.initialScope != oldWidget.initialScope) {
      _scope = widget.initialScope!;
    }
    _syncScopeSelections();
  }

  void _syncScopeSelections() {
    final courses = widget.state.courses;
    final sems = courses.keys.toList();
    if (_semester.isEmpty || !sems.contains(_semester)) {
      _semester = sems.isNotEmpty ? sems.first : '';
    }
    final subjEntries = (courses[_semester] as Map?)?.entries.toList() ?? [];
    final subjTitles = subjEntries
        .map((e) => ((e.value is Map ? e.value['title'] : null) ?? e.key).toString())
        .toList();
    if (_subject.isEmpty || !subjTitles.contains(_subject)) {
      _subject = subjTitles.isNotEmpty ? subjTitles.first : '';
    }
    Map? matchedSubj;
    for (final e in subjEntries) {
      final t = ((e.value is Map ? e.value['title'] : null) ?? e.key).toString();
      if (t == _subject && e.value is Map) {
        matchedSubj = e.value as Map;
        break;
      }
    }
    final units = (matchedSubj?['units'] as Map?)?.keys.map((k) => k.toString()).toList() ?? [];
    if (_unit.isEmpty || !units.contains(_unit)) {
      _unit = units.isNotEmpty ? units.first : '';
    }
  }

  Future<void> _indexAll() async {
    setState(() => _indexing = true);
    try {
      final res = await widget.state.indexSlidesForAi();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Indexed ${res.filesIndexed} PDFs (${res.pagesWithText} pages across ${res.subjectsCount} subjects).'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Index error: $e')));
      }
    } finally {
      if (mounted) setState(() => _indexing = false);
    }
  }

  Future<void> _ask([String? preset]) async {
    final text = (preset ?? _qCtrl.text).trim();
    if (text.isEmpty) return;
    if (_scope == 'file' && widget.state.currentDocPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Open a PDF in Study Space first, or select "All Slides".')),
      );
      return;
    }
    if (preset == null) _qCtrl.clear();
    await widget.state.askAi(
      question: text,
      scope: _scope,
      semester: _semester,
      subject: _subject,
      unit: _unit,
      filePath: widget.state.currentDocPath ?? '',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _toggleVoice() async {
    try {
      final spoken = await widget.state.speechService.toggleDictation(
        onPartial: (txt) {
          if (!mounted) return;
          setState(() {
            _qCtrl.text = txt;
            _qCtrl.selection = TextSelection.collapsed(offset: txt.length);
          });
        },
        onStateChanged: (listening) {
          if (mounted) setState(() => _listening = listening);
        },
      );
      if (spoken != null && spoken.isNotEmpty) {
        _qCtrl.text = spoken;
        await _ask();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    _syncScopeSelections();

    final courses = s.courses;
    final sems = courses.keys.toList();
    final subjEntries = (courses[_semester] as Map?)?.entries.toList() ?? [];
    final subjTitles = subjEntries
        .map((e) => ((e.value is Map ? e.value['title'] : null) ?? e.key).toString())
        .toList();
    Map? matchedSubj;
    for (final e in subjEntries) {
      final title = ((e.value is Map ? e.value['title'] : null) ?? e.key).toString();
      if (title == _subject && e.value is Map) {
        matchedSubj = e.value as Map;
        break;
      }
    }
    final units = (matchedSubj?['units'] as Map?)?.keys.map((k) => k.toString()).toList() ?? [];

    final aiCfg = s.aiService.config;
    final provLabel = (kAiProviders[aiCfg.provider]?.label ?? aiCfg.provider).split('(').first.trim();
    final mq = MediaQuery.of(context);
    final compactLandscape = mq.orientation == Orientation.landscape && mq.size.height < 520;

    return Column(
      children: [
        // Slim Header Bar
        Padding(
          padding: EdgeInsets.fromLTRB(14, compactLandscape ? 6 : 10, 14, compactLandscape ? 4 : 6),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: widget.onOpenSettings,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: t.bgSurface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: t.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: aiCfg.isReady ? BetterThemeTokens.safeText : BetterThemeTokens.warnText,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            aiCfg.isReady
                                ? '$provLabel · ${aiCfg.activeModel}'
                                : '$provLabel · Set API Key',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: t.textMain),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.chevron_right, size: 15, color: t.textDim),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${s.aiTotalPdfs} PDFs',
                style: TextStyle(fontSize: 11, color: t.textDim),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Quiz / Flashcards',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.quiz_outlined, size: 18, color: t.accent),
                onPressed: () => showStudySetModalSheet(
                  context: context,
                  state: s,
                  scope: _scope,
                  semester: _semester,
                  subject: _subject,
                  unit: _unit,
                  filePath: _scope == 'file' ? (s.currentDocPath ?? '') : '',
                  currentPage: _scope == 'file' ? s.currentPdfPage : null,
                ),
              ),
              TextButton(
                onPressed: _indexing ? null : _indexAll,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                ),
                child: Text(_indexing ? 'Indexing…' : 'Reindex', style: const TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
        ),

        // Chat Feed
        Expanded(
          child: s.aiMessages.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(compactLandscape ? 12 : 20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Column(
                        children: [
                          Text(
                            'What do you want to study?',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: compactLandscape ? 17 : 20,
                              fontWeight: FontWeight.w600,
                              color: t.textMain,
                            ),
                          ),
                          SizedBox(height: compactLandscape ? 4 : 6),
                          Text(
                            'Ask across your slides, view slide snapshots & diagrams, or ask to generate one.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: t.textSubtle),
                          ),
                          SizedBox(height: compactLandscape ? 10 : 18),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              ActionChip(
                                label: const Text('Overview all slides'),
                                onPressed: () => _ask('What subjects and topics are covered across all my available slides?'),
                              ),
                              ActionChip(
                                label: const Text('Summarize concepts'),
                                onPressed: () => _ask('Summarize the key concepts and definitions from these slides.'),
                              ),
                              ActionChip(
                                label: const Text('Explain visually'),
                                onPressed: () => _ask('Explain a core concept from the slides visually using diagrams.'),
                              ),
                              ActionChip(
                                label: const Text('Practice questions'),
                                onPressed: () => _ask('Create 5 exam-style practice questions with answers from these slides.'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  itemCount: s.aiMessages.length + (s.aiAsking ? 1 : 0),
                  itemBuilder: (ctx, i) {
                    if (i >= s.aiMessages.length) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text('Searching slides and preparing answer…', style: TextStyle(color: t.textSubtle, fontSize: 13)),
                          ],
                        ),
                      );
                    }

                    final msg = s.aiMessages[i];
                    final isUser = msg.role == 'user';
                    if (isUser) {
                      return Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.of(context).size.width * 0.78,
                          ),
                          decoration: BoxDecoration(
                            color: t.bgSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: t.borderSubtle),
                          ),
                          child: SelectableText(
                            msg.text,
                            style: TextStyle(fontSize: 13.5, height: 1.45, color: t.textMain),
                          ),
                        ),
                      );
                    }

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 18),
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
                            fontSize: 14,
                            onTapCitation: (fp, title, crumb, page) {
                              if (fp == null || fp.isEmpty) return;
                              s.mirrorMainAiToStudyCopilot();
                              s.openSlide(
                                fp,
                                title: title ?? '',
                                breadcrumb: crumb ?? '',
                                page: page,
                                switchToStudyTab: true,
                              );
                            },
                          ),
                          if (msg.visuals.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            SizedBox(
                              height: 170,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: msg.visuals.length,
                                separatorBuilder: (_, _) => const SizedBox(width: 10),
                                itemBuilder: (ctx, vi) {
                                  final vis = msg.visuals[vi];
                                  return GestureDetector(
                                    onTap: () => _openVisualLightbox(vis),
                                    child: Container(
                                      width: 210,
                                      decoration: BoxDecoration(
                                        color: t.bgCard,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: t.borderSubtle),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: SizedBox(
                                              width: double.infinity,
                                              child: vis.localBytes != null
                                                  ? Image.memory(vis.localBytes!, fit: BoxFit.cover)
                                                  : Image.network(
                                                      vis.url,
                                                      fit: BoxFit.cover,
                                                      errorBuilder: (_, _, _) => Center(
                                                        child: Icon(Icons.broken_image_outlined, color: t.textDim),
                                                      ),
                                                    ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  vis.sourceLabel.isNotEmpty ? vis.sourceLabel : vis.kind.toUpperCase(),
                                                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: t.textDim),
                                                ),
                                                Text(
                                                  vis.caption,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(fontSize: 11, color: t.textSubtle),
                                                ),
                                              ],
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
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: BetterThemeTokens.safeText,
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),

        // Compact Composer Card
        SafeArea(
          top: false,
          child: Container(
            margin: EdgeInsets.fromLTRB(12, 4, 12, compactLandscape ? 6 : 10),
            padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
          decoration: BoxDecoration(
            color: t.bgCard,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: t.borderSubtle),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _qCtrl,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                style: TextStyle(fontSize: 13.5, color: t.textMain),
                decoration: InputDecoration(
                  hintText: 'Ask about your slides, or request a diagram…',
                  hintStyle: TextStyle(fontSize: 13, color: t.textDim),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(vertical: 4),
                  isDense: true,
                ),
                onSubmitted: (_) => _ask(),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: _scope,
                              isDense: true,
                              style: TextStyle(fontSize: 11.5, color: t.textSubtle),
                              dropdownColor: t.bgCard,
                              items: const [
                                DropdownMenuItem(value: 'all', child: Text('All Slides')),
                                DropdownMenuItem(value: 'semester', child: Text('Semester')),
                                DropdownMenuItem(value: 'subject', child: Text('Subject')),
                                DropdownMenuItem(value: 'unit', child: Text('Unit')),
                                DropdownMenuItem(value: 'file', child: Text('Open Slide')),
                              ],
                              onChanged: (v) => setState(() => _scope = v ?? 'all'),
                            ),
                          ),
                          if (['semester', 'subject', 'unit'].contains(_scope) && sems.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: sems.contains(_semester) ? _semester : null,
                                isDense: true,
                                style: TextStyle(fontSize: 11.5, color: t.textSubtle),
                                dropdownColor: t.bgCard,
                                items: sems.map((sem) => DropdownMenuItem(value: sem, child: Text(sem))).toList(),
                                onChanged: (v) => setState(() {
                                  _semester = v ?? '';
                                  _subject = '';
                                  _unit = '';
                                }),
                              ),
                            ),
                          ],
                          if (['subject', 'unit'].contains(_scope) && subjTitles.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: subjTitles.contains(_subject) ? _subject : null,
                                isDense: true,
                                style: TextStyle(fontSize: 11.5, color: t.textSubtle),
                                dropdownColor: t.bgCard,
                                items: subjTitles.map((sub) => DropdownMenuItem(value: sub, child: Text(sub))).toList(),
                                onChanged: (v) => setState(() {
                                  _subject = v ?? '';
                                  _unit = '';
                                }),
                              ),
                            ),
                          ],
                          if (_scope == 'unit' && units.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: units.contains(_unit) ? _unit : null,
                                isDense: true,
                                style: TextStyle(fontSize: 11.5, color: t.textSubtle),
                                dropdownColor: t.bgCard,
                                items: units.map((u) => DropdownMenuItem(value: u, child: Text(u))).toList(),
                                onChanged: (v) => setState(() => _unit = v ?? ''),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (s.aiMessages.isNotEmpty)
                    IconButton(
                      tooltip: 'New chat',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.delete_outline, size: 18, color: t.textDim),
                      onPressed: s.clearAiChat,
                    ),
                  IconButton(
                    tooltip: _listening ? 'Stop & send voice question' : 'Speak question',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      _listening ? Icons.stop_circle : Icons.mic_none_outlined,
                      size: 20,
                      color: _listening ? BetterThemeTokens.dangerText : t.textSubtle,
                    ),
                    onPressed: s.aiAsking ? null : _toggleVoice,
                  ),
                  const SizedBox(width: 2),
                  IconButton.filled(
                    onPressed: s.aiAsking ? null : () => _ask(),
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
        ),
      ],
    );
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
}
