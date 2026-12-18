import 'dart:async';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/app_models.dart';
import '../services/ai_service.dart';
import '../services/pdf_service.dart';
import '../services/pesu_service.dart';
import '../services/speech_service.dart';
import '../services/storage_service.dart';
import '../theme/app_themes.dart';

class AppState extends ChangeNotifier {
  final StorageService storage = StorageService();
  final PdfService pdfService = PdfService();
  final SpeechService speechService = SpeechService();
  late final PesuService pesuService;
  late final AiService aiService;

  bool initialized = false;

  // Theme
  String themeId = 'dark';
  BetterThemeTokens get theme => kAppThemes[themeId] ?? kAppThemes['dark']!;

  // Navigation (0=Study, 1=AskAI, 2=Attendance, 3=Planner, 4=Grades, 5=Settings)
  int activeTab = 0;

  // Auth & Profile
  StudentProfile? profile;
  bool isAuthenticated = false;
  bool _checkingAuth = false;

  // Courses & Slides
  Map<String, dynamic> courses = {};
  List<String> semesters = [];
  List<BookmarkRecord> bookmarks = [];
  List<BookmarkRecord> recentFiles = [];
  List<PageNoteRecord> pageNotes = [];
  List<String> missedStudyTopics = [];
  String? currentDocPath;
  String currentDocTitle = 'Choose a lecture to get started';
  String currentDocBreadcrumb = 'Tap Library to browse your slides';
  int currentPdfPage = 1;
  bool isFocusMode = false;

  // Sync state
  bool syncRunning = false;
  bool _syncCancelled = false;
  SyncProgressInfo? syncProgress;
  String syncStatusText = 'Ready to sync';

  // Attendance
  List<AttendanceRecord> attendanceList = [];
  String attendanceSemesterFilter = '';

  // Timetable
  List<TimetableEntry> timetable = [];
  int selectedTimetableDay = 0;

  // Assignments
  List<AssignmentItem> assignments = [];

  // GPA / ISA Marks & Cumulative CGPA
  List<IsaCourseMark> isaMarks = [];
  List<PastSemesterRecord> pastSemesters = [];
  String gpaSemesterFilter = '';

  // Pomodoro & Analytics
  String timerMode = 'focus'; // focus, short, long
  int focusMinutes = 25;
  int shortMinutes = 5;
  int longMinutes = 15;
  int remainingSeconds = 25 * 60;
  DateTime? _deadline;
  Timer? _ticker;
  List<StudySessionRecord> studySessions = [];
  bool get timerRunning => _deadline != null;

  // AI Assistant
  List<AiChatMessage> aiMessages = [];
  bool aiAsking = false;
  List<AiChatMessage> studyAiMessages = [];
  bool studyAiAsking = false;
  int aiTotalPdfs = 0;
  int aiCachedPdfs = 0;
  int aiCachedPages = 0;

  // Mac Companion Server URL
  String macServerUrl = '';

  AppState() {
    pesuService = PesuService(storage, pdfService);
    aiService = AiService(storage, pdfService);
  }

  Future<void> init() async {
    await storage.init();
    pesuService.loadSavedCookies();
    await aiService.init();

    themeId = storage.getString('theme_id') ?? 'dark';
    if (!kAppThemes.containsKey(themeId)) themeId = 'dark';
    macServerUrl = storage.getString('mac_server_url') ?? '';

    final profJson = storage.getJson('student_profile');
    if (profJson is Map<String, dynamic>) {
      profile = StudentProfile.fromJson(profJson);
    }

    courses = await storage.readCoursesJson();
    _rebuildSemesters();

    final bms = storage.getJson('bookmarks_v1');
    if (bms is List) {
      bookmarks = bms.whereType<Map<String, dynamic>>().map(BookmarkRecord.fromJson).toList();
    }
    final recs = storage.getJson('recent_v1');
    if (recs is List) {
      recentFiles = recs.whereType<Map<String, dynamic>>().map(BookmarkRecord.fromJson).toList();
    }
    final pnRaw = storage.getJson('page_notes_v1');
    if (pnRaw is List) {
      pageNotes = pnRaw.whereType<Map<String, dynamic>>().map(PageNoteRecord.fromJson).toList();
    }
    final missedRaw = storage.getJson('study_missed_topics_v1');
    if (missedRaw is List) {
      missedStudyTopics = missedRaw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    }

    final attRaw = storage.getJson('attendance_v1');
    if (attRaw is List) {
      attendanceList = attRaw.whereType<Map<String, dynamic>>().map(AttendanceRecord.fromJson).toList();
    }

    final ttRaw = storage.getJson('timetable_v1');
    if (ttRaw is List) {
      timetable = ttRaw.whereType<Map<String, dynamic>>().map(TimetableEntry.fromJson).toList();
    }

    final asgRaw = storage.getJson('assignments_v1');
    if (asgRaw is List) {
      assignments = asgRaw.whereType<Map<String, dynamic>>().map(AssignmentItem.fromJson).toList();
    }

    final isaRaw = storage.getJson('isa_marks_v1');
    if (isaRaw is List) {
      isaMarks = isaRaw.whereType<Map<String, dynamic>>().map(IsaCourseMark.fromJson).toList();
    }
    if (isaMarks.isEmpty) {
      _seedDefaultIsaMarks();
    }

    final pastRaw = storage.getJson('cgpa_past_semesters_v1');
    if (pastRaw is List) {
      pastSemesters = pastRaw
          .whereType<Map<String, dynamic>>()
          .map(PastSemesterRecord.fromJson)
          .where((p) => p.semester.isNotEmpty)
          .toList();
    }

    final sessRaw = storage.getJson('study_sessions_v1');
    if (sessRaw is List) {
      studySessions = sessRaw.whereType<Map<String, dynamic>>().map(StudySessionRecord.fromJson).toList();
    }

    focusMinutes = storage.getInt('focus_minutes', fallback: 25).clamp(1, 180);
    remainingSeconds = focusMinutes * 60;

    final lastDoc = storage.getJson('last_doc_v1');
    if (lastDoc is Map<String, dynamic> && (lastDoc['path'] ?? '').toString().isNotEmpty) {
      final path = lastDoc['path'].toString();
      if (await File(storage.resolveSlideAbsolutePath(path)).exists()) {
        currentDocPath = path;
        currentDocTitle = (lastDoc['title'] ?? p.basename(path)).toString();
        currentDocBreadcrumb = (lastDoc['breadcrumb'] ?? '').toString();
        currentPdfPage = (lastDoc['page'] as num?)?.toInt() ?? 1;
      }
    }

    initialized = true;
    notifyListeners();

    // Background checks
    await refreshAiStats();
    unawaited(checkAuthStatus());
  }

  void _rebuildSemesters() {
    final s = <String>{
      ...courses.keys,
      ...attendanceList.map((a) => a.semester).where((e) => e.isNotEmpty),
      ...isaMarks.map((m) => m.semester).where((e) => e.isNotEmpty),
    };
    semesters = s.toList()..sort();
    if (attendanceSemesterFilter.isEmpty && semesters.isNotEmpty) {
      attendanceSemesterFilter = semesters.last;
    }
    if (gpaSemesterFilter.isEmpty && semesters.isNotEmpty) {
      gpaSemesterFilter = semesters.last;
    }
  }

  void setTab(int idx) {
    activeTab = idx;
    notifyListeners();
  }

  Future<void> setTheme(String id) async {
    if (!kAppThemes.containsKey(id)) return;
    themeId = id;
    await storage.setString('theme_id', id);
    notifyListeners();
  }

  // --- Auth & Profile ---
  Future<void> checkAuthStatus() async {
    if (_checkingAuth) return;
    _checkingAuth = true;
    try {
      isAuthenticated = await pesuService.isSessionValid();
      if (isAuthenticated) {
        try {
          final pesuSems = await pesuService.getSemesters();
          final merged = <String>{...semesters, ...pesuSems.keys};
          semesters = merged.toList()..sort();
        } catch (_) {}
      }
    } finally {
      _checkingAuth = false;
      notifyListeners();
    }
  }

  Future<PesuAuthResponse> loginPesu(String username, String password) async {
    final res = await pesuService.login(username, password);
    if (res.success) {
      await _onAuthSuccess(res.profile);
    }
    return res;
  }

  Future<PesuAuthResponse> verifyPesuOtp(String otp) async {
    final res = await pesuService.verifyOtp(otp);
    if (res.success) {
      await _onAuthSuccess(res.profile);
    }
    return res;
  }

  Future<void> _onAuthSuccess(StudentProfile? fetchedProfile) async {
    isAuthenticated = true;
    if (fetchedProfile != null) {
      profile = fetchedProfile;
      await storage.setJson('student_profile', fetchedProfile.toJson());
    }
    notifyListeners();
    await checkAuthStatus();
    // Auto-sync live academic data cleanly
    try {
      await syncAllAcademicData();
    } catch (_) {}
  }

  Future<void> saveProfile(StudentProfile next) async {
    profile = next;
    await storage.setJson('student_profile', next.toJson());
    notifyListeners();
  }

  Future<void> logoutPesu() async {
    await pesuService.clearSession();
    isAuthenticated = false;
    profile = null;
    await storage.remove('student_profile');
    notifyListeners();
  }

  Future<void> syncAllAcademicData() async {
    if (!await pesuService.isSessionValid()) {
      isAuthenticated = false;
      notifyListeners();
      throw StateError('Please connect your PESU Academy account first.');
    }
    await syncAttendanceFromPesu();
    await syncTimetableFromPesu();
    await syncIsaMarksFromPesu();
  }

  // --- Slides Library & Sync ---
  Future<void> openSlide(
    String relPath, {
    required String title,
    required String breadcrumb,
    int page = 1,
    bool switchToStudyTab = true,
  }) async {
    currentDocPath = relPath;
    currentDocTitle = title;
    currentDocBreadcrumb = breadcrumb;
    currentPdfPage = page < 1 ? 1 : page;
    if (switchToStudyTab) activeTab = 0;

    recentFiles.removeWhere((r) => r.filePath == relPath);
    recentFiles.insert(
      0,
      BookmarkRecord(
        filePath: relPath,
        title: title,
        breadcrumb: breadcrumb,
        pageNumber: currentPdfPage,
      ),
    );
    if (recentFiles.length > 30) recentFiles = recentFiles.sublist(0, 30);

    await storage.setJson('recent_v1', recentFiles.map((e) => e.toJson()).toList());
    await _saveLastDocState();
    notifyListeners();
  }

  Future<void> updateCurrentPdfPage(int page) async {
    if (currentPdfPage == page) return;
    currentPdfPage = page;
    await _saveLastDocState();
    notifyListeners();
  }

  Future<void> _saveLastDocState() async {
    if (currentDocPath == null) return;
    await storage.setJson('last_doc_v1', {
      'path': currentDocPath,
      'title': currentDocTitle,
      'breadcrumb': currentDocBreadcrumb,
      'page': currentPdfPage,
    });
  }

  void setFocusMode(bool enabled) {
    isFocusMode = enabled;
    notifyListeners();
  }

  bool isBookmarked(String? path) =>
      path != null && bookmarks.any((b) => b.filePath == path);

  Future<void> toggleBookmarkCurrent() async {
    final path = currentDocPath;
    if (path == null) return;
    if (isBookmarked(path)) {
      bookmarks.removeWhere((b) => b.filePath == path);
    } else {
      bookmarks.insert(
        0,
        BookmarkRecord(
          filePath: path,
          title: currentDocTitle,
          breadcrumb: currentDocBreadcrumb,
          pageNumber: currentPdfPage,
        ),
      );
    }
    await storage.setJson('bookmarks_v1', bookmarks.map((e) => e.toJson()).toList());
    notifyListeners();
  }

  PageNoteRecord? pageNoteFor(String? path, int page) {
    if (path == null || path.isEmpty) return null;
    final low = path.toLowerCase();
    for (final n in pageNotes) {
      if (n.filePath.toLowerCase() == low && n.pageNumber == page) return n;
    }
    return null;
  }

  Future<void> savePageNote({
    required String filePath,
    required int pageNumber,
    required bool pinned,
    required String noteText,
    String title = '',
    String breadcrumb = '',
  }) async {
    final cleanNote = noteText.trim();
    final low = filePath.toLowerCase();
    pageNotes.removeWhere((n) => n.filePath.toLowerCase() == low && n.pageNumber == pageNumber);
    if (pinned || cleanNote.isNotEmpty) {
      pageNotes.insert(
        0,
        PageNoteRecord(
          filePath: filePath,
          pageNumber: pageNumber,
          title: title.isNotEmpty ? title : currentDocTitle,
          breadcrumb: breadcrumb.isNotEmpty ? breadcrumb : currentDocBreadcrumb,
          pinned: pinned,
          noteText: cleanNote,
          updatedAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    await storage.setJson('page_notes_v1', pageNotes.map((e) => e.toJson()).toList());
    notifyListeners();
  }

  Future<void> recordStudyTopicResult(String topic, bool gotIt) async {
    final t = topic.trim();
    if (t.isEmpty) return;
    if (gotIt) {
      missedStudyTopics.remove(t);
    } else if (!missedStudyTopics.contains(t)) {
      missedStudyTopics.add(t);
    }
    await storage.setJson('study_missed_topics_v1', missedStudyTopics);
    notifyListeners();
  }

  Future<void> startMaterialsSync({String? semester, String? subjectId}) async {
    if (syncRunning) return;
    syncRunning = true;
    _syncCancelled = false;
    syncStatusText = 'Connecting to PESU Academy…';
    syncProgress = const SyncProgressInfo(phase: 'downloading', progress: 0);
    notifyListeners();

    try {
      courses = await pesuService.syncMaterials(
        selectedSemester: (semester == null || semester.isEmpty) ? null : semester,
        selectedSubjectId: subjectId,
        onProgress: (info) {
          syncProgress = info;
          syncStatusText = info.currentSubject.isNotEmpty
              ? '${info.currentSubject} (${info.downloaded} new)'
              : 'Syncing course materials…';
          notifyListeners();
        },
        isCancelled: () => _syncCancelled,
      );
      _rebuildSemesters();
      syncStatusText = _syncCancelled
          ? 'Sync cancelled'
          : 'Sync complete (${syncProgress?.downloaded ?? 0} new)';
      await refreshAiStats();
    } catch (e) {
      syncStatusText = 'Sync failed: $e';
      rethrow;
    } finally {
      syncRunning = false;
      notifyListeners();
    }
  }

  void cancelMaterialsSync() {
    _syncCancelled = true;
    notifyListeners();
  }

  Future<({int unitsProcessed, int unitsMerged})> mergeAllUnitPdfs() async {
    final res = await pdfService.mergeAllUnits(storage.slidesDir);
    courses = await storage.readCoursesJson();
    // Ensure courses.json has class_no: 0 entries for merged files
    for (final semEntry in courses.entries) {
      final subjects = semEntry.value;
      if (subjects is! Map) continue;
      for (final subjEntry in subjects.entries) {
        final subjObj = subjEntry.value;
        if (subjObj is! Map) continue;
        final units = subjObj['units'];
        if (units is! Map) continue;
        for (final unitEntry in units.entries) {
          final classes = unitEntry.value;
          if (classes is! List) continue;
          String? sampleRel;
          for (final lec in classes) {
            if (lec is Map && lec['files'] is List && (lec['files'] as List).isNotEmpty) {
              sampleRel = (lec['files'][0]['path'] ?? '').toString();
              if (sampleRel.isNotEmpty) break;
            }
          }
          if (sampleRel == null || sampleRel.isEmpty) continue;
          final dir = File(storage.resolveSlideAbsolutePath(sampleRel)).parent;
          if (!await dir.exists()) continue;
          final children = await dir.list().toList();
          final mergedFile = children.whereType<File>().firstWhere(
                (f) => p.basename(f.path).startsWith('00 - [Combined]'),
                orElse: () => File(''),
              );
          if (mergedFile.path.isNotEmpty) {
            final rel = p.relative(mergedFile.path, from: storage.slidesDir.path).replaceAll('\\', '/');
            final existing0 = classes.cast<Map?>().firstWhere(
                  (c) => c != null && c['class_no'] == 0,
                  orElse: () => null,
                );
            final fileEntry = {'name': p.basename(mergedFile.path), 'path': rel, 'type': 'pdf'};
            if (existing0 != null) {
              existing0['files'] = [fileEntry];
            } else {
              classes.insert(0, {
                'class_no': 0,
                'title': '📚 All Lectures Combined (${unitEntry.key})',
                'files': [fileEntry],
              });
            }
          }
        }
      }
    }
    await storage.writeCoursesJson(courses);
    await refreshAiStats();
    notifyListeners();
    return res;
  }

  // --- Companion Mac Server Two-Way Wi-Fi Sync ---
  Future<({int downloaded, int uploaded, int totalPdfs})> syncFromMacServer(
    String serverUrl, {
    void Function(String status)? onStatus,
  }) async {
    var targetUrl = serverUrl.trim();
    if (targetUrl.isEmpty) {
      onStatus?.call('Searching for Better PESU on Wi-Fi…');
      final found = await pesuService.discoverMacServerOnWifi();
      if (found == null || found.isEmpty) {
        throw StateError('Could not auto-find Mac on Wi-Fi. Open Better PESU Acad on your Mac and enter its Sync URL from Settings.');
      }
      targetUrl = found;
    }

    macServerUrl = targetUrl;
    await storage.setString('mac_server_url', macServerUrl);
    onStatus?.call('Merging laptop & phone data…');

    // Collect local PDFs on phone
    final localSlideFiles = <String>[];
    if (await storage.slidesDir.exists()) {
      await for (final ent in storage.slidesDir.list(recursive: true, followLinks: false)) {
        if (ent is File && ent.path.toLowerCase().endsWith('.pdf')) {
          localSlideFiles.add(p.relative(ent.path, from: storage.slidesDir.path).replaceAll('\\', '/'));
        }
      }
    }

    final aiCfg = aiService.config;
    final payload = {
      'profile': profile?.toJson(),
      'courses': courses,
      'attendance': attendanceList.map((e) => e.toJson()).toList(),
      'isa_marks': isaMarks.map((e) => e.toJson()).toList(),
      'timetable': timetable.map((e) => e.toJson()).toList(),
      'assignments': assignments.map((e) => e.toJson()).toList(),
      'bookmarks': bookmarks.map((e) => e.toJson()).toList(),
      'page_notes': pageNotes.map((e) => e.toJson()).toList(),
      'missed_topics': missedStudyTopics,
      'past_semesters': pastSemesters.map((e) => e.toJson()).toList(),
      'ai_config': {
        'keys': aiCfg.keys,
        'models': aiCfg.models,
        'base_urls': aiCfg.baseUrls,
      },
      'include_ai_keys': true,
      'client_slide_files': localSlideFiles,
    };

    final merged = await pesuService.twoWaySyncWithMac(macServerUrl, payload);

    if (merged['courses'] is Map<String, dynamic>) {
      courses = merged['courses'] as Map<String, dynamic>;
      await storage.writeCoursesJson(courses);
    }
    if (merged['profile'] is Map<String, dynamic>) {
      profile = StudentProfile.fromJson(merged['profile'] as Map<String, dynamic>);
      await storage.setJson('student_profile', profile!.toJson());
    }
    if (merged['attendance'] is List) {
      attendanceList = (merged['attendance'] as List)
          .whereType<Map<String, dynamic>>()
          .map(AttendanceRecord.fromJson)
          .toList();
      await _saveAttendance();
    }
    if (merged['timetable'] is List) {
      timetable = (merged['timetable'] as List)
          .whereType<Map<String, dynamic>>()
          .map(TimetableEntry.fromJson)
          .toList();
      await _saveTimetable();
    }
    if (merged['assignments'] is List) {
      assignments = (merged['assignments'] as List)
          .whereType<Map<String, dynamic>>()
          .map(AssignmentItem.fromJson)
          .toList();
      await _saveAssignments();
    }
    if (merged['bookmarks'] is List) {
      bookmarks = (merged['bookmarks'] as List)
          .whereType<Map<String, dynamic>>()
          .map(BookmarkRecord.fromJson)
          .toList();
      await storage.setJson('bookmarks_v1', bookmarks.map((e) => e.toJson()).toList());
    }
    if (merged['page_notes'] is List) {
      pageNotes = (merged['page_notes'] as List)
          .whereType<Map<String, dynamic>>()
          .map(PageNoteRecord.fromJson)
          .toList();
      await storage.setJson('page_notes_v1', pageNotes.map((e) => e.toJson()).toList());
    }
    if (merged['missed_topics'] is List) {
      missedStudyTopics = (merged['missed_topics'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
      await storage.setJson('study_missed_topics_v1', missedStudyTopics);
    }
    if (merged['past_semesters'] is List) {
      pastSemesters = (merged['past_semesters'] as List)
          .whereType<Map<String, dynamic>>()
          .map(PastSemesterRecord.fromJson)
          .where((p) => p.semester.isNotEmpty)
          .toList();
      await _savePastSemesters();
    }
    if (merged['isa_marks'] is List && (merged['isa_marks'] as List).isNotEmpty) {
      isaMarks = (merged['isa_marks'] as List)
          .whereType<Map<String, dynamic>>()
          .map(IsaCourseMark.fromJson)
          .toList();
      await _saveIsaMarks();
    }
    if (merged['ai_config'] is Map<String, dynamic>) {
      final macAi = merged['ai_config'] as Map<String, dynamic>;
      final nextKeys = Map<String, String>.from(aiCfg.keys);
      final nextModels = Map<String, String>.from(aiCfg.models);
      final nextUrls = Map<String, String>.from(aiCfg.baseUrls);
      if (macAi['keys'] is Map) {
        (macAi['keys'] as Map).forEach((k, v) {
          final vs = (v ?? '').toString().trim();
          if (vs.isNotEmpty && !vs.contains('••••') && (nextKeys[k.toString()] ?? '').isEmpty) {
            nextKeys[k.toString()] = vs;
          }
        });
      }
      if (macAi['models'] is Map) {
        (macAi['models'] as Map).forEach((k, v) {
          final vs = (v ?? '').toString().trim();
          if (vs.isNotEmpty && (nextModels[k.toString()] ?? '').isEmpty) {
            nextModels[k.toString()] = vs;
          }
        });
      }
      if (macAi['base_urls'] is Map) {
        (macAi['base_urls'] as Map).forEach((k, v) {
          final vs = (v ?? '').toString().trim();
          if (vs.isNotEmpty && (nextUrls[k.toString()] ?? '').isEmpty) {
            nextUrls[k.toString()] = vs;
          }
        });
      }
      await aiService.saveConfig(AiConfigState(
        provider: aiCfg.provider,
        temperature: aiCfg.temperature,
        keys: nextKeys,
        models: nextModels,
        baseUrls: nextUrls,
      ));
    }

    // Download missing PDFs from Mac -> Phone
    final toDownload = ((merged['missing_on_client'] as List?) ?? []).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    var downloaded = 0;
    for (var i = 0; i < toDownload.length; i++) {
      onStatus?.call('Downloading Mac slides ${i + 1} / ${toDownload.length}…');
      if (await pesuService.downloadSlideFromMac(macServerUrl, toDownload[i])) {
        downloaded++;
      }
    }

    // Upload missing PDFs from Phone -> Mac
    final toUpload = ((merged['missing_on_server'] as List?) ?? []).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    var uploaded = 0;
    for (var i = 0; i < toUpload.length; i++) {
      onStatus?.call('Sending phone slides ${i + 1} / ${toUpload.length}…');
      final f = File(storage.resolveSlideAbsolutePath(toUpload[i]));
      if (await pesuService.uploadSlideToMac(macServerUrl, toUpload[i], f)) {
        uploaded++;
      }
    }

    _rebuildSemesters();
    await refreshAiStats();
    notifyListeners();
    final serverTotal = ((merged['server_slide_files'] as List?) ?? []).length;
    return (
      downloaded: downloaded,
      uploaded: uploaded,
      totalPdfs: serverTotal > localSlideFiles.length ? serverTotal : localSlideFiles.length,
    );
  }

  // --- Attendance ---
  List<AttendanceRecord> get filteredAttendance {
    if (attendanceSemesterFilter.isEmpty) return attendanceList;
    return attendanceList
        .where((a) => a.semester.toLowerCase() == attendanceSemesterFilter.toLowerCase())
        .toList();
  }

  void setAttendanceSemesterFilter(String sem) {
    attendanceSemesterFilter = sem;
    notifyListeners();
  }

  Future<void> _saveAttendance() async {
    await storage.setJson('attendance_v1', attendanceList.map((e) => e.toJson()).toList());
  }

  Future<void> upsertAttendance(AttendanceRecord record) async {
    final fixedCond = record.conducted < record.attended ? record.attended : record.conducted;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final clean = AttendanceRecord(
      subjectCode: record.subjectCode.trim(),
      subjectName: record.subjectName.trim().isEmpty ? record.subjectCode.trim() : record.subjectName.trim(),
      semester: record.semester.trim(),
      attended: record.attended < 0 ? 0 : record.attended,
      conducted: fixedCond,
      targetPercentage: record.targetPercentage.clamp(1.0, 100.0),
      source: record.source,
      updatedAt: nowIso,
    );

    final idx = attendanceList.indexWhere((a) => a.subjectCode == clean.subjectCode);
    if (idx >= 0) {
      // Preserve custom target if scraped
      if (clean.source == 'scraped') {
        clean.targetPercentage = attendanceList[idx].targetPercentage;
      }
      if (clean.semester.isEmpty) clean.semester = attendanceList[idx].semester;
      attendanceList[idx] = clean;
    } else {
      attendanceList.add(clean);
    }
    _rebuildSemesters();
    await _saveAttendance();
    notifyListeners();
  }

  Future<void> deleteAttendance(String subjectCode) async {
    attendanceList.removeWhere((a) => a.subjectCode == subjectCode);
    await _saveAttendance();
    notifyListeners();
  }

  Future<int> syncAttendanceFromPesu({String? semesterName}) async {
    final sems = await pesuService.getSemesters();
    if (sems.isEmpty) throw StateError('No semesters found on PESU Academy.');
    var semName = semesterName ?? attendanceSemesterFilter;
    String? semId;
    if (semName.isNotEmpty && sems.containsKey(semName)) {
      semId = sems[semName];
    } else {
      semName = sems.keys.last;
      semId = sems[semName];
    }
    final synced = await pesuService.syncAttendance(semId!, semesterName: semName);
    for (final rec in synced) {
      await upsertAttendance(rec);
    }
    return synced.length;
  }

  String exportAttendanceCsv() {
    final rows = <List<dynamic>>[
      ['Subject Code', 'Subject Name', 'Attended', 'Conducted', 'Percentage', 'Target %', 'Semester'],
      ...attendanceList.map((a) => [
            a.subjectCode,
            a.subjectName,
            a.attended,
            a.conducted,
            a.currentPercentage,
            a.targetPercentage,
            a.semester,
          ]),
    ];
    return const CsvEncoder().convert(rows);
  }

  Future<int> importAttendanceCsv(String csvText) async {
    final rows = const CsvDecoder().convert(csvText);
    var count = 0;
    for (final row in rows) {
      if (row.length < 4) continue;
      final code = row[0].toString().trim();
      final name = row[1].toString().trim();
      final att = int.tryParse(row[2].toString().trim());
      final cond = int.tryParse(row[3].toString().trim());
      if (code.isEmpty || att == null || cond == null) continue;
      final target = row.length >= 6 ? (double.tryParse(row[5].toString().trim()) ?? 75.0) : 75.0;
      final sem = row.length >= 7 ? row[6].toString().trim() : attendanceSemesterFilter;
      await upsertAttendance(AttendanceRecord(
        subjectCode: code,
        subjectName: name.isEmpty ? code : name,
        semester: sem,
        attended: att,
        conducted: cond,
        targetPercentage: target,
        source: 'csv_import',
      ));
      count++;
    }
    return count;
  }

  // --- Timetable ---
  List<TimetableEntry> timetableForDay(int day) {
    final list = timetable.where((t) => t.dayOfWeek == day).toList();
    list.sort((a, b) => a.periodNumber.compareTo(b.periodNumber));
    return list;
  }

  void setTimetableDay(int day) {
    selectedTimetableDay = day;
    notifyListeners();
  }

  Future<void> _saveTimetable() async {
    await storage.setJson('timetable_v1', timetable.map((e) => e.toJson()).toList());
  }

  Future<void> upsertTimetableEntry(TimetableEntry entry) async {
    final idx = timetable.indexWhere((t) => t.id == entry.id);
    if (idx >= 0) {
      timetable[idx] = entry;
    } else {
      timetable.add(entry);
    }
    await _saveTimetable();
    notifyListeners();
  }

  Future<void> deleteTimetableEntry(String id) async {
    timetable.removeWhere((t) => t.id == id);
    await _saveTimetable();
    notifyListeners();
  }

  Future<void> clearTimetableDay(int day) async {
    timetable.removeWhere((t) => t.dayOfWeek == day);
    await _saveTimetable();
    notifyListeners();
  }

  Future<int> syncTimetableFromPesu() async {
    final synced = await pesuService.syncTimetable();
    if (synced.isNotEmpty) {
      timetable = synced;
      await _saveTimetable();
      notifyListeners();
    }
    return synced.length;
  }

  // --- Assignments ---
  Future<void> _saveAssignments() async {
    await storage.setJson('assignments_v1', assignments.map((e) => e.toJson()).toList());
  }

  Future<void> upsertAssignment(AssignmentItem item) async {
    item.updatedAt = DateTime.now().toUtc().toIso8601String();
    final idx = assignments.indexWhere((a) => a.id == item.id);
    if (idx >= 0) {
      assignments[idx] = item;
    } else {
      assignments.add(item);
    }
    assignments.sort((a, b) {
      if (a.isCompleted != b.isCompleted) return a.isCompleted ? 1 : -1;
      return a.dueDate.compareTo(b.dueDate);
    });
    await _saveAssignments();
    notifyListeners();
  }

  Future<void> toggleAssignment(String id) async {
    final idx = assignments.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    assignments[idx].status = assignments[idx].isCompleted ? 'pending' : 'completed';
    assignments[idx].updatedAt = DateTime.now().toUtc().toIso8601String();
    await _saveAssignments();
    notifyListeners();
  }

  Future<void> deleteAssignment(String id) async {
    assignments.removeWhere((a) => a.id == id);
    await _saveAssignments();
    notifyListeners();
  }

  // --- GPA & ISA Predictor ---
  void _seedDefaultIsaMarks() {
    isaMarks = [
      IsaCourseMark(
        subjectCode: 'UE25CS252A',
        subjectName: 'Data Structures and its Applications',
        semester: gpaSemesterFilter.isNotEmpty ? gpaSemesterFilter : 'Sem-3',
        credits: 4,
        isa1Score: 32,
        isa2Score: 35,
        assignmentScore: 9,
      ),
      IsaCourseMark(
        subjectCode: 'UE25CS242A',
        subjectName: 'Operating Systems',
        semester: gpaSemesterFilter.isNotEmpty ? gpaSemesterFilter : 'Sem-3',
        credits: 4,
        isa1Score: 30,
        isa2Score: 31,
        assignmentScore: 8.5,
      ),
      IsaCourseMark(
        subjectCode: 'UE25MA251A',
        subjectName: 'Mathematics III',
        semester: gpaSemesterFilter.isNotEmpty ? gpaSemesterFilter : 'Sem-3',
        credits: 4,
        isa1Score: 28,
        isa2Score: 33,
        assignmentScore: 8,
      ),
    ];
  }

  List<IsaCourseMark> get filteredIsaMarks {
    if (gpaSemesterFilter.isEmpty) return isaMarks;
    final matched = isaMarks
        .where((m) => m.semester.isEmpty || m.semester.toLowerCase() == gpaSemesterFilter.toLowerCase())
        .toList();
    return matched;
  }

  double get predictedSgpa {
    final list = filteredIsaMarks;
    if (list.isEmpty) return 0.0;
    var totalCr = 0.0;
    var weighted = 0.0;
    for (final c in list) {
      totalCr += c.credits;
      weighted += c.credits * c.gradeInfo.points;
    }
    return totalCr > 0 ? double.parse((weighted / totalCr).toStringAsFixed(2)) : 0.0;
  }

  double get totalGpaCredits =>
      filteredIsaMarks.fold<double>(0.0, (acc, c) => acc + c.credits);

  double get totalCgpaCredits {
    final activeSem = gpaSemesterFilter.trim().toLowerCase();
    var totalCr = totalGpaCredits;
    for (final p in pastSemesters) {
      if (activeSem.isNotEmpty && p.semester.trim().toLowerCase() == activeSem) continue;
      if (p.credits > 0) totalCr += p.credits;
    }
    return totalCr;
  }

  double get predictedCgpa {
    final activeSem = gpaSemesterFilter.trim().toLowerCase();
    final curCr = totalGpaCredits;
    var totalCr = curCr;
    var weighted = curCr * predictedSgpa;
    for (final p in pastSemesters) {
      if (activeSem.isNotEmpty && p.semester.trim().toLowerCase() == activeSem) continue;
      if (p.credits > 0) {
        totalCr += p.credits;
        weighted += p.credits * p.sgpa;
      }
    }
    return totalCr > 0 ? double.parse((weighted / totalCr).toStringAsFixed(2)) : 0.0;
  }

  Future<void> _savePastSemesters() async {
    await storage.setJson('cgpa_past_semesters_v1', pastSemesters.map((e) => e.toJson()).toList());
  }

  Future<void> upsertPastSemester(PastSemesterRecord rec) async {
    final key = rec.semester.trim().toLowerCase();
    if (key.isEmpty || rec.credits <= 0) return;
    final idx = pastSemesters.indexWhere((p) => p.semester.trim().toLowerCase() == key);
    if (idx >= 0) {
      pastSemesters[idx] = rec;
    } else {
      pastSemesters.add(rec);
    }
    await _savePastSemesters();
    notifyListeners();
  }

  Future<void> deletePastSemester(PastSemesterRecord rec) async {
    pastSemesters.remove(rec);
    await _savePastSemesters();
    notifyListeners();
  }

  void setGpaSemesterFilter(String sem) {
    gpaSemesterFilter = sem;
    notifyListeners();
  }

  Future<void> _saveIsaMarks() async {
    await storage.setJson('isa_marks_v1', isaMarks.map((e) => e.toJson()).toList());
  }

  Future<void> updateIsaCourse(IsaCourseMark mark) async {
    mark.updatedAt = DateTime.now().toUtc().toIso8601String();
    await _saveIsaMarks();
    notifyListeners();
  }

  Future<void> addIsaCourse(IsaCourseMark mark) async {
    isaMarks.add(mark);
    await _saveIsaMarks();
    notifyListeners();
  }

  Future<void> deleteIsaCourse(IsaCourseMark mark) async {
    isaMarks.remove(mark);
    await _saveIsaMarks();
    notifyListeners();
  }

  Future<int> syncIsaMarksFromPesu({String? semesterName}) async {
    final sem = semesterName ?? gpaSemesterFilter;
    final fetched = await pesuService.syncIsaMarksDetailed(semesterName: sem);
    if (fetched.isNotEmpty) {
      mergeFetchedIsaMarks(fetched, semesterName: sem);
      _rebuildSemesters();
      await _saveIsaMarks();
      notifyListeners();
    }
    return fetched.length;
  }

  /// Merges freshly fetched PESU marks into [isaMarks] while strictly preserving
  /// any existing course's user-configured marking scheme, weightages, and max caps.
  void mergeFetchedIsaMarks(
    List<({IsaCourseMark mark, bool hasIsa1, bool hasIsa2, bool hasAsg, bool hasLab})> fetched, {
    String semesterName = '',
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    for (final rec in fetched) {
      final f = rec.mark;
      final codeKey = f.subjectCode.trim().toLowerCase();
      final semKey = (f.semester.isNotEmpty ? f.semester : semesterName).trim().toLowerCase();
      final idx = isaMarks.indexWhere((m) {
        if (m.subjectCode.trim().toLowerCase() != codeKey) return false;
        final mSem = m.semester.trim().toLowerCase();
        return mSem.isEmpty || semKey.isEmpty || mSem == semKey;
      });
      if (idx >= 0) {
        final existing = isaMarks[idx];
        if (rec.hasIsa1) {
          existing.isa1Score = f.isa1Score.clamp(0.0, existing.isa1Max);
        }
        if (rec.hasIsa2) {
          existing.isa2Score = f.isa2Score.clamp(0.0, existing.isa2Max);
        }
        if (rec.hasAsg) {
          existing.assignmentScore = f.assignmentScore.clamp(0.0, existing.assignmentMax);
        }
        if (rec.hasLab && existing.isFiveCredits) {
          existing.labScore = f.labScore.clamp(0.0, existing.labMax);
        }
        if (existing.subjectName.trim().isEmpty ||
            existing.subjectName.trim().toLowerCase() == codeKey) {
          existing.subjectName = f.subjectName;
        }
        if (existing.semester.trim().isEmpty && f.semester.isNotEmpty) {
          existing.semester = f.semester;
        }
        existing.updatedAt = now;
      } else {
        if (f.semester.isEmpty && semesterName.isNotEmpty) {
          f.semester = semesterName;
        }
        f.updatedAt = now;
        isaMarks.add(f);
      }
    }
  }

  // --- Pomodoro Timer ---
  void setTimerMode(String nextMode) {
    pauseTimer();
    timerMode = nextMode;
    remainingSeconds = _minutesForMode(nextMode) * 60;
    notifyListeners();
  }

  int _minutesForMode(String m) {
    if (m == 'short') return shortMinutes;
    if (m == 'long') return longMinutes;
    return focusMinutes;
  }

  Future<void> setCustomFocusMinutes(int mins) async {
    focusMinutes = mins.clamp(1, 180);
    await storage.setInt('focus_minutes', focusMinutes);
    if (timerMode == 'focus') {
      pauseTimer();
      remainingSeconds = focusMinutes * 60;
    }
    notifyListeners();
  }

  void toggleTimer() {
    if (_deadline != null) {
      pauseTimer();
    } else {
      if (remainingSeconds <= 0) remainingSeconds = _minutesForMode(timerMode) * 60;
      _deadline = DateTime.now().add(Duration(seconds: remainingSeconds));
      _ticker = Timer.periodic(const Duration(milliseconds: 300), (_) => _tickTimer());
      notifyListeners();
    }
  }

  void pauseTimer() {
    if (_deadline != null) {
      remainingSeconds = ((_deadline!.difference(DateTime.now()).inMilliseconds) / 1000).ceil().clamp(0, 10800);
    }
    _deadline = null;
    _ticker?.cancel();
    _ticker = null;
    notifyListeners();
  }

  void _tickTimer() {
    if (_deadline == null) return;
    final left = ((_deadline!.difference(DateTime.now()).inMilliseconds) / 1000).ceil();
    if (left <= 0) {
      remainingSeconds = 0;
      pauseTimer();
      if (timerMode == 'focus') {
        unawaited(logStudySession(
          mode: 'focus',
          durationSeconds: focusMinutes * 60,
          subject: currentDocBreadcrumb.split(' / ').length >= 2
              ? currentDocBreadcrumb.split(' / ')[1]
              : null,
        ));
      }
    } else if (left != remainingSeconds) {
      remainingSeconds = left;
      notifyListeners();
    }
  }

  Future<void> logStudySession({
    required String mode,
    required int durationSeconds,
    String? subject,
  }) async {
    studySessions.add(StudySessionRecord(
      mode: mode,
      durationSeconds: durationSeconds,
      subject: subject,
      completedAt: DateTime.now().toIso8601String(),
    ));
    await storage.setJson('study_sessions_v1', studySessions.map((e) => e.toJson()).toList());
    notifyListeners();
  }

  int get completedFocusCount => studySessions.where((s) => s.mode == 'focus').length;

  // --- AI Slides Assistant ---
  Future<void> refreshAiStats() async {
    final stats = await aiService.getIndexStats(courses);
    aiTotalPdfs = stats.totalPdfs;
    aiCachedPdfs = stats.cachedPdfs;
    aiCachedPages = stats.cachedPages;
    notifyListeners();
  }

  Future<({int filesIndexed, int pagesWithText, int subjectsCount})> indexSlidesForAi({
    bool force = false,
  }) async {
    final res = await aiService.indexAllSlides(courses, forceRefresh: force);
    await refreshAiStats();
    return res;
  }

  List<String> get _knownSubjectNames {
    final s = <String>{
      ...attendanceList.map((a) => a.subjectName).where((n) => n.isNotEmpty),
      ...isaMarks.map((m) => m.subjectName).where((n) => n.isNotEmpty),
    };
    return s.toList()..sort();
  }

  Future<void> _applyAiAddedAssignments(List<AssignmentItem> added) async {
    for (final a in added) {
      await upsertAssignment(a);
    }
  }

  Future<void> askAi({
    required String question,
    String scope = 'all',
    String semester = '',
    String subject = '',
    String unit = '',
    String filePath = '',
  }) async {
    final q = question.trim();
    if (q.isEmpty || aiAsking) return;

    aiMessages.add(AiChatMessage(role: 'user', text: q));
    aiAsking = true;
    notifyListeners();

    try {
      final res = await aiService.askSlides(
        courses: courses,
        question: q,
        scope: scope,
        semester: semester,
        subject: subject,
        unit: unit,
        filePath: filePath,
        currentPage: scope == 'file' && filePath.isNotEmpty ? currentPdfPage : null,
        knownSubjects: _knownSubjectNames,
        pageNotes: pageNotes,
        history: aiMessages.where((m) => m.meta != 'Error').toList(),
      );
      await _applyAiAddedAssignments(res.addedAssignments);
      aiMessages.add(AiChatMessage(
        role: 'assistant',
        text: res.answer,
        meta: '${aiService.config.provider} · ${aiService.config.activeModel} · searched ${res.slidesSearched} PDF(s)',
        sources: res.sources,
        visuals: res.visuals,
        addedAssignments: res.addedAssignments,
      ));
      await refreshAiStats();
    } catch (e) {
      aiMessages.add(AiChatMessage(
        role: 'assistant',
        text: 'Error: $e\n\nTip: Check your AI Provider & API Key in Settings.',
        meta: 'Error',
      ));
    } finally {
      aiAsking = false;
      notifyListeners();
    }
  }

  Future<void> askStudySlideAi({
    required String question,
    String mode = 'page', // page | file | subject
  }) async {
    final q = question.trim();
    final docPath = currentDocPath ?? '';
    if (q.isEmpty || docPath.isEmpty || studyAiAsking) return;

    studyAiMessages.add(AiChatMessage(role: 'user', text: q));
    studyAiAsking = true;
    notifyListeners();

    final parts = docPath.replaceAll('\\', '/').split('/');
    final scope = mode == 'subject' ? 'subject' : 'file';
    final sem = parts.length >= 2 ? parts[0] : '';
    final subj = parts.length >= 3 ? parts[1] : '';

    try {
      final res = await aiService.askSlides(
        courses: courses,
        question: q,
        scope: scope,
        semester: sem,
        subject: subj,
        filePath: docPath,
        currentPage: currentPdfPage,
        knownSubjects: _knownSubjectNames,
        pageNotes: pageNotes,
        history: studyAiMessages.where((m) => m.meta != 'Error').toList(),
      );
      await _applyAiAddedAssignments(res.addedAssignments);
      studyAiMessages.add(AiChatMessage(
        role: 'assistant',
        text: res.answer,
        meta: '${aiService.config.activeModel} · Page $currentPdfPage',
        sources: res.sources,
        visuals: res.visuals,
        addedAssignments: res.addedAssignments,
      ));
    } catch (e) {
      studyAiMessages.add(AiChatMessage(
        role: 'assistant',
        text: 'Error: $e\n\nTip: Check your AI Provider & API Key in Settings.',
        meta: 'Error',
      ));
    } finally {
      studyAiAsking = false;
      notifyListeners();
    }
  }

  void clearStudyAiChat() {
    studyAiMessages.clear();
    notifyListeners();
  }

  void promoteStudyAiToMainAi() {
    if (studyAiMessages.isNotEmpty) {
      aiMessages
        ..clear()
        ..addAll(studyAiMessages);
      notifyListeners();
    }
  }

  void mirrorMainAiToStudyCopilot() {
    if (aiMessages.isNotEmpty) {
      studyAiMessages
        ..clear()
        ..addAll(aiMessages);
      notifyListeners();
    }
  }

  Future<void> saveAiConfig(AiConfigState next) async {
    await aiService.saveConfig(next);
    notifyListeners();
  }

  void clearAiChat() {
    aiMessages.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
