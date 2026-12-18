import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import 'login_dialog.dart';

class GradesScreen extends StatefulWidget {
  final AppState state;
  const GradesScreen({super.key, required this.state});

  @override
  State<GradesScreen> createState() => _GradesScreenState();
}

class _GradesScreenState extends State<GradesScreen> {
  bool _fetching = false;

  Future<void> _fetchIsa() async {
    if (!widget.state.isAuthenticated) {
      await showPesuLoginDialog(context, widget.state);
      if (!widget.state.isAuthenticated) return;
    }
    setState(() => _fetching = true);
    try {
      final cnt = await widget.state.syncIsaMarksFromPesu();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Updated marks for $cnt course(s) (marking schemes preserved).')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Fetch error: $e')));
      }
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<void> _showCourseEditDialog([IsaCourseMark? existing]) async {
    final codeCtrl = TextEditingController(text: existing?.subjectCode ?? '');
    final nameCtrl = TextEditingController(text: existing?.subjectName ?? 'New Course');
    final crCtrl = TextEditingController(text: '${existing?.credits ?? 4}');
    final i1Ctrl = TextEditingController(text: '${existing?.isa1Score ?? 30}');
    final i1MaxCtrl = TextEditingController(text: '${existing?.isa1Max ?? 40}');
    var isa1Wt = ((existing?.isa1Weight ?? 20.0) - 15.0).abs() < 0.01 ? 15.0 : 20.0;
    final i2Ctrl = TextEditingController(text: '${existing?.isa2Score ?? 30}');
    final i2MaxCtrl = TextEditingController(text: '${existing?.isa2Max ?? 40}');
    var isa2Wt = ((existing?.isa2Weight ?? 20.0) - 15.0).abs() < 0.01 ? 15.0 : 20.0;
    final asgCtrl = TextEditingController(text: '${existing?.assignmentScore ?? 8}');
    final asgMaxCtrl = TextEditingController(text: '${existing?.assignmentMax ?? 10}');
    final asgWtCtrl = TextEditingController(text: '${existing?.assignmentWeight ?? 10.0}');
    final labCtrl = TextEditingController(text: '${existing?.labScore ?? 16}');
    final labMaxCtrl = TextEditingController(text: '${existing?.labMax ?? 20}');
    final labWtCtrl = TextEditingController(text: '${existing?.labWeight ?? 20.0}');
    final esaCtrl = TextEditingController(text: '${existing?.expectedEsa ?? 80}');
    final esaMaxCtrl = TextEditingController(text: '${existing?.esaMax ?? (existing?.isCie == true ? 50 : 100)}');
    final esaWtCtrl = TextEditingController(text: '${existing?.esaWeight ?? 50.0}');
    final totalMaxCtrl = TextEditingController(
      text: (existing != null && existing.totalMax > 0) ? '${existing.totalMax}' : '',
    );
    final isCie = existing?.isCie ?? false;
    var crManual = existing != null;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: widget.state.theme.bgCard,
          title: Text(existing == null ? 'Add Course' : 'Edit Course & Weightages'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Course Title')),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: codeCtrl,
                        decoration: const InputDecoration(labelText: 'Course Code'),
                        onChanged: (v) {
                          if (!crManual) {
                            final inferred = IsaCourseMark.inferCreditsFromCode(v, fallback: 4.0);
                            setLocal(() => crCtrl.text = inferred.toStringAsFixed(0));
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: crCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Credits'),
                        onChanged: (_) => setLocal(() => crManual = true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: TextField(controller: i1Ctrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'ISA 1'))),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: i1MaxCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Max'))),
                    const SizedBox(width: 6),
                    Expanded(
                      child: DropdownButtonFormField<double>(
                        initialValue: isa1Wt,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Reduce to'),
                        items: const [
                          DropdownMenuItem(value: 20.0, child: Text('20')),
                          DropdownMenuItem(value: 15.0, child: Text('15')),
                        ],
                        onChanged: (v) => setLocal(() => isa1Wt = v ?? 20.0),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: TextField(controller: i2Ctrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'ISA 2'))),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: i2MaxCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Max'))),
                    const SizedBox(width: 6),
                    Expanded(
                      child: DropdownButtonFormField<double>(
                        initialValue: isa2Wt,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Reduce to'),
                        items: const [
                          DropdownMenuItem(value: 20.0, child: Text('20')),
                          DropdownMenuItem(value: 15.0, child: Text('15')),
                        ],
                        onChanged: (v) => setLocal(() => isa2Wt = v ?? 20.0),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: asgCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: ((double.tryParse(crCtrl.text) ?? 4) - 5.0).abs() < 0.01 ? 'Assignment' : 'Asg/Lab',
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: asgMaxCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Max'))),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: asgWtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Reduce to'))),
                  ],
                ),
                if (((double.tryParse(crCtrl.text) ?? 4) - 5.0).abs() < 0.01) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: labCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Lab Marks'))),
                      const SizedBox(width: 6),
                      Expanded(child: TextField(controller: labMaxCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Max'))),
                      const SizedBox(width: 6),
                      Expanded(child: TextField(controller: labWtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Reduce to'))),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: TextField(controller: esaCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'ESA Score'))),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: esaMaxCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Max'))),
                    const SizedBox(width: 6),
                    Expanded(child: TextField(controller: esaWtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Reduce to'))),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: totalMaxCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Total Max Marks (optional, e.g. 120)',
                    hintText: 'Leave blank to auto-sum weights',
                  ),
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

    if (saved == true) {
      final i1m = (double.tryParse(i1MaxCtrl.text) ?? 40).clamp(1.0, 200.0);
      final i1w = isa1Wt;
      final i2m = (double.tryParse(i2MaxCtrl.text) ?? i1m).clamp(1.0, 200.0);
      final i2w = isa2Wt;
      final am = (double.tryParse(asgMaxCtrl.text) ?? 10).clamp(1.0, 200.0);
      final aw = (double.tryParse(asgWtCtrl.text) ?? 10.0).clamp(0.0, 200.0);
      final lm = (double.tryParse(labMaxCtrl.text) ?? 20).clamp(1.0, 200.0);
      final lw = (double.tryParse(labWtCtrl.text) ?? 20.0).clamp(0.0, 200.0);
      final esaMax = (double.tryParse(esaMaxCtrl.text) ?? (isCie ? 50 : 100)).clamp(1.0, 200.0);
      final esaW = (double.tryParse(esaWtCtrl.text) ?? 50.0).clamp(0.0, 200.0);
      final tMax = (double.tryParse(totalMaxCtrl.text.trim()) ?? 0.0).clamp(0.0, 500.0);
      final enteredCode = codeCtrl.text.trim();
      final resolvedCr = (double.tryParse(crCtrl.text) ?? IsaCourseMark.inferCreditsFromCode(enteredCode, fallback: 4.0)).clamp(1.0, 10.0);

      if (existing != null) {
        existing.subjectCode = enteredCode;
        existing.subjectName = nameCtrl.text.trim().isEmpty ? 'Course' : nameCtrl.text.trim();
        existing.credits = resolvedCr;
        existing.isCie = isCie;
        existing.isa1Max = i1m;
        existing.isa1Weight = i1w;
        existing.isa1Score = (double.tryParse(i1Ctrl.text) ?? 0).clamp(0.0, i1m);
        existing.isa2Max = i2m;
        existing.isa2Weight = i2w;
        existing.isa2Score = (double.tryParse(i2Ctrl.text) ?? 0).clamp(0.0, i2m);
        existing.assignmentMax = am;
        existing.assignmentWeight = aw;
        existing.assignmentScore = (double.tryParse(asgCtrl.text) ?? 0).clamp(0.0, am);
        existing.labMax = lm;
        existing.labWeight = lw;
        existing.labScore = (double.tryParse(labCtrl.text) ?? 0).clamp(0.0, lm);
        existing.esaMax = esaMax;
        existing.esaWeight = esaW;
        existing.expectedEsa = (double.tryParse(esaCtrl.text) ?? 0).clamp(0.0, esaMax);
        existing.totalMax = tMax;
        await widget.state.updateIsaCourse(existing);
      } else {
        await widget.state.addIsaCourse(IsaCourseMark(
          subjectCode: enteredCode,
          subjectName: nameCtrl.text.trim().isEmpty ? 'New Course' : nameCtrl.text.trim(),
          semester: widget.state.gpaSemesterFilter,
          credits: resolvedCr,
          isCie: isCie,
          isa1Max: i1m,
          isa1Weight: i1w,
          isa1Score: (double.tryParse(i1Ctrl.text) ?? 30).clamp(0.0, i1m),
          isa2Max: i2m,
          isa2Weight: i2w,
          isa2Score: (double.tryParse(i2Ctrl.text) ?? 30).clamp(0.0, i2m),
          assignmentMax: am,
          assignmentWeight: aw,
          assignmentScore: (double.tryParse(asgCtrl.text) ?? 8).clamp(0.0, am),
          labMax: lm,
          labWeight: lw,
          labScore: (double.tryParse(labCtrl.text) ?? 16).clamp(0.0, lm),
          esaMax: esaMax,
          esaWeight: esaW,
          expectedEsa: (double.tryParse(esaCtrl.text) ?? (isCie ? 40 : 80)).clamp(0.0, esaMax),
          totalMax: tMax,
        ));
      }
    }

    for (final c in [
      codeCtrl,
      nameCtrl,
      crCtrl,
      i1Ctrl,
      i1MaxCtrl,
      i2Ctrl,
      i2MaxCtrl,
      asgCtrl,
      asgMaxCtrl,
      asgWtCtrl,
      labCtrl,
      labMaxCtrl,
      labWtCtrl,
      esaCtrl,
      esaMaxCtrl,
      esaWtCtrl,
      totalMaxCtrl,
    ]) {
      c.dispose();
    }
  }

  Future<void> _showPastSemesterDialog([PastSemesterRecord? existing]) async {
    final nextIdx = widget.state.pastSemesters.length + 1;
    final semCtrl = TextEditingController(text: existing?.semester ?? 'Sem-$nextIdx');
    final sgpaCtrl = TextEditingController(
      text: existing != null ? existing.sgpa.toStringAsFixed(2) : '',
    );
    final crCtrl = TextEditingController(
      text: existing != null ? existing.credits.toStringAsFixed(0) : '20',
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: Text(existing == null ? 'Add Past Semester' : 'Edit Past Semester'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: semCtrl,
              decoration: const InputDecoration(labelText: 'Semester (e.g. Sem-1)'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: sgpaCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'SGPA (0 - 10)'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: crCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Credits'),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (saved == true) {
      final sem = semCtrl.text.trim();
      final sg = (double.tryParse(sgpaCtrl.text.trim()) ?? 0.0).clamp(0.0, 10.0);
      final cr = (double.tryParse(crCtrl.text.trim()) ?? 20.0).clamp(0.5, 60.0);
      if (sem.isNotEmpty) {
        await widget.state.upsertPastSemester(
          PastSemesterRecord(semester: sem, credits: cr, sgpa: sg),
        );
      }
    }
    semCtrl.dispose();
    sgpaCtrl.dispose();
    crCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    final courses = s.filteredIsaMarks;
    final sgpa = s.predictedSgpa;
    final cgpa = s.predictedCgpa;
    final totalCr = s.totalGpaCredits;
    final totalCgpaCr = s.totalCgpaCredits;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (s.semesters.isNotEmpty)
              SizedBox(
                width: 150,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('gpa_sem_${s.semesters.length}_${s.gpaSemesterFilter}'),
                  initialValue: s.semesters.contains(s.gpaSemesterFilter) ? s.gpaSemesterFilter : null,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Semester', isDense: true),
                  items: s.semesters.map((sem) => DropdownMenuItem(value: sem, child: Text(sem))).toList(),
                  onChanged: (v) => s.setGpaSemesterFilter(v ?? ''),
                ),
              ),
            FilledButton.icon(
              onPressed: _fetching ? null : _fetchIsa,
              icon: const Icon(Icons.sync, size: 16),
              label: Text(_fetching ? 'Fetching…' : 'Fetch PESU'),
            ),
            OutlinedButton.icon(
              onPressed: () => _showCourseEditDialog(),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add Course'),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Grand SGPA + Cumulative CGPA Banner
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: t.bgCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: t.accent.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('PREDICTED SGPA', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: t.textDim)),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(sgpa.toStringAsFixed(2), style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: t.textMain)),
                            Text(' / 10', style: TextStyle(fontSize: 12, color: t.textDim)),
                          ],
                        ),
                        Text('${totalCr.toStringAsFixed(0)} cr', style: TextStyle(fontSize: 11, color: t.textSubtle)),
                      ],
                    ),
                  ),
                  Container(width: 1, height: 48, color: t.borderSubtle, margin: const EdgeInsets.symmetric(horizontal: 10)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('CUMULATIVE CGPA', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: t.textDim)),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(cgpa.toStringAsFixed(2), style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: t.accent)),
                            Text(' / 10', style: TextStyle(fontSize: 12, color: t.textDim)),
                          ],
                        ),
                        Text('${totalCgpaCr.toStringAsFixed(0)} cr total', style: TextStyle(fontSize: 11, color: t.textSubtle)),
                      ],
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _showPastSemesterDialog(),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Past Sem', style: TextStyle(fontSize: 11.5)),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    ),
                  ),
                ],
              ),
              if (s.pastSemesters.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: s.pastSemesters.map((p) {
                    return InputChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '${p.semester}: ${p.sgpa.toStringAsFixed(2)} (${p.credits.toStringAsFixed(0)} cr)',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onPressed: () => _showPastSemesterDialog(p),
                      onDeleted: () => s.deletePastSemester(p),
                    );
                  }).toList(),
                ),
              ] else ...[
                const SizedBox(height: 6),
                Text(
                  'Tap "+ Past Sem" to include previous semesters in your cumulative CGPA.',
                  style: TextStyle(fontSize: 11.5, color: t.textDim),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        ...courses.map((c) {
          final info = c.gradeInfo;
          final needS = c.targetEsaFor(90);
          final needA = c.targetEsaFor(80);
          final needB = c.targetEsaFor(70);
          final schemeKey = () {
            if (c.isFiveCredits &&
                c.isa1Weight == 20.0 &&
                c.isa2Weight == 20.0 &&
                c.assignmentWeight == 10.0 &&
                c.labWeight == 20.0 &&
                c.effectiveTotalMax == 120.0) {
              return '120_20';
            }
            if (c.isFiveCredits &&
                c.isa1Weight == 15.0 &&
                c.isa2Weight == 15.0 &&
                c.assignmentWeight == 20.0 &&
                c.labWeight == 20.0 &&
                c.effectiveTotalMax == 120.0) {
              return '120_15';
            }
            if (!c.isFiveCredits && c.isa1Weight == 20.0 && c.isa2Weight == 20.0 && c.assignmentWeight == 10.0 && c.totalMax == 0.0) {
              return '20';
            }
            if (!c.isFiveCredits && c.isa1Weight == 15.0 && c.isa2Weight == 15.0 && c.assignmentWeight == 20.0 && c.totalMax == 0.0) {
              return '15';
            }
            return 'custom';
          }();

          return Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(c.subjectName, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: t.textMain)),
                            Text('${c.subjectCode} · ${c.credits.toStringAsFixed(0)} Cr',
                                style: TextStyle(fontSize: 11.5, color: t.textDim)),
                          ],
                        ),
                      ),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: schemeKey,
                          isDense: true,
                          style: TextStyle(fontSize: 11, color: t.textSubtle),
                          dropdownColor: t.bgCard,
                          items: const [
                            DropdownMenuItem(value: '20', child: Text('20/20/10')),
                            DropdownMenuItem(value: '15', child: Text('15/15/20')),
                            DropdownMenuItem(value: '120_20', child: Text('5-Cr 120 (20+10+20)')),
                            DropdownMenuItem(value: '120_15', child: Text('5-Cr 120 (15+20+20)')),
                            DropdownMenuItem(value: 'custom', child: Text('Custom')),
                          ],
                          onChanged: (val) {
                            if (val == '20') {
                              c.isa1Weight = 20.0;
                              c.isa2Weight = 20.0;
                              c.assignmentWeight = 10.0;
                              c.esaWeight = 50.0;
                              c.totalMax = 0.0;
                              s.updateIsaCourse(c);
                            } else if (val == '15') {
                              c.isa1Weight = 15.0;
                              c.isa2Weight = 15.0;
                              c.assignmentWeight = 20.0;
                              c.esaWeight = 50.0;
                              c.totalMax = 0.0;
                              s.updateIsaCourse(c);
                            } else if (val == '120_20') {
                              c.isa1Weight = 20.0;
                              c.isa2Weight = 20.0;
                              c.assignmentWeight = 10.0;
                              c.labWeight = 20.0;
                              c.esaWeight = 50.0;
                              c.totalMax = 0.0;
                              s.updateIsaCourse(c);
                            } else if (val == '120_15') {
                              c.isa1Weight = 15.0;
                              c.isa2Weight = 15.0;
                              c.assignmentWeight = 20.0;
                              c.labWeight = 20.0;
                              c.esaWeight = 50.0;
                              c.totalMax = 0.0;
                              s.updateIsaCourse(c);
                            } else if (val == 'custom') {
                              _showCourseEditDialog(c);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.accentSubtle,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            Text(info.grade, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: t.accent)),
                            Text('${info.points.toStringAsFixed(0)} GP', style: TextStyle(fontSize: 10, color: t.textSubtle)),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () => _showCourseEditDialog(c),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18, color: BetterThemeTokens.dangerText),
                        onPressed: () => s.deleteIsaCourse(c),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _MarksSlider(
                    label: 'ISA 1 (${c.isa1Contrib.toStringAsFixed(1)}/${c.isa1Weight})',
                    value: c.isa1Score,
                    max: c.isa1Max,
                    step: 0.5,
                    onChanged: (v) {
                      c.isa1Score = v;
                      s.updateIsaCourse(c);
                    },
                  ),
                  _MarksSlider(
                    label: 'ISA 2 (${c.isa2Contrib.toStringAsFixed(1)}/${c.isa2Weight})',
                    value: c.isa2Score,
                    max: c.isa2Max,
                    step: 0.5,
                    onChanged: (v) {
                      c.isa2Score = v;
                      s.updateIsaCourse(c);
                    },
                  ),
                  _MarksSlider(
                    label: '${c.isFiveCredits ? 'Assignment' : 'Asg/Lab'} (${c.asgContrib.toStringAsFixed(1)}/${c.assignmentWeight})',
                    value: c.assignmentScore,
                    max: c.assignmentMax,
                    step: 0.5,
                    onChanged: (v) {
                      c.assignmentScore = v;
                      s.updateIsaCourse(c);
                    },
                  ),
                  if (c.isFiveCredits)
                    _MarksSlider(
                      label: 'Lab Marks (${c.labContrib.toStringAsFixed(1)}/${c.labWeight})',
                      value: c.labScore,
                      max: c.labMax,
                      step: 0.5,
                      onChanged: (v) {
                        c.labScore = v;
                        s.updateIsaCourse(c);
                      },
                    ),
                  _MarksSlider(
                    label: 'Expected ESA (${c.esaContrib.toStringAsFixed(1)}/${c.esaWeight})',
                    value: c.expectedEsa,
                    max: c.esaMax,
                    step: 1.0,
                    onChanged: (v) {
                      c.expectedEsa = v;
                      s.updateIsaCourse(c);
                    },
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'CIE: ${c.cieTotal.toStringAsFixed(1)}/${c.cieMaxWeight.toStringAsFixed(1)} · ESA: ${c.esaContrib.toStringAsFixed(1)}/${c.esaWeight.toStringAsFixed(1)} · Total: ${c.rawTotalMarks.toStringAsFixed(1)}/${c.effectiveTotalMax.toStringAsFixed(0)} (${c.totalMarks.toStringAsFixed(1)}%)',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.textMain),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'ESA needed (/${c.esaMax.toInt()}): '
                    'S: ${needS != null && needS <= c.esaMax ? needS : '—'} · '
                    'A: ${needA != null && needA <= c.esaMax ? needA : '—'} · '
                    'B: ${needB != null && needB <= c.esaMax ? needB : '—'}',
                    style: TextStyle(fontSize: 11, color: t.textDim),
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

class _MarksSlider extends StatelessWidget {
  final String label;
  final double value;
  final double max;
  final double step;
  final void Function(double) onChanged;

  const _MarksSlider({
    required this.label,
    required this.value,
    required this.max,
    required this.step,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final safeMax = max > 0 ? max : 40.0;
    final safeVal = value.clamp(0.0, safeMax);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            Text('${safeVal.toStringAsFixed(step < 1 ? 1 : 0)} / ${safeMax.toStringAsFixed(0)}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ],
        ),
        Slider(
          value: safeVal,
          min: 0,
          max: safeMax,
          divisions: (safeMax / step).round().clamp(1, 200),
          onChanged: onChanged,
        ),
      ],
    );
  }
}
