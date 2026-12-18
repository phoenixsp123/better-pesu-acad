import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:better_pesu_acad/models/app_models.dart';
import 'package:better_pesu_acad/screens/home_shell.dart';
import 'package:better_pesu_acad/services/ai_service.dart';
import 'package:better_pesu_acad/state/app_state.dart';
import 'package:better_pesu_acad/widgets/ai_rich_text.dart';

void main() {
  test('AttendanceMath matches PESU bunk and recovery formulas', () {
    expect(AttendanceMath.calculatePct(32, 40), 80.0);
    expect(AttendanceMath.classesCanBunk(32, 40, 75.0), 2);
    final needed = AttendanceMath.classesNeeded(24, 40, 75.0);
    expect(needed.impossible, false);
    expect(needed.needed, 24);
    final impossible = AttendanceMath.classesNeeded(9, 10, 100.0);
    expect(impossible.impossible, true);
  });

  test('IsaCourseMark computes Regular and CIE grades accurately', () {
    final regular = IsaCourseMark(
      subjectCode: 'UE25CS252A',
      subjectName: 'Data Structures',
      credits: 4,
      isa1Score: 40,
      isa1Max: 40,
      isa2Score: 40,
      isa2Max: 40,
      assignmentScore: 10,
      assignmentMax: 10,
      expectedEsa: 80,
      isCie: false,
    );
    expect(regular.cieTotal, 50.0);
    expect(regular.esaContrib, 40.0);
    expect(regular.totalMarks, 90.0);
    expect(regular.gradeInfo.grade, 'S');
    expect(regular.gradeInfo.points, 10.0);

    final cie = IsaCourseMark(
      subjectCode: 'UZ25UZ221A',
      subjectName: 'CIE Innovation',
      credits: 2,
      isa1Score: 45,
      isa1Max: 45,
      isa2Score: 45,
      isa2Max: 45,
      assignmentScore: 10,
      assignmentMax: 10,
      expectedEsa: 40,
      isCie: true,
    );
    expect(cie.esaMax, 50.0);
    expect(cie.esaContrib, 40.0);
    expect(cie.totalMarks, 90.0);

    final custom = IsaCourseMark(
      subjectCode: 'UE25CS251B',
      subjectName: 'Custom Weighted Lab Course',
      credits: 4,
      isa1Score: 40,
      isa1Max: 40,
      isa1Weight: 15,
      isa2Score: 40,
      isa2Max: 40,
      isa2Weight: 15,
      assignmentScore: 10,
      assignmentMax: 10,
      assignmentWeight: 20,
      expectedEsa: 80,
      esaMax: 100,
      esaWeight: 50,
    );
    expect(custom.isa1Contrib, 15.0);
    expect(custom.isa2Contrib, 15.0);
    expect(custom.asgContrib, 20.0);
    expect(custom.cieTotal, 50.0);
    expect(custom.esaContrib, 40.0);
    expect(custom.totalMarks, 90.0);
    expect(custom.targetEsaFor(90), 80);

    expect(IsaCourseMark.inferCreditsFromCode('UE25CS243A'), 4.0);
    expect(IsaCourseMark.inferCreditsFromCode('UE25CS252A'), 5.0);
    expect(IsaCourseMark.inferCreditsFromCode('UZ25UZ221A'), 2.0);

    final fiveCredit = IsaCourseMark(
      subjectCode: 'UE25CS255A',
      subjectName: 'Algorithms Lab Integrated',
      credits: 5,
      isa1Score: 40,
      isa1Max: 40,
      isa1Weight: 20.0,
      isa2Score: 40,
      isa2Max: 40,
      isa2Weight: 20.0,
      assignmentScore: 10,
      assignmentMax: 10,
      assignmentWeight: 10.0,
      labScore: 20,
      labMax: 20,
      labWeight: 20,
      expectedEsa: 52,
      esaMax: 100,
      esaWeight: 50,
    );
    expect(fiveCredit.isFiveCredits, true);
    expect(fiveCredit.cieTotal, 70.0);
    expect(fiveCredit.rawTotalMarks, 96.0);
    expect(fiveCredit.effectiveTotalMax, 120.0);
    expect(fiveCredit.totalMarks, 80.0);
    expect(fiveCredit.gradeInfo.grade, 'A');
    expect(fiveCredit.gradeInfo.points, 9.0);

    // Legacy 22.5/22.5/5 JSON normalizes to 20/20/10
    final normalized = IsaCourseMark.fromJson({
      'subject_code': 'UE25CS242A',
      'subject_name': 'OS',
      'isa1_weight': 22.5,
      'isa2_weight': 22.5,
      'assignment_weight': 5.0,
    });
    expect(normalized.isa1Weight, 20.0);
    expect(normalized.isa2Weight, 20.0);
    expect(normalized.assignmentWeight, 10.0);
  });

  test('AppState.mergeFetchedIsaMarks preserves existing marking scheme on PESU fetch', () {
    final state = AppState();
    addTearDown(state.dispose);
    state.isaMarks = [
      IsaCourseMark(
        subjectCode: 'UE25CS242A',
        subjectName: 'Operating Systems',
        semester: 'Sem-3',
        credits: 4,
        isa1Score: 20,
        isa1Max: 40,
        isa1Weight: 15.0,
        isa2Score: 25,
        isa2Max: 40,
        isa2Weight: 20.0,
        assignmentScore: 6,
        assignmentMax: 10,
        assignmentWeight: 15.0,
        expectedEsa: 86,
        esaWeight: 50.0,
        totalMax: 100.0,
      ),
    ];

    state.mergeFetchedIsaMarks([
      (
        mark: IsaCourseMark(
          subjectCode: 'UE25CS242A',
          subjectName: 'Operating Systems',
          semester: 'Sem-3',
          credits: 5,
          isa1Score: 34,
          isa1Max: 40,
          isa1Weight: 20.0,
          isa2Score: 38,
          isa2Max: 40,
          isa2Weight: 20.0,
          assignmentScore: 9,
          assignmentMax: 10,
          assignmentWeight: 10.0,
          expectedEsa: 70,
        ),
        hasIsa1: true,
        hasIsa2: false,
        hasAsg: true,
        hasLab: false,
      ),
    ], semesterName: 'Sem-3');

    final m = state.isaMarks.single;
    expect(m.isa1Score, 34.0);
    expect(m.isa2Score, 25.0); // unchanged because PESU had no ISA 2 score yet
    expect(m.assignmentScore, 9.0);
    // Marking scheme strictly preserved
    expect(m.credits, 4.0);
    expect(m.isa1Weight, 15.0);
    expect(m.isa2Weight, 20.0);
    expect(m.assignmentWeight, 15.0);
    expect(m.totalMax, 100.0);
    expect(m.expectedEsa, 86.0);
  });

  test('AppState.predictedCgpa combines past semesters with current SGPA', () {
    final state = AppState();
    addTearDown(state.dispose);
    state.gpaSemesterFilter = 'Sem-3';
    state.isaMarks = [
      IsaCourseMark(
        subjectCode: 'UE25CS242A',
        subjectName: 'OS',
        semester: 'Sem-3',
        credits: 20,
        isa1Score: 40,
        isa1Weight: 20,
        isa2Score: 40,
        isa2Weight: 20,
        assignmentScore: 10,
        assignmentWeight: 10,
        expectedEsa: 80, // 40 -> total 90 -> S (10.0)
      ),
    ];
    state.pastSemesters = [
      PastSemesterRecord(semester: 'Sem-1', credits: 20, sgpa: 8.0),
      PastSemesterRecord(semester: 'Sem-2', credits: 20, sgpa: 9.0),
    ];
    expect(state.predictedSgpa, 10.0);
    expect(state.totalCgpaCredits, 60.0);
    expect(state.predictedCgpa, 9.0);
  });

  test('AiConfigState preserves separate keys and models per provider', () {
    final cfg = AiConfigState(
      provider: 'gemini',
      keys: {'gemini': 'AIza-test', 'claude': 'sk-ant-test'},
      models: {'gemini': 'gemini-2.5-flash', 'claude': 'claude-sonnet-4-20250514'},
      baseUrls: {'custom': 'https://api.groq.com/openai/v1'},
    );
    expect(cfg.activeKey, 'AIza-test');
    expect(cfg.activeModel, 'gemini-2.5-flash');
    cfg.provider = 'claude';
    expect(cfg.activeKey, 'sk-ant-test');
    expect(cfg.activeModel, 'claude-sonnet-4-20250514');
    cfg.provider = 'custom';
    expect(cfg.activeBaseUrl, 'https://api.groq.com/openai/v1');
    expect(kAiProviders.keys, containsAll(['gemini', 'claude', 'openai', 'custom']));
  });

  test('AiService.parseAddAssignments parses action tags and strips markup', () {
    const raw =
        'Sure! I added your assignment.\n'
        '[[ADD_ASSIGNMENT: title=Deadlock Report | subject=Operating Systems | due_date=2026-12-25 | priority=high | notes=Coffman rules]]';
    final (cleaned, items) = AiService.parseAddAssignments(raw, now: DateTime(2026, 12, 18));
    expect(cleaned, 'Sure! I added your assignment.');
    expect(items.length, 1);
    expect(items.first.title, 'Deadlock Report');
    expect(items.first.subject, 'Operating Systems');
    expect(items.first.dueDate, '2026-12-25');
    expect(items.first.priority, 'high');
    expect(items.first.notes, 'Coffman rules');
  });

  test('AiRichText.formatInlineLatex and PageNoteRecord serialize cleanly', () {
    expect(AiRichText.formatInlineLatex(r'H_0 \neq H_1'), 'H₀ ≠ H₁');
    expect(AiRichText.formatInlineLatex(r'\alpha^2 + \beta'), 'α² + β');
    final pn = PageNoteRecord.fromJson({
      'file_path': 'Sem-3/OS/01.pdf',
      'page_number': 4,
      'title': '01.pdf',
      'pinned': 1,
      'note_text': 'Deadlock conditions',
    });
    expect(pn.pinned, true);
    expect(pn.pageNumber, 4);
    expect(pn.toJson()['note_text'], 'Deadlock conditions');
  });

  testWidgets('HomeShell renders in compact landscape (844x390) with NavigationRail and no overflow', (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = AppState();
    addTearDown(state.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: state.theme.toThemeData(),
        home: AnimatedBuilder(
          animation: state,
          builder: (_, _) => HomeShell(state: state),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    await tester.tap(find.byIcon(Icons.auto_awesome));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('What do you want to study?'), findsOneWidget);

    for (final icon in [
      Icons.fact_check_outlined,
      Icons.calendar_today_outlined,
      Icons.school_outlined,
      Icons.settings_outlined,
    ]) {
      await tester.tap(find.byIcon(icon));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
}
