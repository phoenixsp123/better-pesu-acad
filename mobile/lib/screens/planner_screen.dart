import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import 'login_dialog.dart';

class PlannerScreen extends StatefulWidget {
  final AppState state;
  const PlannerScreen({super.key, required this.state});

  @override
  State<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends State<PlannerScreen> {
  String _section = 'timetable'; // timetable | assignments
  String _asgFilter = 'all'; // all | pending | completed
  bool _syncingTt = false;

  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  Future<void> _syncTimetable() async {
    if (!widget.state.isAuthenticated) {
      await showPesuLoginDialog(context, widget.state);
      if (!widget.state.isAuthenticated) return;
    }
    setState(() => _syncingTt = true);
    try {
      final cnt = await widget.state.syncTimetableFromPesu();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Synced $cnt timetable periods.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Timetable error: $e')));
      }
    } finally {
      if (mounted) setState(() => _syncingTt = false);
    }
  }

  Future<void> _showTimetableModal([TimetableEntry? existing]) async {
    var day = existing?.dayOfWeek ?? widget.state.selectedTimetableDay;
    final periodCtrl = TextEditingController(text: '${existing?.periodNumber ?? 1}');
    final codeCtrl = TextEditingController(text: existing?.subjectCode ?? '');
    final nameCtrl = TextEditingController(text: existing?.subjectName ?? '');
    final startCtrl = TextEditingController(text: existing?.startTime ?? '');
    final endCtrl = TextEditingController(text: existing?.endTime ?? '');
    final roomCtrl = TextEditingController(text: existing?.room ?? '');
    var isLab = existing?.isLab ?? false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: widget.state.theme.bgCard,
          title: Text(existing == null ? 'Add Timetable Period' : 'Edit Period'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        key: ValueKey('tt_day_$day'),
                        initialValue: day,
                        decoration: const InputDecoration(labelText: 'Day', isDense: true),
                        items: List.generate(
                          6,
                          (i) => DropdownMenuItem(value: i, child: Text(_dayNames[i])),
                        ),
                        onChanged: (v) => setLocal(() => day = v ?? 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: periodCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Period #', isDense: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: codeCtrl,
                        decoration: const InputDecoration(labelText: 'Code', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: roomCtrl,
                        decoration: const InputDecoration(labelText: 'Room', isDense: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Subject Name', isDense: true),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: startCtrl,
                        decoration: const InputDecoration(labelText: 'Start (08:45 AM)', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: endCtrl,
                        decoration: const InputDecoration(labelText: 'End (09:40 AM)', isDense: true),
                      ),
                    ),
                  ],
                ),
                CheckboxListTile(
                  value: isLab,
                  onChanged: (v) => setLocal(() => isLab = v ?? false),
                  title: const Text('Lab / Practical', style: TextStyle(fontSize: 13)),
                  contentPadding: EdgeInsets.zero,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      await widget.state.upsertTimetableEntry(TimetableEntry(
        id: existing?.id ?? 'tt_${DateTime.now().microsecondsSinceEpoch}',
        dayOfWeek: day,
        periodNumber: int.tryParse(periodCtrl.text.trim()) ?? 1,
        subjectCode: codeCtrl.text.trim(),
        subjectName: nameCtrl.text.trim(),
        startTime: startCtrl.text.trim(),
        endTime: endCtrl.text.trim(),
        room: roomCtrl.text.trim(),
        isLab: isLab,
      ));
      widget.state.setTimetableDay(day);
    }

    periodCtrl.dispose();
    codeCtrl.dispose();
    nameCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
    roomCtrl.dispose();
  }

  Future<void> _showAssignmentModal([AssignmentItem? existing]) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final subjCtrl = TextEditingController(text: existing?.subject ?? '');
    final dateCtrl = TextEditingController(
      text: existing?.dueDate ?? DateTime.now().add(const Duration(days: 3)).toIso8601String().substring(0, 10),
    );
    final notesCtrl = TextEditingController(text: existing?.notes ?? '');
    var priority = existing?.priority ?? 'medium';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: widget.state.theme.bgCard,
          title: Text(existing == null ? 'Add Assignment' : 'Edit Assignment'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(labelText: 'Title'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: subjCtrl,
                  decoration: const InputDecoration(labelText: 'Subject'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: dateCtrl,
                        decoration: const InputDecoration(labelText: 'Due Date (YYYY-MM-DD)'),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: DateTime.tryParse(dateCtrl.text) ?? DateTime.now(),
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            dateCtrl.text = picked.toIso8601String().substring(0, 10);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('asg_prio_$priority'),
                        initialValue: priority,
                        decoration: const InputDecoration(labelText: 'Priority', isDense: true),
                        items: const [
                          DropdownMenuItem(value: 'low', child: Text('Low')),
                          DropdownMenuItem(value: 'medium', child: Text('Medium')),
                          DropdownMenuItem(value: 'high', child: Text('High')),
                        ],
                        onChanged: (v) => setLocal(() => priority = v ?? 'medium'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: notesCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Notes (optional)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );

    if (saved == true && titleCtrl.text.trim().isNotEmpty && subjCtrl.text.trim().isNotEmpty) {
      await widget.state.upsertAssignment(AssignmentItem(
        id: existing?.id ?? 'asg_${DateTime.now().microsecondsSinceEpoch}',
        title: titleCtrl.text.trim(),
        subject: subjCtrl.text.trim(),
        dueDate: dateCtrl.text.trim(),
        priority: priority,
        status: existing?.status ?? 'pending',
        notes: notesCtrl.text.trim(),
      ));
    }

    titleCtrl.dispose();
    subjCtrl.dispose();
    dateCtrl.dispose();
    notesCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'timetable', icon: Icon(Icons.calendar_view_week, size: 16), label: Text('Timetable')),
              ButtonSegment(value: 'assignments', icon: Icon(Icons.assignment_turned_in, size: 16), label: Text('Assignments')),
            ],
            selected: {_section},
            onSelectionChanged: (v) => setState(() => _section = v.first),
          ),
        ),
        Expanded(
          child: _section == 'timetable' ? _buildTimetable(s, t) : _buildAssignments(s, t),
        ),
      ],
    );
  }

  Widget _buildTimetable(AppState s, BetterThemeTokens t) {
    final entries = s.timetableForDay(s.selectedTimetableDay);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _syncingTt ? null : _syncTimetable,
              icon: const Icon(Icons.sync, size: 16),
              label: Text(_syncingTt ? 'Syncing…' : 'Sync PESU'),
            ),
            OutlinedButton.icon(
              onPressed: () => _showTimetableModal(),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add Period'),
            ),
            if (entries.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => s.clearTimetableDay(s.selectedTimetableDay),
                icon: const Icon(Icons.clear_all, size: 16),
                label: const Text('Clear Day'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: List.generate(6, (idx) {
              final active = s.selectedTimetableDay == idx;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(_dayNames[idx]),
                  selected: active,
                  onSelected: (_) => s.setTimetableDay(idx),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 12),
        if (entries.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No periods for ${_dayNames[s.selectedTimetableDay]}. Tap "Sync PESU" or "+ Add Period".',
                textAlign: TextAlign.center,
                style: TextStyle(color: t.textDim),
              ),
            ),
          ),
        ...entries.asMap().entries.map((item) {
          final displayPeriod = item.key + 1;
          final entry = item.value;
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: t.accentSubtle,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text('PERIOD $displayPeriod',
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: t.accent)),
                      ),
                      if (entry.isLab) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: BetterThemeTokens.warn.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text('LAB',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: BetterThemeTokens.warnText)),
                        ),
                      ],
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _showTimetableModal(entry),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18, color: BetterThemeTokens.dangerText),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => s.deleteTimetableEntry(entry.id),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(entry.subjectName, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.textMain)),
                  if (entry.subjectCode.isNotEmpty)
                    Text(entry.subjectCode, style: TextStyle(fontSize: 11.5, color: t.textDim)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    children: [
                      Text('⏱ ${entry.timeDisplay}', style: TextStyle(fontSize: 12, color: t.textSubtle)),
                      if (entry.room.isNotEmpty)
                        Text('📍 ${entry.room}', style: TextStyle(fontSize: 12, color: t.textSubtle)),
                    ],
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildAssignments(AppState s, BetterThemeTokens t) {
    final filtered = s.assignments.where((a) {
      if (_asgFilter == 'pending') return !a.isCompleted;
      if (_asgFilter == 'completed') return a.isCompleted;
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'all', label: Text('All', style: TextStyle(fontSize: 11.5))),
                  ButtonSegment(value: 'pending', label: Text('Pending', style: TextStyle(fontSize: 11.5))),
                  ButtonSegment(value: 'completed', label: Text('Done', style: TextStyle(fontSize: 11.5))),
                ],
                selected: {_asgFilter},
                onSelectionChanged: (v) => setState(() => _asgFilter = v.first),
                showSelectedIcon: false,
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => _showAssignmentModal(),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('No assignments found.', textAlign: TextAlign.center, style: TextStyle(color: t.textDim)),
            ),
          ),
        ...filtered.map((a) {
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: Checkbox(
                value: a.isCompleted,
                onChanged: (_) => s.toggleAssignment(a.id),
              ),
              title: Text(
                a.title,
                style: TextStyle(
                  decoration: a.isCompleted ? TextDecoration.lineThrough : null,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${a.subject} · ${a.dueDate} · ${a.statusLabel} (${a.priority.toUpperCase()})',
                      style: TextStyle(fontSize: 11.5, color: t.textSubtle)),
                  if (a.notes.isNotEmpty)
                    Text(a.notes, style: TextStyle(fontSize: 11, color: t.textDim)),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: () => _showAssignmentModal(a),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18, color: BetterThemeTokens.dangerText),
                    onPressed: () => s.deleteAssignment(a.id),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }
}
