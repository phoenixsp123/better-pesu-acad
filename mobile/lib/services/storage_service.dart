import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class StorageService {
  SharedPreferences? _prefs;
  late final Directory docsDir;
  late final Directory slidesDir;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    docsDir = await getApplicationDocumentsDirectory();
    slidesDir = Directory(p.join(docsDir.path, 'slides'));
    if (!await slidesDir.exists()) {
      await slidesDir.create(recursive: true);
    }
  }

  String resolveSlideAbsolutePath(String relPath) {
    var clean = relPath.trim().replaceAll('\\', '/');
    while (clean.startsWith('/')) {
      clean = clean.substring(1);
    }
    if (clean.toLowerCase().startsWith('slides/')) {
      clean = clean.substring(7);
    }
    return p.joinAll([slidesDir.path, ...clean.split('/')]);
  }

  Future<Map<String, dynamic>> readCoursesJson() async {
    final file = File(p.join(docsDir.path, 'courses.json'));
    if (!await file.exists()) return {};
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> writeCoursesJson(Map<String, dynamic> data) async {
    final file = File(p.join(docsDir.path, 'courses.json'));
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
  }

  Future<Map<String, dynamic>> readSlideIndexCache() async {
    final file = File(p.join(docsDir.path, 'slide_text_cache.json'));
    if (!await file.exists()) return {};
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> writeSlideIndexCache(Map<String, dynamic> cache) async {
    final file = File(p.join(docsDir.path, 'slide_text_cache.json'));
    await file.writeAsString(jsonEncode(cache));
  }

  String? getString(String key) => _prefs?.getString(key);
  Future<void> setString(String key, String value) async => await _prefs?.setString(key, value);
  Future<void> remove(String key) async => await _prefs?.remove(key);

  bool getBool(String key, {bool fallback = false}) => _prefs?.getBool(key) ?? fallback;
  Future<void> setBool(String key, bool value) async => await _prefs?.setBool(key, value);

  int getInt(String key, {int fallback = 0}) => _prefs?.getInt(key) ?? fallback;
  Future<void> setInt(String key, int value) async => await _prefs?.setInt(key, value);

  dynamic getJson(String key, [dynamic fallback]) {
    final raw = _prefs?.getString(key);
    if (raw == null || raw.isEmpty) return fallback;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return fallback;
    }
  }

  Future<void> setJson(String key, dynamic value) async =>
      await _prefs?.setString(key, jsonEncode(value));
}
