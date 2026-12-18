import 'dart:math' as math;
import 'dart:typed_data';

class StudentProfile {
  String name;
  String srn;
  String prn;
  String branch;
  String semester;
  String section;
  String campus;
  String email;
  String authProvider;

  StudentProfile({
    this.name = '',
    this.srn = '',
    this.prn = '',
    this.branch = '',
    this.semester = '',
    this.section = '',
    this.campus = '',
    this.email = '',
    this.authProvider = 'credentials',
  });

  factory StudentProfile.fromJson(Map<String, dynamic> json) {
    return StudentProfile(
      name: (json['name'] ?? '').toString(),
      srn: (json['srn'] ?? '').toString(),
      prn: (json['prn'] ?? '').toString(),
      branch: (json['branch'] ?? '').toString(),
      semester: (json['semester'] ?? '').toString(),
      section: (json['section'] ?? '').toString(),
      campus: (json['campus'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      authProvider: (json['auth_provider'] ?? 'credentials').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'srn': srn,
        'prn': prn,
        'branch': branch,
        'semester': semester,
        'section': section,
        'campus': campus,
        'email': email,
        'auth_provider': authProvider,
      };
}

class SlideFileItem {
  final String name;
  final String path;
  final String type;
  final String semester;
  final String subject;
  final String subjectCode;
  final String unit;
  final String lectureTitle;
  final bool isCombined;

  const SlideFileItem({
    required this.name,
    required this.path,
    required this.type,
    required this.semester,
    required this.subject,
    required this.subjectCode,
    required this.unit,
    required this.lectureTitle,
    this.isCombined = false,
  });

  String get breadcrumb => '$semester / $subject / $unit';
}

class AttendanceRecord {
  String subjectCode;
  String subjectName;
  String semester;
  int attended;
  int conducted;
  double targetPercentage;
  String source;
  String updatedAt;

  AttendanceRecord({
    required this.subjectCode,
    required this.subjectName,
    this.semester = '',
    required this.attended,
    required this.conducted,
    this.targetPercentage = 75.0,
    this.source = 'manual',
    this.updatedAt = '',
  });

  double get currentPercentage {
    if (conducted <= 0) return 100.0;
    final pct = (attended / conducted) * 100.0;
    return double.parse(pct.clamp(0.0, 100.0).toStringAsFixed(2));
  }

  int get missed => math.max(0, conducted - attended);

  int get classesCanBunk =>
      AttendanceMath.classesCanBunk(attended, conducted, targetPercentage);

  ({int? needed, bool impossible}) get classesNeededInfo =>
      AttendanceMath.classesNeeded(attended, conducted, targetPercentage);

  int? get classesNeeded => classesNeededInfo.needed;
  bool get isImpossibleTarget => classesNeededInfo.impossible;

  factory AttendanceRecord.fromJson(Map<String, dynamic> json) {
    return AttendanceRecord(
      subjectCode: (json['subject_code'] ?? '').toString(),
      subjectName: (json['subject_name'] ?? '').toString(),
      semester: (json['semester'] ?? '').toString(),
      attended: (json['attended'] as num?)?.toInt() ?? 0,
      conducted: (json['conducted'] as num?)?.toInt() ?? 0,
      targetPercentage: (json['target_percentage'] as num?)?.toDouble() ?? 75.0,
      source: (json['source'] ?? 'manual').toString(),
      updatedAt: (json['updated_at'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'subject_code': subjectCode,
        'subject_name': subjectName,
        'semester': semester,
        'attended': attended,
        'conducted': conducted,
        'target_percentage': targetPercentage,
        'source': source,
        'updated_at': updatedAt,
      };
}

class AttendanceMath {
  static double calculatePct(int attended, int conducted) {
    if (conducted <= 0) return 100.0;
    return double.parse(((attended / conducted) * 100.0).clamp(0.0, 100.0).toStringAsFixed(2));
  }

  static ({int? needed, bool impossible}) classesNeeded(
    int attended,
    int conducted,
    double targetPct,
  ) {
    if (conducted <= 0) return (needed: 0, impossible: false);
    final p = targetPct / 100.0;
    final curr = attended / conducted;
    if (curr >= p || p <= 0.0) return (needed: 0, impossible: false);
    if (p >= 1.0) {
      return attended == conducted
          ? (needed: 0, impossible: false)
          : (needed: null, impossible: true);
    }
    final denom = 1.0 - p;
    if (denom <= 0) return (needed: null, impossible: true);
    final req = (((p * conducted) - attended) / denom).ceil();
    return (needed: math.max(0, req), impossible: false);
  }

  static int classesCanBunk(int attended, int conducted, double targetPct) {
    if (conducted <= 0) return 0;
    final p = targetPct / 100.0;
    if (p <= 0.0) return 9999;
    if (p > 1.0) return 0;
    if ((attended / conducted) < p) return 0;
    final maxK = ((attended / p) - conducted).floor();
    return math.max(0, maxK);
  }
}

class TimetableEntry {
  String id;
  int dayOfWeek; // 0=Mon .. 5=Sat
  int periodNumber;
  String subjectCode;
  String subjectName;
  String startTime;
  String endTime;
  String room;
  bool isLab;

  TimetableEntry({
    required this.id,
    required this.dayOfWeek,
    required this.periodNumber,
    this.subjectCode = '',
    required this.subjectName,
    this.startTime = '',
    this.endTime = '',
    this.room = '',
    this.isLab = false,
  });

  String get timeDisplay {
    if (startTime.isNotEmpty && endTime.isNotEmpty) {
      return '$startTime – $endTime';
    }
    if (startTime.isNotEmpty) return startTime;
    return 'Period $periodNumber';
  }

  factory TimetableEntry.fromJson(Map<String, dynamic> json) {
    final labRaw = json['is_lab'];
    final isLab = labRaw == true || labRaw == 1 || labRaw == '1';
    return TimetableEntry(
      id: (json['id'] ?? '${json['day_of_week']}_${json['period_number']}_${json['subject_name']}').toString(),
      dayOfWeek: (json['day_of_week'] as num?)?.toInt() ?? 0,
      periodNumber: (json['period_number'] as num?)?.toInt() ?? 1,
      subjectCode: (json['subject_code'] ?? '').toString(),
      subjectName: (json['subject_name'] ?? '').toString(),
      startTime: (json['start_time'] ?? '').toString(),
      endTime: (json['end_time'] ?? '').toString(),
      room: (json['room'] ?? '').toString(),
      isLab: isLab,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'day_of_week': dayOfWeek,
        'period_number': periodNumber,
        'subject_code': subjectCode,
        'subject_name': subjectName,
        'start_time': startTime,
        'end_time': endTime,
        'room': room,
        'is_lab': isLab,
      };
}

class AssignmentItem {
  String id;
  String title;
  String subject;
  String dueDate;
  String priority; // low, medium, high
  String status; // pending, completed
  String notes;
  String updatedAt;

  AssignmentItem({
    required this.id,
    required this.title,
    required this.subject,
    required this.dueDate,
    this.priority = 'medium',
    this.status = 'pending',
    this.notes = '',
    String? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  bool get isCompleted => status == 'completed';

  String get statusLabel {
    if (isCompleted) return 'Completed';
    final parsed = DateTime.tryParse(dueDate);
    if (parsed == null) return 'Upcoming';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final due = DateTime(parsed.year, parsed.month, parsed.day);
    final diff = due.difference(today).inDays;
    if (diff < 0) return 'Overdue';
    if (diff == 0) return 'Due today';
    if (diff <= 3) return 'Due in ${diff}d';
    return 'Upcoming';
  }

  factory AssignmentItem.fromJson(Map<String, dynamic> json) {
    return AssignmentItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subject: (json['subject'] ?? '').toString(),
      dueDate: (json['due_date'] ?? '').toString(),
      priority: (json['priority'] ?? 'medium').toString(),
      status: (json['status'] ?? 'pending').toString(),
      notes: (json['notes'] ?? '').toString(),
      updatedAt: (json['updated_at'] ?? json['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subject': subject,
        'due_date': dueDate,
        'priority': priority,
        'status': status,
        'notes': notes,
        'updated_at': updatedAt,
      };
}

class IsaCourseMark {
  String subjectCode;
  String subjectName;
  String semester;
  double credits;
  double isa1Score;
  double isa1Max;
  double isa1Weight;
  double isa2Score;
  double isa2Max;
  double isa2Weight;
  double assignmentScore;
  double assignmentMax;
  double assignmentWeight;
  double labScore;
  double labMax;
  double labWeight;
  double expectedEsa;
  double esaMax;
  double esaWeight;
  double totalMax; // <= 0 means auto-sum of component weights
  bool isCie;
  String updatedAt;

  IsaCourseMark({
    required this.subjectCode,
    required this.subjectName,
    this.semester = '',
    this.credits = 4.0,
    this.isa1Score = 30.0,
    this.isa1Max = 40.0,
    this.isa1Weight = 20.0,
    this.isa2Score = 30.0,
    this.isa2Max = 40.0,
    this.isa2Weight = 20.0,
    this.assignmentScore = 9.0,
    this.assignmentMax = 10.0,
    this.assignmentWeight = 10.0,
    this.labScore = 16.0,
    this.labMax = 20.0,
    this.labWeight = 20.0,
    this.expectedEsa = 80.0,
    double? esaMax,
    this.esaWeight = 50.0,
    this.totalMax = 0.0,
    this.isCie = false,
    this.updatedAt = '',
  }) : esaMax = (esaMax != null && esaMax > 0) ? esaMax : (isCie ? 50.0 : 100.0);

  bool get isFiveCredits => (credits - 5.0).abs() < 0.01;

  double get isa1Contrib {
    final m = isa1Max > 0 ? isa1Max : 40.0;
    final s = isa1Score.clamp(0.0, m);
    return ((s / m) * isa1Weight * 10).roundToDouble() / 10;
  }

  double get isa2Contrib {
    final m = isa2Max > 0 ? isa2Max : isa1Max;
    final s = isa2Score.clamp(0.0, m);
    return ((s / m) * isa2Weight * 10).roundToDouble() / 10;
  }

  double get asgContrib {
    final m = assignmentMax > 0 ? assignmentMax : 10.0;
    final s = assignmentScore.clamp(0.0, m);
    return ((s / m) * assignmentWeight * 10).roundToDouble() / 10;
  }

  double get labContrib {
    if (!isFiveCredits) return 0.0;
    final m = labMax > 0 ? labMax : 20.0;
    final s = labScore.clamp(0.0, m);
    return ((s / m) * labWeight * 10).roundToDouble() / 10;
  }

  double get cieMaxWeight =>
      ((isa1Weight + isa2Weight + assignmentWeight + (isFiveCredits ? labWeight : 0.0)) * 10)
          .roundToDouble() /
      10;

  double get cieTotal =>
      ((isa1Contrib + isa2Contrib + asgContrib + labContrib) * 10).roundToDouble() / 10;

  double get esaContrib {
    final m = esaMax > 0 ? esaMax : 100.0;
    final s = expectedEsa.clamp(0.0, m);
    return ((s / m) * esaWeight * 10).roundToDouble() / 10;
  }

  double get totalWeight => cieMaxWeight + esaWeight;

  double get effectiveTotalMax =>
      totalMax > 0 ? totalMax : (totalWeight > 0 ? totalWeight : 100.0);

  double get rawTotalMarks => ((cieTotal + esaContrib) * 10).roundToDouble() / 10;

  double get totalMarks {
    final eff = effectiveTotalMax;
    if (eff <= 0) return 0.0;
    final normalized = (rawTotalMarks / eff) * 100.0;
    return (normalized.clamp(0.0, 100.0) * 10).roundToDouble() / 10;
  }

  int? targetEsaFor(double gradeThreshold) {
    final eff = effectiveTotalMax;
    if (eff <= 0 || esaWeight <= 0 || esaMax <= 0) return null;
    final needed = ((((gradeThreshold / 100.0) * eff - cieTotal) / esaWeight) * esaMax).ceil();
    return math.max(0, needed);
  }

  ({String grade, double points}) get gradeInfo {
    final t = totalMarks;
    if (t >= 90) return (grade: 'S', points: 10.0);
    if (t >= 80) return (grade: 'A', points: 9.0);
    if (t >= 70) return (grade: 'B', points: 8.0);
    if (t >= 60) return (grade: 'C', points: 7.0);
    if (t >= 50) return (grade: 'D', points: 6.0);
    if (t >= 40) return (grade: 'E', points: 5.0);
    return (grade: 'F', points: 0.0);
  }

  static double inferCreditsFromCode(String code, {double fallback = 4.0}) {
    final clean = code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final m = RegExp(r'^[A-Z]{2,}\d{2}[A-Z]{2,4}(\d)(\d)(\d)[A-Z]*$').firstMatch(clean) ??
        RegExp(r'(\d)(\d)(\d)[A-Z]?$').firstMatch(clean);
    if (m != null) {
      final cr = int.tryParse(m.group(2) ?? '');
      if (cr != null && cr >= 1 && cr <= 6) return cr.toDouble();
    }
    return fallback;
  }

  static bool inferIsCie(String name, String code, num? isa1Max) {
    final n = name.toUpperCase();
    final c = code.toUpperCase();
    return c.startsWith('UZ') ||
        RegExp(r'\bCIE\b').hasMatch(c) ||
        RegExp(r'\bCIE\b').hasMatch(n) ||
        n.contains('INNOVATION') ||
        (isa1Max != null && isa1Max.toDouble() == 45.0);
  }

  factory IsaCourseMark.fromJson(Map<String, dynamic> json) {
    final code = (json['subject_code'] ?? '').toString();
    final name = (json['subject_name'] ?? code).toString();
    final rawIsa1Max = (json['isa1_max'] as num?)?.toDouble();
    final isCie = json['is_cie'] == true ||
        json['is_cie'] == 1 ||
        inferIsCie(name, code, rawIsa1Max);
    final i1Max = (rawIsa1Max != null && rawIsa1Max > 0)
        ? rawIsa1Max
        : (isCie ? 45.0 : 40.0);
    final i2Max = ((json['isa2_max'] as num?)?.toDouble() ?? 0) > 0
        ? (json['isa2_max'] as num).toDouble()
        : i1Max;
    final aMax = ((json['assignment_max'] as num?)?.toDouble() ?? 0) > 0
        ? (json['assignment_max'] as num).toDouble()
        : 10.0;
    final lMax = ((json['project_max'] as num?)?.toDouble() ?? 0) > 0
        ? (json['project_max'] as num).toDouble()
        : 20.0;
    final eMax = ((json['esa_max'] as num?)?.toDouble() ?? 0) > 0
        ? (json['esa_max'] as num).toDouble()
        : (isCie ? 50.0 : 100.0);
    final i1 = (json['isa1_score'] as num?)?.toDouble() ?? 30.0;
    final i2 = (json['isa2_score'] as num?)?.toDouble() ?? i1;
    final asg = (json['assignment_score'] as num?)?.toDouble() ?? 9.0;
    final lab = (json['project_or_lab'] as num?)?.toDouble() ?? 16.0;
    final esa = (json['expected_esa'] as num?)?.toDouble() ?? (isCie ? 40.0 : 80.0);
    var w1 = (json['isa1_weight'] as num?)?.toDouble() ?? 20.0;
    var w2 = (json['isa2_weight'] as num?)?.toDouble() ?? 20.0;
    var wa = (json['assignment_weight'] as num?)?.toDouble() ?? 10.0;
    if ((w1 - 22.5).abs() < 0.01 && (w2 - 22.5).abs() < 0.01 && (wa - 5.0).abs() < 0.01) {
      w1 = 20.0;
      w2 = 20.0;
      wa = 10.0;
    } else {
      if ((w1 - 22.5).abs() < 0.01) w1 = 20.0;
      if ((w2 - 22.5).abs() < 0.01) w2 = 20.0;
    }
    final wlab = (json['project_weight'] as num?)?.toDouble() ?? 20.0;
    final we = (json['esa_weight'] as num?)?.toDouble() ?? 50.0;
    final tMax = (json['total_max'] as num?)?.toDouble() ?? 0.0;
    final rawCr = (json['credits'] as num?)?.toDouble();
    final cr = (json['source'] == 'manual' && rawCr != null && rawCr > 0)
        ? rawCr.clamp(1.0, 10.0)
        : inferCreditsFromCode(code, fallback: (rawCr ?? 4.0).clamp(1.0, 10.0));

    return IsaCourseMark(
      subjectCode: code,
      subjectName: name,
      semester: (json['semester'] ?? '').toString(),
      credits: cr,
      isa1Score: i1.clamp(0.0, i1Max),
      isa1Max: i1Max,
      isa1Weight: w1.clamp(0.0, 200.0),
      isa2Score: i2.clamp(0.0, i2Max),
      isa2Max: i2Max,
      isa2Weight: w2.clamp(0.0, 200.0),
      assignmentScore: asg.clamp(0.0, aMax),
      assignmentMax: aMax,
      assignmentWeight: wa.clamp(0.0, 200.0),
      labScore: lab.clamp(0.0, lMax),
      labMax: lMax,
      labWeight: wlab.clamp(0.0, 200.0),
      expectedEsa: esa.clamp(0.0, eMax),
      esaMax: eMax,
      esaWeight: we.clamp(0.0, 200.0),
      totalMax: tMax > 0 ? tMax : 0.0,
      isCie: isCie,
      updatedAt: (json['updated_at'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'subject_code': subjectCode,
        'subject_name': subjectName,
        'semester': semester,
        'credits': credits,
        'isa1_score': isa1Score,
        'isa1_max': isa1Max,
        'isa1_weight': isa1Weight,
        'isa2_score': isa2Score,
        'isa2_max': isa2Max,
        'isa2_weight': isa2Weight,
        'assignment_score': assignmentScore,
        'assignment_max': assignmentMax,
        'assignment_weight': assignmentWeight,
        'project_or_lab': labScore,
        'project_max': labMax,
        'project_weight': labWeight,
        'expected_esa': expectedEsa,
        'esa_max': esaMax,
        'esa_weight': esaWeight,
        'total_max': totalMax,
        'is_cie': isCie,
        'updated_at': updatedAt,
      };
}

class PastSemesterRecord {
  String semester;
  double credits;
  double sgpa;

  PastSemesterRecord({
    required this.semester,
    required this.credits,
    required this.sgpa,
  });

  factory PastSemesterRecord.fromJson(Map<String, dynamic> json) => PastSemesterRecord(
        semester: (json['semester'] ?? '').toString().trim(),
        credits: ((json['credits'] as num?)?.toDouble() ?? 20.0).clamp(0.5, 60.0),
        sgpa: ((json['sgpa'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 10.0),
      );

  Map<String, dynamic> toJson() => {
        'semester': semester,
        'credits': credits,
        'sgpa': sgpa,
      };
}

class BookmarkRecord {
  final String filePath;
  final String title;
  final String breadcrumb;
  final int pageNumber;

  const BookmarkRecord({
    required this.filePath,
    required this.title,
    required this.breadcrumb,
    this.pageNumber = 1,
  });

  factory BookmarkRecord.fromJson(Map<String, dynamic> json) => BookmarkRecord(
        filePath: (json['file_path'] ?? '').toString(),
        title: (json['title'] ?? '').toString(),
        breadcrumb: (json['breadcrumb'] ?? '').toString(),
        pageNumber: (json['page_number'] as num?)?.toInt() ?? 1,
      );

  Map<String, dynamic> toJson() => {
        'file_path': filePath,
        'title': title,
        'breadcrumb': breadcrumb,
        'page_number': pageNumber,
      };
}

class StudySessionRecord {
  final String mode;
  final int durationSeconds;
  final String? subject;
  final String completedAt;

  const StudySessionRecord({
    required this.mode,
    required this.durationSeconds,
    this.subject,
    required this.completedAt,
  });

  factory StudySessionRecord.fromJson(Map<String, dynamic> json) => StudySessionRecord(
        mode: (json['mode'] ?? 'focus').toString(),
        durationSeconds: (json['duration_seconds'] as num?)?.toInt() ?? 1500,
        subject: json['subject']?.toString(),
        completedAt: (json['completed_at'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'mode': mode,
        'duration_seconds': durationSeconds,
        'subject': subject,
        'completed_at': completedAt,
      };
}

class SlideSourceRef {
  final String filePath;
  final String title;
  final String breadcrumb;
  final int page;
  final String snippet;
  final bool isCurrentPage;

  const SlideSourceRef({
    required this.filePath,
    required this.title,
    required this.breadcrumb,
    required this.page,
    required this.snippet,
    this.isCurrentPage = false,
  });
}

class AiVisualAttachment {
  final String kind; // slide | web | generated
  final String caption;
  final String sourceLabel;
  final String url;
  final Uint8List? localBytes;
  final String? slidePath;
  final int? page;

  const AiVisualAttachment({
    required this.kind,
    required this.caption,
    this.sourceLabel = '',
    this.url = '',
    this.localBytes,
    this.slidePath,
    this.page,
  });
}

class AiChatMessage {
  final String role; // user | assistant
  final String text;
  final String meta;
  final List<SlideSourceRef> sources;
  final List<AiVisualAttachment> visuals;
  final List<AssignmentItem> addedAssignments;

  const AiChatMessage({
    required this.role,
    required this.text,
    this.meta = '',
    this.sources = const [],
    this.visuals = const [],
    this.addedAssignments = const [],
  });
}

class PageNoteRecord {
  final String filePath;
  final int pageNumber;
  final String title;
  final String breadcrumb;
  final bool pinned;
  final String noteText;
  final String updatedAt;

  const PageNoteRecord({
    required this.filePath,
    required this.pageNumber,
    this.title = '',
    this.breadcrumb = '',
    this.pinned = false,
    this.noteText = '',
    this.updatedAt = '',
  });

  factory PageNoteRecord.fromJson(Map<String, dynamic> json) => PageNoteRecord(
        filePath: (json['file_path'] ?? '').toString(),
        pageNumber: (json['page_number'] as num?)?.toInt() ?? 1,
        title: (json['title'] ?? '').toString(),
        breadcrumb: (json['breadcrumb'] ?? '').toString(),
        pinned: json['pinned'] == true || json['pinned'] == 1,
        noteText: (json['note_text'] ?? '').toString(),
        updatedAt: (json['updated_at'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'file_path': filePath,
        'page_number': pageNumber,
        'title': title,
        'breadcrumb': breadcrumb,
        'pinned': pinned,
        'note_text': noteText,
        'updated_at': updatedAt,
      };
}

class StudySetItem {
  final int id;
  final String type; // flashcard | mcq | 2-mark | 4-mark
  final String topic;
  final int marks;
  final String front;
  final String question;
  final List<String> options;
  final int? correctIndex;
  final String answer;
  final String explanation;
  final int page;
  final String filePath;

  const StudySetItem({
    required this.id,
    required this.type,
    required this.topic,
    this.marks = 1,
    required this.front,
    required this.question,
    this.options = const [],
    this.correctIndex,
    required this.answer,
    this.explanation = '',
    this.page = 1,
    this.filePath = '',
  });
}
