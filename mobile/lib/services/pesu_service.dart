import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/app_models.dart';
import 'pdf_service.dart';
import 'storage_service.dart';

class PesuAuthResponse {
  final bool success;
  final String message;
  final bool requiresOtp;
  final String otpTarget;
  final StudentProfile? profile;

  const PesuAuthResponse({
    required this.success,
    required this.message,
    this.requiresOtp = false,
    this.otpTarget = '',
    this.profile,
  });
}

class SyncProgressInfo {
  final String phase; // downloading, merging, complete, failed
  final double progress;
  final String currentSubject;
  final int processed;
  final int? total;
  final int downloaded;
  final int skipped;
  final int failed;

  const SyncProgressInfo({
    required this.phase,
    required this.progress,
    this.currentSubject = '',
    this.processed = 0,
    this.total,
    this.downloaded = 0,
    this.skipped = 0,
    this.failed = 0,
  });
}

class PesuService {
  static const String pesuHost = 'https://www.pesuacademy.com';
  static const String pesuAcademy = '$pesuHost/Academy';
  static const String adminUrl = '$pesuAcademy/s/studentProfilePESUAdmin';
  static const String mobileLoginUrl = '$pesuHost/MAcademy/mobile/mobilelogin/auth';
  static const String mobileDispatcherUrl = '$pesuHost/MAcademy/mobile/dispatcher';

  static const String _cookieStorageKey = 'pesu_session_cookies';
  static const String _ua =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  final StorageService storage;
  final PdfService pdfService;
  final http.Client _client = http.Client();
  final Map<String, String> _cookies = {};

  String _pendingUsername = '';
  String _pendingPassword = '';

  PesuService(this.storage, this.pdfService);

  void loadSavedCookies() {
    final saved = storage.getJson(_cookieStorageKey);
    if (saved is Map) {
      _cookies.clear();
      saved.forEach((k, v) {
        if (v != null) _cookies[k.toString()] = v.toString();
      });
    }
  }

  Future<void> _saveCookies() async {
    await storage.setJson(_cookieStorageKey, _cookies);
  }

  Future<void> clearSession() async {
    _cookies.clear();
    _pendingUsername = '';
    _pendingPassword = '';
    await storage.remove(_cookieStorageKey);
  }

  bool get hasCookies => _cookies.isNotEmpty;

  String get _cookieHeader =>
      _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  void _captureCookies(http.BaseResponse resp) {
    final rawSetCookie = resp.headers['set-cookie'];
    if (rawSetCookie == null || rawSetCookie.isEmpty) return;
    // Split multiple Set-Cookie headers separated by comma when not inside Expires=Day, DD...
    final parts = rawSetCookie.split(RegExp(r',(?=\s*[A-Za-z0-9_\-\.]+=)'));
    for (final part in parts) {
      final firstSegment = part.split(';').first.trim();
      final eq = firstSegment.indexOf('=');
      if (eq > 0) {
        final name = firstSegment.substring(0, eq).trim();
        final val = firstSegment.substring(eq + 1).trim();
        if (val.isEmpty || val == '""') {
          _cookies.remove(name);
        } else {
          _cookies[name] = val;
        }
      }
    }
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Map<String, String>? formBody,
    bool followRedirects = true,
    bool sendCookies = true,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    var currentMethod = method.toUpperCase();
    var currentUri = uri;
    var currentBody = formBody;

    for (var hop = 0; hop < 8; hop++) {
      final req = http.Request(currentMethod, currentUri)..followRedirects = false;
      req.headers['User-Agent'] = _ua;
      if (headers != null) {
        headers.forEach((k, v) {
          req.headers[k] = v;
        });
      }
      if (sendCookies && _cookies.isNotEmpty) {
        req.headers['Cookie'] = _cookieHeader;
      }
      if (currentBody != null && currentMethod == 'POST') {
        req.bodyFields = currentBody;
      }

      final streamed = await _client.send(req).timeout(timeout);
      final resp = await http.Response.fromStream(streamed);
      if (sendCookies) _captureCookies(resp);

      if (!followRedirects ||
          ![301, 302, 303, 307, 308].contains(resp.statusCode)) {
        return _ResponseWithFinalUri(resp, currentUri);
      }

      final loc = resp.headers['location'];
      if (loc == null || loc.isEmpty) {
        return _ResponseWithFinalUri(resp, currentUri);
      }
      currentUri = currentUri.resolve(loc);
      if ([301, 302, 303].contains(resp.statusCode)) {
        currentMethod = 'GET';
        currentBody = null;
      }
    }
    throw Exception('Too many redirects from PESU Academy');
  }

  static bool _isAuthenticatedResponse(http.Response r) {
    if (r.statusCode != 200) return false;
    final text = r.body;
    final url = (r is _ResponseWithFinalUri ? r.finalUri.toString() : '').toLowerCase();
    if (url.contains('sessionexpired') ||
        text.toLowerCase().contains('sessionexpired') ||
        text.contains('j_spring_security_check') ||
        text.contains('name="j_username"') ||
        text.contains("name='j_username'") ||
        text.contains('id="j_scriptusername"')) {
      return false;
    }
    return true;
  }

  Future<http.Response?> _fetchVerifiedProfilePage() async {
    try {
      final r = await _send(
        'GET',
        Uri.parse('$pesuAcademy/s/studentProfilePESU'),
        headers: {
          'X-Requested-With': 'XMLHttpRequest',
          'Referer': '$pesuAcademy/s/studentProfilePESU',
        },
        followRedirects: false,
        timeout: const Duration(seconds: 12),
      );
      return _isAuthenticatedResponse(r) ? r : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isSessionValid() async {
    if (_cookies.isEmpty) return false;
    return (await _fetchVerifiedProfilePage()) != null;
  }

  Future<PesuAuthResponse> login(String username, String password) async {
    final u = username.trim();
    if (u.isEmpty || password.trim().isEmpty) {
      return const PesuAuthResponse(success: false, message: 'Username and password are required.');
    }

    try {
      _cookies.clear();
      _pendingUsername = '';
      _pendingPassword = '';

      final initRes = await _send(
        'GET',
        Uri.parse('$pesuAcademy/'),
        headers: {'Referer': '$pesuAcademy/'},
        timeout: const Duration(seconds: 15),
      );
      final doc = html_parser.parse(initRes.body);
      final csrf = doc.querySelector('input[name="_csrf"]')?.attributes['value'] ?? '';
      if (csrf.isEmpty) {
        await clearSession();
        return const PesuAuthResponse(
          success: false,
          message: 'Could not retrieve CSRF token from PESU Academy.',
        );
      }

      final loginRes = await _send(
        'POST',
        Uri.parse('$pesuAcademy/j_spring_security_check'),
        headers: {
          'Referer': '$pesuAcademy/',
          'Origin': pesuHost,
        },
        formBody: {
          'j_username': u,
          'j_password': password,
          '_csrf': csrf,
        },
        timeout: const Duration(seconds: 18),
      );

      final otpMatch = RegExp(r'''openPostPasswordOtpModal\(\s*['"]([^'"]*)['"]\s*\)''').firstMatch(loginRes.body);
      if (otpMatch != null || loginRes.body.contains('openPostPasswordOtpModal(')) {
        final target = otpMatch?.group(1)?.trim() ?? '';
        _pendingUsername = u;
        _pendingPassword = password;
        return PesuAuthResponse(
          success: false,
          requiresOtp: true,
          otpTarget: target,
          message: target.isNotEmpty
              ? 'Password verified. Enter the OTP sent to $target.'
              : 'Password verified. Enter the OTP sent to your registered email/mobile.',
        );
      }

      final errMatch = RegExp(r'''showError\(\s*['"]([^'"]+)['"]\s*\)''').firstMatch(loginRes.body);
      if (errMatch != null) {
        await clearSession();
        return PesuAuthResponse(success: false, message: errMatch.group(1)!);
      }

      final finalUrl = (loginRes is _ResponseWithFinalUri ? loginRes.finalUri.toString() : '').toLowerCase();
      if (loginRes.body.contains('Invalid Username/Password') ||
          loginRes.body.contains('j_spring_security_check') ||
          loginRes.body.contains('name="j_username"') ||
          finalUrl.contains('sessionexpired') ||
          finalUrl.contains('login')) {
        await clearSession();
        return const PesuAuthResponse(success: false, message: 'Invalid PESU username or password.');
      }

      final profileRes = await _fetchVerifiedProfilePage();
      if (profileRes == null) {
        await clearSession();
        return const PesuAuthResponse(
          success: false,
          message: 'PESU Academy login could not be verified. Check your credentials.',
        );
      }

      return _finalizeAuth(u, password, profileRes.body);
    } catch (e) {
      await clearSession();
      return PesuAuthResponse(success: false, message: 'Login error: $e');
    }
  }

  Future<PesuAuthResponse> verifyOtp(String otp) async {
    final clean = otp.trim();
    if (clean.isEmpty) {
      return const PesuAuthResponse(success: false, requiresOtp: true, message: 'Please enter the OTP.');
    }
    if (_cookies.isEmpty) {
      return const PesuAuthResponse(success: false, message: 'Login session expired. Please log in again.');
    }
    try {
      final uri = Uri.parse('$pesuAcademy/authUser/verifyPostLoginOtp').replace(queryParameters: {'otp': clean});
      final res = await _send(
        'GET',
        uri,
        headers: {
          'Referer': '$pesuAcademy/',
          'X-Requested-With': 'XMLHttpRequest',
        },
      );
      final data = jsonDecode(res.body);
      if (data is! Map || data['status'] != 'success') {
        final msg = (data is Map ? (data['otpMessage'] ?? data['message']) : null)?.toString() ?? 'Invalid OTP.';
        return PesuAuthResponse(success: false, requiresOtp: true, message: msg);
      }
      final redir = data['redirectUrl']?.toString() ?? '';
      if (redir.isNotEmpty) {
        final target = redir.startsWith('http') ? redir : '$pesuHost$redir';
        try {
          await _send('GET', Uri.parse(target));
        } catch (_) {}
      }
      final profileRes = await _fetchVerifiedProfilePage();
      if (profileRes == null) {
        await clearSession();
        return const PesuAuthResponse(
          success: false,
          message: 'OTP verified, but PESU session could not be confirmed. Please log in again.',
        );
      }
      return _finalizeAuth(_pendingUsername, _pendingPassword, profileRes.body);
    } catch (e) {
      return PesuAuthResponse(success: false, requiresOtp: true, message: 'OTP verification failed: $e');
    }
  }

  Future<String> resendOtp() async {
    if (_cookies.isEmpty) return 'Session expired. Please log in again.';
    try {
      final res = await _send(
        'GET',
        Uri.parse('$pesuAcademy/authUser/resendPostLoginOtp'),
        headers: {'Referer': '$pesuAcademy/', 'X-Requested-With': 'XMLHttpRequest'},
      );
      final data = jsonDecode(res.body);
      if (data is Map && data['status'] == 'success') {
        return 'OTP resent to ${data['maskedTarget'] ?? 'your registered contact'}.';
      }
      return (data is Map ? data['message']?.toString() : null) ?? 'Could not resend OTP.';
    } catch (e) {
      return 'Failed to resend OTP: $e';
    }
  }

  Future<PesuAuthResponse> _finalizeAuth(String username, String password, String profileHtml) async {
    await _saveCookies();
    StudentProfile? profile;
    if (password.isNotEmpty && username.isNotEmpty) {
      profile = await _fetchProfileMobile(username, password);
    }
    profile ??= _parseProfileFromWeb(profileHtml, username);
    _pendingUsername = '';
    _pendingPassword = '';
    return PesuAuthResponse(
      success: true,
      message: 'Successfully connected to PESU Academy.',
      profile: profile,
    );
  }

  Future<StudentProfile?> _fetchProfileMobile(String username, String password) async {
    try {
      final loginRes = await _client.post(
        Uri.parse(mobileLoginUrl),
        headers: {'User-Agent': 'Mozilla/5.0', 'X-Client-Type': 'MOBILE'},
        body: {
          'j_username': username,
          'j_password': password,
          'j_appId': 'YES',
          'instId': '1,6,7,14',
        },
      ).timeout(const Duration(seconds: 10));
      if (loginRes.statusCode != 200) return null;
      final data = jsonDecode(loginRes.body);
      if (data is! Map || data['status'] != true) return null;
      final token = (data['access_token'] ?? data['token'])?.toString() ?? '';
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0',
        'X-Client-Type': 'MOBILE',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };
      final profRes = await _client.post(
        Uri.parse(mobileDispatcherUrl),
        headers: headers,
        body: {'action': '27', 'mode': '1', 'menuId': '11172'},
      ).timeout(const Duration(seconds: 10));
      if (profRes.statusCode != 200) return null;
      final pdata = jsonDecode(profRes.body);
      final student = (pdata['studentProfile'] ?? pdata['data'] ?? {}) as Map;
      final info = (student['studentInfo'] ?? student) as Map;
      final name = student['name']?.toString() ??
          '${info['firstName'] ?? ''} ${info['lastName'] ?? ''}'.trim();
      final campusCode = student['campus'] ?? info['campus'];
      return StudentProfile(
        name: name.isNotEmpty ? name : username,
        srn: (info['srn'] ?? student['srn'] ?? username).toString(),
        prn: (info['prn'] ?? student['prn'] ?? '').toString(),
        branch: (info['branch'] ?? student['branch'] ?? '').toString(),
        semester: (info['className'] ?? student['semester'] ?? '').toString(),
        section: (info['sectionName'] ?? student['section'] ?? '').toString(),
        campus: campusCode == 1
            ? 'PES University (Ring Road)'
            : 'PES University (Electronic City)',
        email: (info['email'] ?? student['email'] ?? '').toString(),
        authProvider: 'pesu_direct',
      );
    } catch (_) {
      return null;
    }
  }

  StudentProfile _parseProfileFromWeb(String html, String fallbackUsername) {
    final doc = html_parser.parse(html);
    final name = doc.querySelector('#studentName')?.text.trim() ??
        doc.querySelector('.user-profile-name')?.text.trim() ??
        fallbackUsername;
    final rawSrn = doc.querySelector('#studentSRN')?.text.trim() ?? fallbackUsername;
    final srn = rawSrn.replaceFirst(RegExp(r'^(?:SRN\s*:\s*|Roll\s*:\s*)', caseSensitive: false), '').trim();
    final prn = RegExp(r'\b(PES\d{8,14})\b').firstMatch(html)?.group(1) ?? '';
    final campus = srn.toUpperCase().contains('PES2')
        ? 'PES University (Electronic City)'
        : 'PES University (Ring Road)';
    return StudentProfile(
      name: name.isNotEmpty ? name : fallbackUsername,
      srn: srn.isNotEmpty ? srn : fallbackUsername,
      prn: prn,
      campus: campus,
      authProvider: 'pesu_web',
    );
  }

  Map<String, String> get _ajaxHeaders => {
        'X-Requested-With': 'XMLHttpRequest',
        'Referer': '$pesuAcademy/s/studentProfilePESU',
      };

  void _ensureAuthed(http.Response r) {
    if (r.statusCode == 401 || r.statusCode == 403 || !_isAuthenticatedResponse(r)) {
      throw StateError('PESU Academy session expired. Please sign in again.');
    }
  }

  Future<String> _getCsrf() async {
    final r = await _send('GET', Uri.parse('$pesuAcademy/s/studentProfilePESU'), headers: _ajaxHeaders);
    _ensureAuthed(r);
    final doc = html_parser.parse(r.body);
    return doc.querySelector('meta[name="csrf-token"]')?.attributes['content'] ??
        doc.querySelector('input[name="_csrf"]')?.attributes['value'] ??
        '';
  }

  Future<Map<String, String>> getSemesters() async {
    final nowMs = DateTime.now().millisecondsSinceEpoch.toString();
    try {
      final warmUri = Uri.parse(adminUrl).replace(queryParameters: {
        'menuId': '653',
        'url': 'studentProfilePESUAdmin',
        'controllerMode': '6403',
        'actionType': '5',
        'id': '0',
        'selectedData': '0',
        '_': nowMs,
      });
      final w = await _send('GET', warmUri, headers: _ajaxHeaders);
      _ensureAuthed(w);
    } catch (e) {
      if (e is StateError) rethrow;
    }

    final uri = Uri.parse('$pesuAcademy/s/studentProfile/getStudentSemestersPESU')
        .replace(queryParameters: {'_': nowMs});
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);

    var htmlStr = r.body;
    try {
      final decoded = jsonDecode(r.body);
      if (decoded is String) htmlStr = decoded;
    } catch (_) {}

    final doc = html_parser.parse(htmlStr);
    final out = <String, String>{};
    for (final opt in doc.querySelectorAll('option')) {
      final val = opt.attributes['value']?.trim() ?? '';
      final txt = opt.text.trim();
      if (val.isNotEmpty && txt.isNotEmpty) {
        out[txt] = val;
      }
    }
    return out;
  }

  Future<List<AttendanceRecord>> syncAttendance(String semesterId, {String semesterName = ''}) async {
    final uri = Uri.parse(adminUrl).replace(queryParameters: {
      'menuId': '660',
      'controllerMode': '6407',
      'actionType': '8',
      'batchClassId': semesterId,
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);

    final doc = html_parser.parse(r.body);
    final table = doc.querySelector('table.box-shadow') ?? doc.querySelector('#studentAttendanceSemester');
    if (table == null || table.text.contains('Data Not Available')) return [];

    final rows = table.querySelector('tbody')?.querySelectorAll('tr') ?? table.querySelectorAll('tr');
    final out = <AttendanceRecord>[];
    for (final row in rows) {
      final tds = row.querySelectorAll('td');
      if (tds.length < 3) continue;
      final code = tds[0].text.trim();
      final title = tds[1].text.trim();
      final counts = tds[2].text.trim();
      if (!counts.contains('/')) continue;
      final parts = counts.split('/');
      final att = int.tryParse(parts[0].replaceAll(RegExp(r'[^\d]'), ''));
      final cond = int.tryParse(parts[1].replaceAll(RegExp(r'[^\d]'), ''));
      if (att == null || cond == null) continue;
      out.add(AttendanceRecord(
        subjectCode: code,
        subjectName: title,
        semester: semesterName,
        attended: att,
        conducted: cond,
        source: 'scraped',
      ));
    }
    return out;
  }

  static String _cleanTitleCase(String name) {
    if (name.length > 3 && name == name.toUpperCase()) {
      const minor = {'and', 'for', 'in', 'of', 'to', 'the', 'its', 'with'};
      const acro = {'ai', 'i', 'ii', 'iii', 'iv', 'ml', 'os', 'dsa', 'c', 'ip'};
      return name.split(RegExp(r'\s+')).map((w) {
        final l = w.toLowerCase();
        if (acro.contains(l)) return l.toUpperCase();
        if (minor.contains(l)) return l;
        return w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}';
      }).join(' ');
    }
    return name;
  }

  static String _cleanTime(String s) =>
      s.trim().replaceFirst(RegExp(r'^(\d{1,2}:\d{2}):\d{2}(\s*[AP]M)?$', caseSensitive: false), r'$1$2');

  Future<List<TimetableEntry>> syncTimetable() async {
    final uri = Uri.parse(adminUrl).replace(queryParameters: {
      'menuId': '669',
      'controllerMode': '6415',
      'actionType': '5',
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);
    if (r.statusCode != 200) return [];

    final html = r.body;
    final entries = <TimetableEntry>[];

    final slotsMatch = RegExp(r'var\s+timeTableTemplateDetailsJson\s*=\s*(.*?);', dotAll: true).firstMatch(html);
    final schedMatch = RegExp(r'var\s+timeTableJson\s*=\s*(.*?);', dotAll: true).firstMatch(html);

    if (slotsMatch != null && schedMatch != null) {
      try {
        final slotsData = jsonDecode(slotsMatch.group(1)!) as List;
        final schedData = jsonDecode(schedMatch.group(1)!) as Map<String, dynamic>;
        final slotTimes = <int, ({String st, String et})>{};
        for (final s in slotsData) {
          if (s is Map && s['orderedBy'] != null) {
            final ord = (s['orderedBy'] as num).toInt();
            slotTimes[ord] = (
              st: (s['startTime'] ?? '').toString(),
              et: (s['endTime'] ?? '').toString(),
            );
          }
        }

        schedData.forEach((key, valList) {
          if (!key.startsWith('ttDivText_') || valList is! List || valList.isEmpty) return;
          final parts = key.split('_');
          if (parts.length < 3) return;
          final dayIdx = (int.tryParse(parts[1]) ?? 0) - 1;
          final slotIdx = int.tryParse(parts[2]);
          if (slotIdx == null || dayIdx < 0 || dayIdx > 6) return;

          var rawText = valList.first.toString().replaceFirst(RegExp(r'^(?:ttSubject)?[_&]+'), '').trim();
          final lines = rawText.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
          if (lines.isEmpty) return;

          var fullTitle = lines.first.replaceFirst(RegExp(r'^(?:ttSubject)?[_&]+'), '').trim();
          var code = '';
          var name = fullTitle;
          final m = RegExp(r'^([A-Z0-9]{5,12})\s*[-–—:]\s*(.+)$', caseSensitive: false).firstMatch(fullTitle);
          if (m != null) {
            code = m.group(1)!.trim();
            name = m.group(2)!.trim();
          } else if (fullTitle.contains(' - ')) {
            final idx = fullTitle.indexOf(' - ');
            if (idx <= 12) {
              code = fullTitle.substring(0, idx).trim();
              name = fullTitle.substring(idx + 3).trim();
            }
          }
          name = _cleanTitleCase(name);

          var room = '';
          for (final l in lines.skip(1)) {
            final low = l.toLowerCase();
            if (low.contains('room') || low.contains('hall') || low.contains('lab')) {
              room = l;
              break;
            }
          }

          final times = slotTimes[slotIdx];
          final st = times != null ? _cleanTime(times.st) : '';
          final et = times != null ? _cleanTime(times.et) : '';
          final isLab = fullTitle.toLowerCase().contains('lab') ||
              fullTitle.toLowerCase().contains('practical') ||
              room.toLowerCase().contains('lab');

          entries.add(TimetableEntry(
            id: 'tt_${dayIdx}_$slotIdx',
            dayOfWeek: dayIdx,
            periodNumber: slotIdx,
            subjectCode: code,
            subjectName: name,
            startTime: st,
            endTime: et,
            room: room,
            isLab: isLab,
          ));
        });
        if (entries.isNotEmpty) return entries;
      } catch (_) {}
    }

    // Fallback HTML table parsing
    final doc = html_parser.parse(html);
    final table = doc.querySelector('table.table-bordered') ?? doc.querySelector('table');
    if (table != null) {
      const dayMap = {'mon': 0, 'tue': 1, 'wed': 2, 'thu': 3, 'fri': 4, 'sat': 5, 'sun': 6};
      for (final row in table.querySelectorAll('tr')) {
        final cells = row.querySelectorAll('td, th');
        if (cells.isEmpty) continue;
        final key = cells.first.text.trim().toLowerCase();
        if (key.length >= 3 && dayMap.containsKey(key.substring(0, 3))) {
          final dayIdx = dayMap[key.substring(0, 3)]!;
          for (var i = 1; i < cells.length; i++) {
            final txt = cells[i].text.trim();
            if (txt.isNotEmpty && txt != '-') {
              entries.add(TimetableEntry(
                id: 'tt_${dayIdx}_$i',
                dayOfWeek: dayIdx,
                periodNumber: i,
                subjectName: txt,
                isLab: txt.toLowerCase().contains('lab') || txt.toLowerCase().contains('practical'),
              ));
            }
          }
        }
      }
    }
    return entries;
  }

  Future<List<IsaCourseMark>> syncIsaMarks({String? semesterId, String semesterName = ''}) async {
    final detailed = await syncIsaMarksDetailed(semesterId: semesterId, semesterName: semesterName);
    return detailed.map((e) => e.mark).toList();
  }

  Future<List<({IsaCourseMark mark, bool hasIsa1, bool hasIsa2, bool hasAsg, bool hasLab})>> syncIsaMarksDetailed({
    String? semesterId,
    String semesterName = '',
  }) async {
    final csrf = await _getCsrf();
    final headers = <String, String>{
      ..._ajaxHeaders,
      if (csrf.isNotEmpty) 'X-CSRF-TOKEN': csrf,
    };

    final semMap = <String, String>{};
    try {
      final rSem = await _send(
        'GET',
        Uri.parse('$pesuAcademy/s/studentProfile/getEsaAndIsaResultSemBySRN'),
        headers: headers,
      );
      _ensureAuthed(rSem);
      if (rSem.statusCode == 200) {
        for (final opt in html_parser.parse(rSem.body).querySelectorAll('option')) {
          final val = opt.attributes['value']?.trim() ?? '';
          final txt = opt.text.trim();
          if (val.isNotEmpty && txt.isNotEmpty) semMap[txt] = val;
        }
      }
    } catch (e) {
      if (e is StateError) rethrow;
    }

    var semIdToUse = semesterId;
    var targetSem = semesterName;
    if (semMap.isNotEmpty) {
      if (targetSem.isNotEmpty && semMap.containsKey(targetSem)) {
        semIdToUse = semMap[targetSem];
      } else if (targetSem.isEmpty && semIdToUse != null) {
        semMap.forEach((k, v) {
          if (v == semIdToUse) targetSem = k;
        });
      }
      if (semIdToUse == null || semIdToUse.isEmpty) {
        targetSem = semMap.keys.first;
        semIdToUse = semMap.values.first;
      }
    }
    if (targetSem.isEmpty) targetSem = 'Sem-3';

    final out = <({IsaCourseMark mark, bool hasIsa1, bool hasIsa2, bool hasAsg, bool hasLab})>[];
    if (semIdToUse != null && semIdToUse.isNotEmpty) {
      final resp = await _send(
        'POST',
        Uri.parse(adminUrl),
        headers: headers,
        formBody: {
          'menuId': '652',
          'controllerMode': '6402',
          'actionType': '8',
          'semid': semIdToUse,
          if (csrf.isNotEmpty) '_csrf': csrf,
        },
      );
      _ensureAuthed(resp);
      if (resp.statusCode == 200 && resp.body.contains('dashboard-info-bar')) {
        final doc = html_parser.parse(resp.body);
        for (final sec in doc.querySelectorAll('div.clearfix')) {
          final head = sec.querySelector('div.header-info');
          final bar = sec.querySelector('div.dashboard-info-bar');
          if (head == null || bar == null) continue;

          final code = (head.querySelector('span.lbl-title-light')?.text ?? '')
              .replaceAll('-', '')
              .trim();
          final fullHead = head.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          var name = fullHead.replaceAll(code, '').replaceAll('-', '').trim();
          var cr = IsaCourseMark.inferCreditsFromCode(code, fallback: 4.0);
          final crMatch = RegExp(r'Credits?\s*:\s*(\d+(?:\.\d+)?)', caseSensitive: false).firstMatch(fullHead);
          if (crMatch != null) cr = double.tryParse(crMatch.group(1)!) ?? cr;
          name = name.replaceAll(RegExp(r'Credits?\s*:\s*\d+(?:\s*/\s*\d+)?', caseSensitive: false), '').trim();
          name = _cleanTitleCase(name);

          final isCie = IsaCourseMark.inferIsCie(name, code, null);
          final defaultMax = isCie ? 45.0 : 40.0;
          double? isa1, isa2, asg, lab;
          var isa1Max = defaultMax, isa2Max = defaultMax, asgMax = 10.0, labMax = 20.0;
          var hasIsa2 = false;

          for (final d in bar.children) {
            final lblEl = d.querySelector('h6');
            if (lblEl == null) continue;
            final lbl = lblEl.text.trim().toUpperCase();
            final dTxt = d.text.replaceFirst(lblEl.text, '').trim();
            final m = RegExp(r'([\d.]+)(?:\s*/\s*([\d.]+))?').firstMatch(dTxt);
            final score = m != null ? double.tryParse(m.group(1)!) : null;
            final maxS = (m != null && m.group(2) != null) ? double.tryParse(m.group(2)!) : null;

            if (lbl.contains('ISA 1') || lbl.contains('ISA-1')) {
              isa1 = score;
              if (maxS != null) isa1Max = maxS;
            } else if (lbl.contains('ISA 2') || lbl.contains('ISA-2')) {
              hasIsa2 = true;
              isa2 = score;
              if (maxS != null) isa2Max = maxS;
            } else if (lbl.contains('ASSIGNMENT') || lbl.contains('QUIZ') || lbl.contains('AWA')) {
              asg = score;
              if (maxS != null) asgMax = maxS;
            } else if (lbl.contains('MATLAB') || lbl.contains('LAB') || lbl.contains('PROJECT')) {
              lab = score;
              if (maxS != null) labMax = maxS;
            }
          }
          if (!hasIsa2) isa2Max = isa1Max;

          final isFive = (cr - 5.0).abs() < 0.01;
          if (code.isNotEmpty) {
            out.add((
              mark: IsaCourseMark(
                subjectCode: code,
                subjectName: name.isNotEmpty ? name : code,
                semester: targetSem,
                credits: cr,
                isa1Score: isa1 ?? 30.0,
                isa1Max: isa1Max,
                isa2Score: isa2 ?? (isa1 ?? 30.0),
                isa2Max: isa2Max,
                assignmentScore: isFive ? (asg ?? 9.0) : (asg ?? lab ?? 9.0),
                assignmentMax: asgMax,
                labScore: lab ?? 16.0,
                labMax: labMax,
                expectedEsa: isCie ? 40.0 : 80.0,
                isCie: isCie,
              ),
              hasIsa1: isa1 != null,
              hasIsa2: isa2 != null,
              hasAsg: isFive ? asg != null : (asg != null || lab != null),
              hasLab: lab != null,
            ));
          }
        }
      }
    }
    return out;
  }

  // --- Materials Downloader ---
  static String _cleanFsName(String text, {int limit = 80}) {
    final cleaned = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '-')
        .replaceAll(RegExp(r'^[\s.]+|[\s.]+$'), '');
    if (cleaned.isEmpty) return 'untitled';
    return cleaned.length > limit ? cleaned.substring(0, limit) : cleaned;
  }

  Future<Map<String, dynamic>> syncMaterials({
    String? selectedSemester,
    String? selectedSubjectId,
    required void Function(SyncProgressInfo) onProgress,
    required bool Function() isCancelled,
  }) async {
    final csrf = await _getCsrf();
    final availableSems = await getSemesters();
    if (availableSems.isEmpty) {
      throw StateError('No semesters found in PESU Academy account.');
    }

    final Map<String, String> sems;
    if (selectedSemester != null && selectedSemester.isNotEmpty) {
      if (!availableSems.containsKey(selectedSemester)) {
        throw ArgumentError('Semester "$selectedSemester" not found in PESU account.');
      }
      sems = {selectedSemester: availableSems[selectedSemester]!};
    } else {
      sems = availableSems;
    }

    final metadata = await storage.readCoursesJson();
    final planned = <String, List<Map<String, String>>>{};
    for (final entry in sems.entries) {
      var subs = await _getSubjects(entry.value, csrf);
      if (selectedSubjectId != null && selectedSubjectId.isNotEmpty) {
        subs = subs.where((s) => s['id'] == selectedSubjectId).toList();
      }
      planned[entry.key] = subs;
    }

    final totalSubjects = planned.values.fold<int>(0, (acc, list) => acc + list.length);
    var completedSubjects = 0;
    var saved = 0;
    var skipped = 0;
    var failed = 0;

    onProgress(SyncProgressInfo(
      phase: 'downloading',
      progress: 0,
      total: totalSubjects,
    ));

    final callRegex = RegExp(
      r"handleclasscoursecontentunit\(\s*'([^']+)'\s*,\s*'(\d+)'\s*,\s*'(\d+)'\s*,\s*'(\d+)'\s*,\s*(\d+)",
    );
    final unitRegex = RegExp(r"handleclassUnit\('(\d+)'\)");
    final slideIdRegex = RegExp(r"downloadcoursedoc\('([^']+)'\)");
    final iframeRegex = RegExp(r"loadIframe\('([^'#]+)");

    for (final semEntry in sems.entries) {
      if (isCancelled()) break;
      final semName = semEntry.key;
      final semMap = (metadata[semName] as Map<String, dynamic>?) ?? <String, dynamic>{};
      metadata[semName] = semMap;

      for (final sub in planned[semName] ?? <Map<String, String>>[]) {
        if (isCancelled()) break;
        final subjName = '${sub['code']} - ${sub['title']}';
        final subjDir = _cleanFsName(subjName, limit: 70);

        onProgress(SyncProgressInfo(
          phase: 'downloading',
          progress: totalSubjects > 0 ? (completedSubjects / totalSubjects) * 90 : 0,
          currentSubject: subjName,
          processed: completedSubjects,
          total: totalSubjects,
          downloaded: saved,
          skipped: skipped,
          failed: failed,
        ));

        final units = await _getUnits(sub['id']!, unitRegex);
        final subjObj = <String, dynamic>{
          'id': sub['id'],
          'code': sub['code'],
          'title': sub['title'],
          'units': <String, dynamic>{},
        };
        semMap[subjName] = subjObj;
        final unitsMap = subjObj['units'] as Map<String, dynamic>;

        for (final unit in units) {
          if (isCancelled()) break;
          final unitTitle = unit['title']!;
          final unitDirName = _cleanFsName(unitTitle, limit: 60);
          final folder = Directory(p.join(storage.slidesDir.path, semName, subjDir, unitDirName));
          await folder.create(recursive: true);
          final unitClasses = <Map<String, dynamic>>[];
          unitsMap[unitTitle] = unitClasses;

          final classes = await _getClasses(sub['id']!, unit['id']!, callRegex);
          for (final c in classes) {
            if (isCancelled()) break;
            if ((c['slides'] as int? ?? 0) <= 0) continue;

            try {
              final slidesHtml = await _getSlidesHtml(c);
              final items = <(String, String)>[
                ...slideIdRegex.allMatches(slidesHtml).map((m) => ('link', m.group(1)!)),
                ...iframeRegex.allMatches(slidesHtml).map((m) => ('eye', m.group(1)!)),
              ];
              final classFiles = <Map<String, dynamic>>[];
              final classNo = int.tryParse(c['class_no'].toString()) ?? 1;

              for (var n = 1; n <= items.length; n++) {
                if (isCancelled()) break;
                final (kind, ref) = items[n - 1];
                var stem = '${classNo.toString().padLeft(2, '0')} - ${_cleanFsName(c['title'].toString())}';
                if (items.length > 1) stem = '$stem ($n)';

                final dl = kind == 'link'
                    ? await _downloadLinkSlide(ref, folder, stem)
                    : await _downloadEyeSlide(ref, folder, stem);

                if (dl.status == 'saved') {
                  saved++;
                } else if (dl.status.startsWith('skipped')) {
                  skipped++;
                } else {
                  failed++;
                }

                if (dl.filename != null && dl.filePath != null) {
                  final rel = p.relative(dl.filePath!, from: storage.slidesDir.path).replaceAll('\\', '/');
                  final ext = p.extension(dl.filename!).replaceFirst('.', '').toLowerCase();
                  classFiles.add({
                    'name': dl.filename,
                    'path': rel,
                    'type': ext.isEmpty ? 'unknown' : ext,
                  });
                }
              }

              if (classFiles.isNotEmpty) {
                unitClasses.add({
                  'class_no': classNo,
                  'title': c['title'],
                  'files': classFiles,
                });
              }
            } catch (_) {}
          }

          // Auto-merge PDFs in this unit folder
          try {
            final merged = await pdfService.mergeUnitFolder(folder);
            if (merged != null && await merged.exists()) {
              final rel = p.relative(merged.path, from: storage.slidesDir.path).replaceAll('\\', '/');
              unitClasses.insert(0, {
                'class_no': 0,
                'title': '📚 All Lectures Combined ($unitTitle)',
                'files': [
                  {
                    'name': p.basename(merged.path),
                    'path': rel,
                    'type': 'pdf',
                  }
                ],
              });
            }
          } catch (_) {}
        }

        await storage.writeCoursesJson(metadata);
        completedSubjects++;
      }
    }

    await storage.writeCoursesJson(metadata);
    onProgress(SyncProgressInfo(
      phase: 'complete',
      progress: 100,
      processed: completedSubjects,
      total: totalSubjects,
      downloaded: saved,
      skipped: skipped,
      failed: failed,
    ));
    return metadata;
  }

  Future<List<Map<String, String>>> _getSubjects(String semId, String csrf) async {
    final r = await _send(
      'POST',
      Uri.parse(adminUrl),
      headers: {..._ajaxHeaders, if (csrf.isNotEmpty) 'X-CSRF-TOKEN': csrf},
      formBody: {
        'controllerMode': '6403',
        'actionType': '38',
        'id': semId,
        'menuId': '653',
      },
    );
    _ensureAuthed(r);
    final doc = html_parser.parse(r.body);
    final out = <Map<String, String>>[];
    for (final row in doc.querySelectorAll('tr[id^="rowWiseCourseContent_"]')) {
      final tds = row.querySelectorAll('td');
      if (tds.length >= 2) {
        out.add({
          'id': row.attributes['id']!.split('_')[1],
          'code': tds[0].text.trim(),
          'title': tds[1].text.trim(),
        });
      }
    }
    return out;
  }

  Future<List<Map<String, String>>> _getUnits(String courseId, RegExp unitRegex) async {
    final uri = Uri.parse(adminUrl).replace(queryParameters: {
      'controllerMode': '6403',
      'actionType': '42',
      'id': courseId,
      'menuId': '653',
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);
    final doc = html_parser.parse(r.body);
    final out = <Map<String, String>>[];
    for (final a in doc.querySelectorAll('a[onclick]')) {
      final m = unitRegex.firstMatch(a.attributes['onclick'] ?? '');
      if (m != null) {
        out.add({
          'id': m.group(1)!,
          'title': a.text.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(' '),
        });
      }
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> _getClasses(
    String courseId,
    String unitId,
    RegExp callRegex,
  ) async {
    final uri = Uri.parse(adminUrl).replace(queryParameters: {
      'controllerMode': '6403',
      'actionType': '43',
      'coursecontentid': unitId,
      'menuId': '653',
      'selectedData': courseId,
      'subType': '3',
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);
    final doc = html_parser.parse(r.body);
    final map = <String, Map<String, dynamic>>{};
    for (final td in doc.querySelectorAll('td[onclick]')) {
      final m = callRegex.firstMatch(td.attributes['onclick'] ?? '');
      if (m == null) continue;
      final uuid = m.group(1)!;
      final c = map.putIfAbsent(
        uuid,
        () => {
          'uuid': uuid,
          'course_id': m.group(2)!,
          'unit_id': m.group(3)!,
          'class_no': m.group(4)!,
          'title': '',
          'slides': 0,
        },
      );
      final titleEl = td.querySelector('span.short-title');
      if (titleEl != null) c['title'] = titleEl.text.trim();
      if (m.group(5) == '2' && td.querySelector('a') != null) {
        final numMatch = RegExp(r'\d+').firstMatch(td.text);
        c['slides'] = numMatch != null ? (int.tryParse(numMatch.group(0)!) ?? 0) : 0;
      }
    }
    return map.values.toList();
  }

  Future<String> _getSlidesHtml(Map<String, dynamic> c) async {
    final uri = Uri.parse(adminUrl).replace(queryParameters: {
      'controllerMode': '6403',
      'actionType': '60',
      'selectedData': c['course_id'].toString(),
      'id': '2',
      'unitid': c['uuid'].toString(),
      'coursecontentid': c['unit_id'].toString(),
      'classno': c['class_no'].toString(),
      'menuId': '653',
      'subType': '3',
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final r = await _send('GET', uri, headers: _ajaxHeaders);
    _ensureAuthed(r);
    return r.body;
  }

  Future<({String status, String? filename, String? filePath})> _downloadLinkSlide(
    String slideId,
    Directory folder,
    String stem,
  ) async {
    final r = await _send(
      'GET',
      Uri.parse('$pesuAcademy/s/referenceMeterials/downloadcoursedoc/$slideId'),
      headers: _ajaxHeaders,
      followRedirects: false,
    );
    final loc = r.headers['location'];
    if (loc != null && loc.isNotEmpty) {
      return _saveFromLink(Uri.parse(pesuHost).resolve(loc), folder, stem);
    }
    final ctype = (r.headers['content-type'] ?? '').toLowerCase();
    if (r.statusCode == 200 && !ctype.contains('text/html')) {
      final ext = _extFromHeaders(r.headers);
      final filename = '$stem$ext';
      final dest = File(p.join(folder.path, filename));
      if (await dest.exists()) {
        return (status: 'skipped', filename: filename, filePath: dest.path);
      }
      await dest.writeAsBytes(r.bodyBytes);
      return (status: 'saved', filename: filename, filePath: dest.path);
    }
    return (status: 'no link (${r.statusCode})', filename: null, filePath: null);
  }

  Future<({String status, String? filename, String? filePath})> _downloadEyeSlide(
    String path,
    Directory folder,
    String stem,
  ) async {
    for (final candidate in [path, path.replaceAll('/Academy/a/', '/Academy/s/')]) {
      try {
        final r = await _send(
          'GET',
          Uri.parse(pesuHost).resolve(candidate),
          headers: _ajaxHeaders,
          followRedirects: false,
        );
        final loc = r.headers['location'];
        if (loc != null && loc.isNotEmpty) {
          return _saveFromLink(Uri.parse(pesuHost).resolve(loc), folder, stem);
        }
        final ctype = (r.headers['content-type'] ?? '').toLowerCase();
        if (r.statusCode == 200 && !ctype.contains('text/html')) {
          final ext = _extFromHeaders(r.headers);
          final filename = '$stem$ext';
          final dest = File(p.join(folder.path, filename));
          if (await dest.exists()) {
            return (status: 'skipped', filename: filename, filePath: dest.path);
          }
          await dest.writeAsBytes(r.bodyBytes);
          return (status: 'saved', filename: filename, filePath: dest.path);
        }
      } catch (_) {}
    }
    return (status: 'failed (eye)', filename: null, filePath: null);
  }

  Future<({String status, String? filename, String? filePath})> _saveFromLink(
    Uri uri,
    Directory folder,
    String stem,
  ) async {
    final disp = Uri.decodeComponent(uri.queryParameters['response-content-disposition'] ?? '');
    final m = RegExp(r'''filename\*?=(?:UTF-8'')?"?([^";]+)"?''', caseSensitive: false).firstMatch(disp);
    var ext = m != null ? p.extension(m.group(1)!.trim()) : p.extension(uri.path);
    if (ext.isEmpty) ext = '.pdf';
    final filename = '$stem$ext';
    final target = File(p.join(folder.path, filename));
    if (await target.exists()) {
      return (status: 'skipped', filename: filename, filePath: target.path);
    }
    final pdfAlt = File(p.join(folder.path, '$stem.pdf'));
    if (ext.toLowerCase().startsWith('.ppt') && await pdfAlt.exists()) {
      return (status: 'skipped', filename: p.basename(pdfAlt.path), filePath: pdfAlt.path);
    }

    final sameHost = uri.host.toLowerCase() == Uri.parse(pesuHost).host.toLowerCase();
    final r = await _send('GET', uri, sendCookies: sameHost, timeout: const Duration(seconds: 45));
    if (r.statusCode >= 400) {
      return (status: 'failed (${r.statusCode})', filename: null, filePath: null);
    }
    await target.writeAsBytes(r.bodyBytes);
    return (status: 'saved', filename: filename, filePath: target.path);
  }

  static String _extFromHeaders(Map<String, String> headers) {
    final disp = headers['content-disposition'] ?? '';
    final m = RegExp(r'''filename\*?=(?:UTF-8'')?"?([^";]+)"?''', caseSensitive: false).firstMatch(disp);
    if (m != null) {
      final ext = p.extension(Uri.decodeComponent(m.group(1)!.trim()));
      if (ext.isNotEmpty) return ext;
    }
    final ctype = (headers['content-type'] ?? '').toLowerCase();
    if (ctype.contains('pdf')) return '.pdf';
    if (ctype.contains('presentationml')) return '.pptx';
    if (ctype.contains('powerpoint')) return '.ppt';
    return '.bin';
  }

  // --- Companion Mac Server Two-Way Wi-Fi Sync ---
  Future<String?> discoverMacServerOnWifi({Duration timeout = const Duration(seconds: 2)}) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      final completer = Completer<String?>();
      final timer = Timer(timeout, () {
        if (!completer.isCompleted) completer.complete(null);
      });
      sock.listen((evt) {
        if (evt == RawSocketEvent.read) {
          final dg = sock?.receive();
          if (dg != null) {
            try {
              final decoded = jsonDecode(utf8.decode(dg.data));
              if (decoded is Map && decoded['app'] == 'betterpesu') {
                final u = (decoded['url'] ?? '').toString().trim();
                if (u.isNotEmpty && !completer.isCompleted) {
                  timer.cancel();
                  completer.complete(u);
                }
              }
            } catch (_) {}
          }
        }
      });
      sock.send(utf8.encode('BETTERPESU_DISCOVER'), InternetAddress('255.255.255.255'), 49152);
      return await completer.future;
    } catch (_) {
      return null;
    } finally {
      sock?.close();
    }
  }

  Future<Map<String, dynamic>> fetchMacBundle(String serverUrl) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final r = await _client.get(Uri.parse('$base/api/mobile/sync-bundle')).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      throw Exception('Mac server returned HTTP ${r.statusCode}. Open Better PESU Acad on your Mac.');
    }
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> twoWaySyncWithMac(
    String serverUrl,
    Map<String, dynamic> payload,
  ) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final r = await _client
        .post(
          Uri.parse('$base/api/mobile/two-way-sync'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) {
      throw Exception('Two-way sync failed (HTTP ${r.statusCode}). Make sure both devices are on the same Wi-Fi.');
    }
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  Future<bool> uploadSlideToMac(String serverUrl, String relPath, File localFile) async {
    if (!await localFile.exists()) return false;
    final clean = relPath.trim().replaceAll('\\', '/').replaceFirst(RegExp(r'^slides/', caseSensitive: false), '');
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final bytes = await localFile.readAsBytes();
    final r = await _client
        .post(
          Uri.parse('$base/api/mobile/upload-slide'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'rel_path': clean,
            'data_b64': base64Encode(bytes),
          }),
        )
        .timeout(const Duration(seconds: 45));
    return r.statusCode == 200;
  }

  Future<bool> downloadSlideFromMac(String serverUrl, String relPath) async {
    final clean = relPath.trim().replaceAll('\\', '/').replaceFirst(RegExp(r'^slides/', caseSensitive: false), '');
    final absPath = storage.resolveSlideAbsolutePath(clean);
    final file = File(absPath);
    if (await file.exists() && await file.length() > 0) return false;
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final encodedPath = clean.split('/').map(Uri.encodeComponent).join('/');
    final r = await _client.get(Uri.parse('$base/files/$encodedPath')).timeout(const Duration(seconds: 45));
    if (r.statusCode != 200) return false;
    await file.parent.create(recursive: true);
    await file.writeAsBytes(r.bodyBytes);
    return true;
  }
}

class _ResponseWithFinalUri extends http.Response {
  final Uri finalUri;
  _ResponseWithFinalUri(http.Response inner, this.finalUri)
      : super.bytes(
          inner.bodyBytes,
          inner.statusCode,
          request: inner.request,
          headers: inner.headers,
          isRedirect: inner.isRedirect,
          persistentConnection: inner.persistentConnection,
          reasonPhrase: inner.reasonPhrase,
        );
}
