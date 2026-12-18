import 'dart:async';

import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';

Future<void> showStudySetModalSheet({
  required BuildContext context,
  required AppState state,
  String scope = 'all',
  String semester = '',
  String subject = '',
  String unit = '',
  String filePath = '',
  int? currentPage,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: state.theme.bgApp,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => _StudySetSheetBody(
        state: state,
        scrollController: scrollCtrl,
        scope: scope,
        semester: semester,
        subject: subject,
        unit: unit,
        filePath: filePath,
        currentPage: currentPage,
      ),
    ),
  );
}

class _StudySetSheetBody extends StatefulWidget {
  final AppState state;
  final ScrollController scrollController;
  final String scope;
  final String semester;
  final String subject;
  final String unit;
  final String filePath;
  final int? currentPage;

  const _StudySetSheetBody({
    required this.state,
    required this.scrollController,
    required this.scope,
    required this.semester,
    required this.subject,
    required this.unit,
    required this.filePath,
    required this.currentPage,
  });

  @override
  State<_StudySetSheetBody> createState() => _StudySetSheetBodyState();
}

class _StudySetSheetBodyState extends State<_StudySetSheetBody> {
  String _mode = 'flashcards';
  String _qType = 'mixed';
  int _count = 8;
  bool _timed = false;
  bool _loading = false;
  String? _error;

  List<StudySetItem> _items = [];
  int _idx = 0;
  bool _flipped = false;
  bool _revealed = false;
  int? _selectedOpt;
  int _score = 0;
  final List<String> _sessionMissed = [];

  Timer? _timer;
  int _secLeft = 45;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _startTimerIfNeeded() {
    _stopTimer();
    if (_mode != 'quiz' || !_timed) return;
    _secLeft = 45;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() {
        _secLeft--;
        if (_secLeft <= 0) {
          _stopTimer();
          _revealed = true;
          if (_idx < _items.length) {
            _markResult(_items[_idx].topic, false);
          }
        }
      });
    });
  }

  Future<void> _generate({List<String> focusTopics = const []}) async {
    _stopTimer();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.state.aiService.generateStudySet(
        courses: widget.state.courses,
        mode: _mode,
        questionType: _qType,
        scope: widget.scope,
        semester: widget.semester,
        subject: widget.subject,
        unit: widget.unit,
        filePath: widget.filePath,
        currentPage: widget.currentPage,
        count: _count,
        focusTopics: focusTopics,
      );
      if (!mounted) return;
      setState(() {
        _items = list;
        _idx = 0;
        _flipped = false;
        _revealed = false;
        _selectedOpt = null;
        _score = 0;
        _sessionMissed.clear();
      });
      _startTimerIfNeeded();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _markResult(String topic, bool gotIt) {
    if (!gotIt && topic.isNotEmpty && !_sessionMissed.contains(topic)) {
      _sessionMissed.add(topic);
    }
    widget.state.recordStudyTopicResult(topic, gotIt);
  }

  void _nextItem() {
    setState(() {
      _idx++;
      _flipped = false;
      _revealed = false;
      _selectedOpt = null;
    });
    if (_idx < _items.length) {
      _startTimerIfNeeded();
    } else {
      _stopTimer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (ctx, _) {
        final s = widget.state;
        final t = s.theme;
        final missedSaved = s.missedStudyTopics;

        return Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(color: t.borderSubtle, borderRadius: BorderRadius.circular(2)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
              child: Row(
                children: [
                  Icon(Icons.quiz_outlined, size: 18, color: t.accent),
                  const SizedBox(width: 8),
                  Text('Quiz & Flashcards',
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: t.textMain)),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: t.borderSubtle),
            Expanded(
              child: ListView(
                controller: widget.scrollController,
                padding: const EdgeInsets.all(14),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'flashcards', label: Text('Flashcards')),
                          ButtonSegment(value: 'quiz', label: Text('Quiz')),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (v) => setState(() => _mode = v.first),
                        showSelectedIcon: false,
                      ),
                      if (_mode == 'quiz') ...[
                        DropdownButton<String>(
                          value: _qType,
                          isDense: true,
                          dropdownColor: t.bgCard,
                          items: const [
                            DropdownMenuItem(value: 'mixed', child: Text('Mixed')),
                            DropdownMenuItem(value: 'mcq', child: Text('MCQs (1m)')),
                            DropdownMenuItem(value: '2-mark', child: Text('2-Mark')),
                            DropdownMenuItem(value: '4-mark', child: Text('4-Mark')),
                          ],
                          onChanged: (v) => setState(() => _qType = v ?? 'mixed'),
                        ),
                        FilterChip(
                          label: const Text('Timed 45s'),
                          selected: _timed,
                          onSelected: (v) => setState(() => _timed = v),
                        ),
                      ],
                      DropdownButton<int>(
                        value: _count,
                        isDense: true,
                        dropdownColor: t.bgCard,
                        items: const [
                          DropdownMenuItem(value: 5, child: Text('5 items')),
                          DropdownMenuItem(value: 8, child: Text('8 items')),
                          DropdownMenuItem(value: 12, child: Text('12 items')),
                        ],
                        onChanged: (v) => setState(() => _count = v ?? 8),
                      ),
                    ],
                  ),
                  if (missedSaved.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: BetterThemeTokens.warn.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: BetterThemeTokens.warn.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        'Missed topics to review: ${missedSaved.take(6).join(', ')}',
                        style: const TextStyle(fontSize: 12, color: BetterThemeTokens.warnText),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _loading ? null : () => _generate(),
                        icon: const Icon(Icons.auto_awesome, size: 15),
                        label: Text(_loading ? 'Generating…' : 'Generate'),
                      ),
                      if (missedSaved.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: _loading ? null : () => _generate(focusTopics: missedSaved),
                          child: const Text('Drill Missed'),
                        ),
                      ],
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: const TextStyle(color: BetterThemeTokens.dangerText, fontSize: 12.5)),
                  ],
                  if (_items.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    if (_idx >= _items.length)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            children: [
                              Text('Session Complete',
                                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: t.textMain)),
                              const SizedBox(height: 8),
                              Text('Score: $_score / ${_items.length}',
                                  style: TextStyle(fontSize: 15, color: t.accent, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 8),
                              Text(
                                _sessionMissed.isEmpty
                                    ? 'All topics cleared!'
                                    : 'Saved for review: ${_sessionMissed.join(', ')}',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 12.5, color: t.textSubtle),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      _buildActiveItemCard(t, _items[_idx]),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildActiveItemCard(BetterThemeTokens t, StudySetItem item) {
    if (_mode == 'flashcards') {
      return Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Card ${_idx + 1} / ${_items.length} · ${item.topic}',
                  style: TextStyle(fontSize: 12, color: t.textSubtle)),
              Chip(label: Text('p.${item.page}', style: const TextStyle(fontSize: 11)), visualDensity: VisualDensity.compact),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => _flipped = !_flipped),
            borderRadius: BorderRadius.circular(14),
            child: Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: 190),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: t.bgSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: t.borderSubtle),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _flipped ? 'ANSWER (tap to flip)' : 'PROMPT (tap to flip)',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: t.textDim),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _flipped ? item.answer : item.front,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: t.textMain, height: 1.45),
                  ),
                  if (_flipped && item.explanation.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(item.explanation, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: t.textSubtle)),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              OutlinedButton(
                onPressed: () {
                  _markResult(item.topic, false);
                  _nextItem();
                },
                style: OutlinedButton.styleFrom(foregroundColor: BetterThemeTokens.dangerText),
                child: const Text('✕ Missed it'),
              ),
              TextButton(onPressed: () => setState(() => _flipped = !_flipped), child: const Text('Flip')),
              FilledButton(
                onPressed: () {
                  _score++;
                  _markResult(item.topic, true);
                  _nextItem();
                },
                child: const Text('✓ Got it'),
              ),
            ],
          ),
        ],
      );
    }

    final isMcq = item.type == 'mcq' && item.options.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('Q${_idx + 1}/${_items.length} · ${item.topic} (${item.marks}m)',
                      style: TextStyle(fontSize: 12, color: t.textSubtle)),
                ),
                if (_timed)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text('${_secLeft.clamp(0, 99)}s',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.accent)),
                  ),
                Text('p.${item.page}', style: TextStyle(fontSize: 11, color: t.textDim)),
              ],
            ),
            const SizedBox(height: 10),
            Text(item.question, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: t.textMain)),
            const SizedBox(height: 12),
            if (isMcq)
              ...List.generate(item.options.length, (oi) {
                final locked = _selectedOpt != null || _revealed;
                final isCorrect = oi == (item.correctIndex ?? 0);
                final isChosen = oi == _selectedOpt;
                Color? borderCol = t.borderSubtle;
                if (locked && isCorrect) borderCol = BetterThemeTokens.safe;
                if (locked && isChosen && !isCorrect) borderCol = BetterThemeTokens.danger;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    onTap: locked
                        ? null
                        : () {
                            _stopTimer();
                            final ok = oi == (item.correctIndex ?? 0);
                            setState(() {
                              _selectedOpt = oi;
                              _revealed = true;
                              if (ok) _score++;
                            });
                            _markResult(item.topic, ok);
                          },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: t.bgSurface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: borderCol, width: locked && (isCorrect || isChosen) ? 1.5 : 1),
                      ),
                      child: Text('${String.fromCharCode(65 + oi)}. ${item.options[oi]}',
                          style: TextStyle(fontSize: 13, color: t.textMain)),
                    ),
                  ),
                );
              })
            else ...[
              if (!_revealed)
                OutlinedButton(
                  onPressed: () {
                    _stopTimer();
                    setState(() => _revealed = true);
                  },
                  child: const Text('Show Model Answer'),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: t.bgSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: t.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.answer, style: TextStyle(fontSize: 13, color: t.textMain, height: 1.45)),
                      if (item.explanation.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(item.explanation, style: TextStyle(fontSize: 11.5, color: t.textSubtle)),
                      ],
                    ],
                  ),
                ),
            ],
            if (_revealed) ...[
              if (isMcq && item.explanation.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(item.explanation, style: TextStyle(fontSize: 12, color: t.textSubtle)),
              ],
              const SizedBox(height: 10),
              if (!isMcq)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    OutlinedButton(
                      onPressed: () {
                        _markResult(item.topic, false);
                        _nextItem();
                      },
                      style: OutlinedButton.styleFrom(foregroundColor: BetterThemeTokens.dangerText),
                      child: const Text('✕ Need Review'),
                    ),
                    FilledButton(
                      onPressed: () {
                        _score++;
                        _markResult(item.topic, true);
                        _nextItem();
                      },
                      child: const Text('✓ Got It'),
                    ),
                  ],
                )
              else
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(onPressed: _nextItem, child: const Text('Next →')),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
