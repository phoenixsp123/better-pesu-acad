import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/app_models.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import 'login_dialog.dart';

class AttendanceScreen extends StatefulWidget {
  final AppState state;
  const AttendanceScreen({super.key, required this.state});

  @override
  State<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends State<AttendanceScreen> {
  bool _syncing = false;

  Future<void> _syncPesu() async {
    if (!widget.state.isAuthenticated) {
      await showPesuLoginDialog(context, widget.state);
      if (!widget.state.isAuthenticated) return;
    }
    setState(() => _syncing = true);
    try {
      final cnt = await widget.state.syncAttendanceFromPesu();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Synced attendance for $cnt subjects.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sync error: $e')));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _showEditDialog([AttendanceRecord? existing]) async {
    final codeCtrl = TextEditingController(text: existing?.subjectCode ?? '');
    final nameCtrl = TextEditingController(text: existing?.subjectName ?? '');
    final semCtrl = TextEditingController(
      text: existing?.semester.isNotEmpty == true
          ? existing!.semester
          : widget.state.attendanceSemesterFilter,
    );
    final attCtrl = TextEditingController(text: '${existing?.attended ?? 20}');
    final condCtrl = TextEditingController(text: '${existing?.conducted ?? 25}');
    final tgtCtrl = TextEditingController(text: '${existing?.targetPercentage ?? 75}');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: Text(existing == null ? 'Add Subject Attendance' : 'Edit ${existing.subjectCode}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: codeCtrl,
                      decoration: const InputDecoration(labelText: 'Code'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: semCtrl,
                      decoration: const InputDecoration(labelText: 'Semester'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Subject Title'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: attCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Attended'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: condCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Conducted'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: tgtCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Target %'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );

    if (saved == true && codeCtrl.text.trim().isNotEmpty) {
      await widget.state.upsertAttendance(AttendanceRecord(
        subjectCode: codeCtrl.text.trim(),
        subjectName: nameCtrl.text.trim(),
        semester: semCtrl.text.trim(),
        attended: int.tryParse(attCtrl.text.trim()) ?? 0,
        conducted: int.tryParse(condCtrl.text.trim()) ?? 0,
        targetPercentage: double.tryParse(tgtCtrl.text.trim()) ?? 75.0,
        source: 'manual',
      ));
    }
    codeCtrl.dispose();
    nameCtrl.dispose();
    semCtrl.dispose();
    attCtrl.dispose();
    condCtrl.dispose();
    tgtCtrl.dispose();
  }

  Future<void> _showSimulator(AttendanceRecord rec) async {
    var att = rec.attended;
    var cond = rec.conducted;
    var addAtt = 0;
    var addMiss = 1;
    var target = rec.targetPercentage;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final simAtt = att + addAtt;
          final simCond = cond + addAtt + addMiss;
          final pct = AttendanceMath.calculatePct(simAtt, simCond);
          final canBunk = AttendanceMath.classesCanBunk(simAtt, simCond, target);
          final needInfo = AttendanceMath.classesNeeded(simAtt, simCond, target);
          final isSafe = pct >= target;

          return AlertDialog(
            backgroundColor: widget.state.theme.bgCard,
            title: Text('What-If Simulator · ${rec.subjectCode}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(rec.subjectName, style: TextStyle(fontSize: 12.5, color: widget.state.theme.textSubtle)),
                  const SizedBox(height: 12),
                  _SimStepperRow(
                    label: 'Future Attend (+)',
                    value: addAtt,
                    onChanged: (v) => setLocal(() => addAtt = v),
                  ),
                  const SizedBox(height: 8),
                  _SimStepperRow(
                    label: 'Future Miss (+)',
                    value: addMiss,
                    onChanged: (v) => setLocal(() => addMiss = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('Target %: '),
                      Expanded(
                        child: Slider(
                          value: target.clamp(50, 95),
                          min: 50,
                          max: 95,
                          divisions: 9,
                          label: '${target.round()}%',
                          onChanged: (v) => setLocal(() => target = v),
                        ),
                      ),
                      Text('${target.round()}%'),
                    ],
                  ),
                  const Divider(),
                  Text(
                    'Projected: $pct% ($simAtt / $simCond)',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: isSafe ? BetterThemeTokens.safeText : BetterThemeTokens.dangerText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isSafe
                        ? 'Safe to miss $canBunk more class(es) and stay ≥ ${target.round()}%.'
                        : (needInfo.impossible
                            ? 'Cannot reach ${target.round()}%.'
                            : 'Need ${needInfo.needed} consecutive class(es) for ${target.round()}%.'),
                    style: TextStyle(fontSize: 12.5, color: widget.state.theme.textSubtle),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'If miss more: ${List.generate(4, (i) {
                      final k = i + 1;
                      return '+$k: ${AttendanceMath.calculatePct(simAtt, simCond + k)}%';
                    }).join(' · ')}',
                    style: TextStyle(fontSize: 11.5, color: widget.state.theme.textDim),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            ],
          );
        },
      ),
    );
  }

  Future<void> _exportCsv() async {
    final csvStr = widget.state.exportAttendanceCsv();
    final outPath = p.join(widget.state.storage.docsDir.path, 'attendance.csv');
    await File(outPath).writeAsString(csvStr);
    await widget.state.pdfService.shareFile(outPath);
  }

  Future<void> _importCsvDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: const Text('Import Attendance CSV'),
        content: TextField(
          controller: ctrl,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: 'Code,Name,Attended,Conducted,Pct,Target,Semester\nUE25CS242A,Operating System,24,30,80,75,Sem-3',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Import')),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      final cnt = await widget.state.importAttendanceCsv(ctrl.text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported $cnt attendance record(s).')),
        );
      }
    }
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    final list = s.filteredAttendance;
    final safeCount = list.where((a) => a.currentPercentage >= a.targetPercentage).length;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // Action Bar
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 155,
              child: DropdownButtonFormField<String>(
                key: ValueKey('att_sem_${s.semesters.length}_${s.attendanceSemesterFilter}'),
                initialValue: s.semesters.contains(s.attendanceSemesterFilter) ? s.attendanceSemesterFilter : '',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Semester', isDense: true),
                items: [
                  const DropdownMenuItem(value: '', child: Text('All Semesters')),
                  ...s.semesters.map((sem) => DropdownMenuItem(value: sem, child: Text(sem))),
                ],
                onChanged: (v) => s.setAttendanceSemesterFilter(v ?? ''),
              ),
            ),
            FilledButton.icon(
              onPressed: _syncing ? null : _syncPesu,
              icon: const Icon(Icons.sync, size: 16),
              label: Text(_syncing ? 'Syncing…' : 'Sync PESU'),
            ),
            OutlinedButton.icon(
              onPressed: () => _showEditDialog(),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add'),
            ),
            OutlinedButton.icon(
              onPressed: _exportCsv,
              icon: const Icon(Icons.download, size: 16),
              label: const Text('Export'),
            ),
            OutlinedButton.icon(
              onPressed: _importCsvDialog,
              icon: const Icon(Icons.upload, size: 16),
              label: const Text('Import'),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Summary Banner
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: t.bgCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: t.borderSubtle),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    Text('ENROLLED COURSES', style: TextStyle(fontSize: 10.5, color: t.textDim, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text('${list.length}', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: t.textMain)),
                  ],
                ),
              ),
              Container(width: 1, height: 36, color: t.borderSubtle),
              Expanded(
                child: Column(
                  children: [
                    Text('SAFE (≥ TARGET)', style: TextStyle(fontSize: 10.5, color: t.textDim, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text('$safeCount', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: BetterThemeTokens.safeText)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        if (list.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: t.bgCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: t.borderSubtle),
            ),
            child: Column(
              children: [
                Text('No attendance records yet.', style: TextStyle(color: t.textMain, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Text('Tap "Sync PESU" or "+ Add" to start tracking.', style: TextStyle(color: t.textSubtle, fontSize: 12.5)),
              ],
            ),
          ),

        ...list.map((a) {
          final isSafe = a.currentPercentage >= a.targetPercentage;
          final color = isSafe ? BetterThemeTokens.safeText : BetterThemeTokens.dangerText;
          final barColor = isSafe ? BetterThemeTokens.safe : BetterThemeTokens.danger;
          final advice = isSafe
              ? 'Safe to miss ${a.classesCanBunk} class${a.classesCanBunk == 1 ? '' : 'es'}'
              : (a.isImpossibleTarget
                  ? 'Cannot reach ${a.targetPercentage.round()}%'
                  : 'Need ${a.classesNeeded} consecutive class${a.classesNeeded == 1 ? '' : 'es'} for ${a.targetPercentage.round()}%');

          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(a.subjectName, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: t.textMain)),
                            Text('${a.subjectCode}${a.semester.isNotEmpty ? ' · ${a.semester}' : ''}',
                                style: TextStyle(fontSize: 11.5, color: t.textDim)),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: barColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: barColor.withValues(alpha: 0.35)),
                        ),
                        child: Text(
                          isSafe ? 'SAFE (≥${a.targetPercentage.round()}%)' : 'SHORTAGE',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text('${a.currentPercentage}%', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: color)),
                      const SizedBox(width: 10),
                      Text('${a.attended} / ${a.conducted} classes', style: TextStyle(fontSize: 13, color: t.textSubtle)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (a.currentPercentage / 100.0).clamp(0.0, 1.0),
                      minHeight: 6,
                      color: barColor,
                      backgroundColor: t.bgSurface,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(advice, style: TextStyle(fontSize: 12, color: t.textSubtle)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: () => s.upsertAttendance(AttendanceRecord(
                          subjectCode: a.subjectCode,
                          subjectName: a.subjectName,
                          semester: a.semester,
                          attended: a.attended + 1,
                          conducted: a.conducted + 1,
                          targetPercentage: a.targetPercentage,
                          source: 'manual',
                        )),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('+1 Attend', style: TextStyle(fontSize: 11.5)),
                      ),
                      OutlinedButton(
                        onPressed: () => s.upsertAttendance(AttendanceRecord(
                          subjectCode: a.subjectCode,
                          subjectName: a.subjectName,
                          semester: a.semester,
                          attended: a.attended,
                          conducted: a.conducted + 1,
                          targetPercentage: a.targetPercentage,
                          source: 'manual',
                        )),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('+1 Miss', style: TextStyle(fontSize: 11.5)),
                      ),
                      OutlinedButton(
                        onPressed: () => _showEditDialog(a),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('✎ Edit', style: TextStyle(fontSize: 11.5)),
                      ),
                      OutlinedButton(
                        onPressed: () => _showSimulator(a),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('Sim', style: TextStyle(fontSize: 11.5)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18, color: BetterThemeTokens.dangerText),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => s.deleteAttendance(a.subjectCode),
                      ),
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
}

class _SimStepperRow extends StatelessWidget {
  final String label;
  final int value;
  final void Function(int) onChanged;

  const _SimStepperRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(label)),
        IconButton(
          onPressed: value > 0 ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        Text('$value', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        IconButton(
          onPressed: () => onChanged(value + 1),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}
