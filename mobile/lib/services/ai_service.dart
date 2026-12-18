import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/app_models.dart';
import 'pdf_service.dart';
import 'storage_service.dart';

class AiProviderPreset {
  final String name;
  final String baseUrl;
  final String model;
  const AiProviderPreset(this.name, this.baseUrl, this.model);
}

class AiProviderMeta {
  final String id;
  final String label;
  final String defaultModel;
  final List<String> models;
  final bool requiresBaseUrl;
  final String defaultBaseUrl;
  final String keyPlaceholder;
  final String help;
  final List<AiProviderPreset> presets;

  const AiProviderMeta({
    required this.id,
    required this.label,
    required this.defaultModel,
    required this.models,
    this.requiresBaseUrl = false,
    this.defaultBaseUrl = '',
    required this.keyPlaceholder,
    required this.help,
    this.presets = const [],
  });
}

const Map<String, AiProviderMeta> kAiProviders = {
  'gemini': AiProviderMeta(
    id: 'gemini',
    label: 'Google Gemini',
    defaultModel: 'gemini-3-flash-preview',
    models: [
      'gemini-4-hydrogen',
      'gemini-4-neon',
      'gemini-4-carbon',
      'gemini-3.8-flash',
      'gemini-3.6-flash',
      'gemini-3.1-pro-preview',
      'gemini-3-flash-preview',
      'gemini-3.1-flash-lite',
      'gemini-2.5-flash',
      'gemini-2.5-pro',
    ],
    keyPlaceholder: 'AIzaSy...',
    help: 'Get an API key from Google AI Studio (aistudio.google.com). Use Refresh Models to list every model enabled for your key.',
  ),
  'claude': AiProviderMeta(
    id: 'claude',
    label: 'Anthropic Claude',
    defaultModel: 'claude-sonnet-4-6',
    models: [
      'claude-sonnet-4-6',
      'claude-opus-4-6',
      'claude-haiku-4-5',
      'claude-opus-4-5',
      'claude-sonnet-4-20250514',
    ],
    keyPlaceholder: 'sk-ant-...',
    help: 'Get an API key from Anthropic Console (console.anthropic.com).',
  ),
  'openai': AiProviderMeta(
    id: 'openai',
    label: 'OpenAI GPT',
    defaultModel: 'gpt-5-mini',
    models: [
      'gpt-5.4',
      'gpt-5.4-mini',
      'gpt-5.4-nano',
      'gpt-5.2',
      'gpt-5-mini',
      'gpt-4o',
      'gpt-4o-mini',
    ],
    keyPlaceholder: 'sk-...',
    help: 'Get an API key from OpenAI Platform (platform.openai.com).',
  ),
  'custom': AiProviderMeta(
    id: 'custom',
    label: 'Other / Local Ollama / OpenRouter / Groq',
    defaultModel: 'gemma4:12b',
    models: [
      'gemma4:12b',
      'llama-3.3-70b-versatile',
      'deepseek-chat',
      'qwen2.5:7b',
    ],
    requiresBaseUrl: true,
    defaultBaseUrl: 'http://localhost:11434/v1',
    keyPlaceholder: 'Optional for Ollama / gsk_... / sk-or-...',
    help: 'Use Free Local Ollama (no API key needed) or Groq / OpenRouter / DeepSeek.',
    presets: [
      AiProviderPreset('Local Ollama (Free)', 'http://localhost:11434/v1', 'gemma4:12b'),
      AiProviderPreset('Groq', 'https://api.groq.com/openai/v1', 'llama-3.3-70b-versatile'),
      AiProviderPreset('OpenRouter', 'https://openrouter.ai/api/v1', 'google/gemini-2.5-flash'),
      AiProviderPreset('DeepSeek', 'https://api.deepseek.com/v1', 'deepseek-chat'),
    ],
  ),
};

class AiConfigState {
  String provider;
  double temperature;
  Map<String, String> keys;
  Map<String, String> models;
  Map<String, String> baseUrls;

  AiConfigState({
    this.provider = 'gemini',
    this.temperature = 0.3,
    Map<String, String>? keys,
    Map<String, String>? models,
    Map<String, String>? baseUrls,
  })  : keys = keys ?? {},
        models = models ?? {},
        baseUrls = baseUrls ?? {};

  String get activeModel =>
      (models[provider]?.trim().isNotEmpty == true)
          ? models[provider]!.trim()
          : (kAiProviders[provider]?.defaultModel ?? 'gemini-2.5-flash');

  String get activeKey => (keys[provider] ?? '').trim();

  String get activeBaseUrl =>
      (baseUrls[provider]?.trim().isNotEmpty == true)
          ? baseUrls[provider]!.trim()
          : (kAiProviders[provider]?.defaultBaseUrl ?? '');

  bool get isReady =>
      activeKey.isNotEmpty || (provider == 'custom' && activeBaseUrl.isNotEmpty);

  factory AiConfigState.fromJson(Map<String, dynamic> json) {
    final p = (json['provider'] ?? 'gemini').toString();
    return AiConfigState(
      provider: kAiProviders.containsKey(p) ? p : 'gemini',
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.3,
      keys: (json['keys'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? {},
      models: (json['models'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? {},
      baseUrls: (json['baseUrls'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? {},
    );
  }

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'temperature': temperature,
        'keys': keys,
        'models': models,
        'baseUrls': baseUrls,
      };
}

class AiService {
  static const String _aiConfigKey = 'ai_config_v1';
  static const Set<String> _stopWords = {
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'by', 'can', 'do', 'does',
    'explain', 'for', 'from', 'give', 'how', 'i', 'in', 'into', 'is', 'it',
    'its', 'me', 'my', 'of', 'on', 'or', 'please', 'tell', 'that', 'the',
    'their', 'them', 'these', 'this', 'to', 'what', 'when', 'where', 'which',
    'who', 'why', 'will', 'with', 'you', 'your', 'about', 'all', 'slide',
    'slides', 'pdf', 'pdfs', 'lecture', 'lectures', 'notes', 'summary',
    'summarize', 'available', 'question', 'questions',
  };

  final StorageService storage;
  final PdfService pdfService;
  final http.Client _client = http.Client();

  AiConfigState config = AiConfigState();
  Map<String, dynamic> _textCache = {};

  AiService(this.storage, this.pdfService);

  Future<void> init() async {
    final saved = storage.getJson(_aiConfigKey);
    if (saved is Map<String, dynamic>) {
      config = AiConfigState.fromJson(saved);
    }
    _textCache = await storage.readSlideIndexCache();
  }

  Future<void> saveConfig(AiConfigState next) async {
    config = next;
    await storage.setJson(_aiConfigKey, config.toJson());
  }

  static List<String> _tokenize(String text) {
    return RegExp(r'[a-z0-9]{2,}')
        .allMatches(text.toLowerCase())
        .map((m) => m.group(0)!)
        .where((t) => !_stopWords.contains(t))
        .toList();
  }

  Future<List<SlideFileItem>> discoverSlides(
    Map<String, dynamic> courses, {
    bool includeCombinedDuplicates = false,
  }) async {
    final docs = <SlideFileItem>[];
    final seen = <String>{};

    for (final semEntry in courses.entries) {
      final semName = semEntry.key;
      final subjects = semEntry.value;
      if (subjects is! Map) continue;

      for (final subjEntry in subjects.entries) {
        final subjObj = subjEntry.value;
        if (subjObj is! Map) continue;
        final subjTitle = (subjObj['title'] ?? subjEntry.key).toString();
        final subjCode = (subjObj['code'] ?? '').toString();
        final units = subjObj['units'];
        if (units is! Map) continue;

        for (final unitEntry in units.entries) {
          final unitName = unitEntry.key.toString();
          final classes = unitEntry.value;
          if (classes is! List) continue;

          final unitCandidates = <(Map, Map, bool)>[];
          var hasIndividual = false;
          for (final lec in classes) {
            if (lec is! Map) continue;
            final files = lec['files'];
            if (files is! List) continue;
            for (final f in files) {
              if (f is! Map) continue;
              final name = (f['name'] ?? f['path'] ?? '').toString();
              if (!name.toLowerCase().endsWith('.pdf')) continue;
              final isComb = lec['class_no'] == 0 || PdfService.isCombinedPdf(name);
              if (!isComb) hasIndividual = true;
              unitCandidates.add((lec, f, isComb));
            }
          }

          for (final (lec, f, isComb) in unitCandidates) {
            if (isComb && hasIndividual && !includeCombinedDuplicates) continue;
            final rel = (f['path'] ?? '').toString().replaceAll('\\', '/');
            final abs = storage.resolveSlideAbsolutePath(rel);
            if (!await File(abs).exists()) continue;
            if (!seen.add(rel.toLowerCase())) continue;
            docs.add(SlideFileItem(
              name: (f['name'] ?? p.basename(abs)).toString(),
              path: rel,
              type: 'pdf',
              semester: semName,
              subject: subjTitle,
              subjectCode: subjCode,
              unit: unitName,
              lectureTitle: (lec['title'] ?? '').toString(),
              isCombined: isComb,
            ));
          }
        }
      }
    }

    // Also include any PDFs directly on disk not in courses.json
    if (await storage.slidesDir.exists()) {
      await for (final entity in storage.slidesDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final fname = p.basename(entity.path);
        if (!fname.toLowerCase().endsWith('.pdf')) continue;
        final rel = p.relative(entity.path, from: storage.slidesDir.path).replaceAll('\\', '/');
        if (seen.contains(rel.toLowerCase())) continue;
        if (PdfService.isCombinedPdf(fname) && !includeCombinedDuplicates) {
          final siblings = await entity.parent.list().toList();
          final hasOther = siblings.whereType<File>().any(
                (x) => x.path.toLowerCase().endsWith('.pdf') && !PdfService.isCombinedPdf(p.basename(x.path)),
              );
          if (hasOther) continue;
        }
        seen.add(rel.toLowerCase());
        final parts = rel.split('/');
        docs.add(SlideFileItem(
          name: fname,
          path: rel,
          type: 'pdf',
          semester: parts.length >= 2 ? parts[0] : 'General',
          subject: parts.length >= 3 ? parts[1] : 'General',
          subjectCode: '',
          unit: parts.length >= 4 ? parts[2] : 'Notes',
          lectureTitle: p.basenameWithoutExtension(fname),
          isCombined: PdfService.isCombinedPdf(fname),
        ));
      }
    }

    return docs;
  }

  Future<List<Map<String, dynamic>>> _extractOrCached(SlideFileItem doc) async {
    final abs = storage.resolveSlideAbsolutePath(doc.path);
    final file = File(abs);
    if (!await file.exists()) return [];
    final stat = await file.stat();
    final mtimeMs = stat.modified.millisecondsSinceEpoch;
    final size = stat.size;

    final cached = _textCache[doc.path];
    if (cached is Map && cached['mtime'] == mtimeMs && cached['size'] == size && cached['pages'] is List) {
      return (cached['pages'] as List).cast<Map<String, dynamic>>();
    }

    final pages = await pdfService.extractTextPages(abs);
    _textCache[doc.path] = {
      'mtime': mtimeMs,
      'size': size,
      'pages': pages,
    };
    return pages;
  }

  Future<({int filesIndexed, int pagesWithText, int subjectsCount})> indexAllSlides(
    Map<String, dynamic> courses, {
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) _textCache.clear();
    final docs = await discoverSlides(courses);
    var totalPages = 0;
    final subjects = <String>{};
    for (final d in docs) {
      final pages = await _extractOrCached(d);
      totalPages += pages.length;
      subjects.add(d.subject);
    }
    await storage.writeSlideIndexCache(_textCache);
    return (
      filesIndexed: docs.length,
      pagesWithText: totalPages,
      subjectsCount: subjects.length,
    );
  }

  Future<({int totalPdfs, int cachedPdfs, int cachedPages})> getIndexStats(
    Map<String, dynamic> courses,
  ) async {
    final docs = await discoverSlides(courses);
    var cachedCount = 0;
    var pagesCount = 0;
    for (final d in docs) {
      final entry = _textCache[d.path];
      if (entry is Map && entry['pages'] is List) {
        cachedCount++;
        pagesCount += (entry['pages'] as List).length;
      }
    }
    return (totalPdfs: docs.length, cachedPdfs: cachedCount, cachedPages: pagesCount);
  }

  static (String, List<AssignmentItem>) parseAddAssignments(String rawAnswer, {DateTime? now}) {
    final tagReg = RegExp(r'\[\[ADD_ASSIGNMENT\s*:\s*(.*?)\]\]', caseSensitive: false, dotAll: true);
    final matches = tagReg.allMatches(rawAnswer).toList();
    if (matches.isEmpty) return (rawAnswer, const []);

    final baseDate = now ?? DateTime.now();
    final defaultDueDate = baseDate.add(const Duration(days: 3));
    String fmtDate(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final defaultDue = fmtDate(defaultDueDate);

    final created = <AssignmentItem>[];
    var seq = 0;
    for (final m in matches) {
      final body = (m.group(1) ?? '').trim();
      final fields = <String, String>{};
      for (final rawPart in body.split('|')) {
        final part = rawPart.trim();
        if (part.isEmpty) continue;
        final eq = part.indexOf('=');
        if (eq > 0) {
          fields[part.substring(0, eq).trim().toLowerCase()] = part.substring(eq + 1).trim();
        } else if (!fields.containsKey('title')) {
          fields['title'] = part;
        }
      }
      final title = (fields['title'] ?? '').trim();
      if (title.isEmpty) continue;
      final subject = (fields['subject'] ?? '').trim();
      final rawDue = (fields['due_date'] ?? fields['due'] ?? '').trim();
      var dueDate = defaultDue;
      if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawDue)) {
        dueDate = rawDue;
      } else if (rawDue.isNotEmpty) {
        final parsed = DateTime.tryParse(rawDue);
        if (parsed != null) dueDate = fmtDate(parsed);
      }
      var priority = (fields['priority'] ?? 'medium').trim().toLowerCase();
      if (!['low', 'medium', 'high'].contains(priority)) priority = 'medium';
      final notes = (fields['notes'] ?? '').trim();
      seq += 1;
      created.add(AssignmentItem(
        id: 'ai_${baseDate.millisecondsSinceEpoch}_$seq',
        title: title,
        subject: subject.isNotEmpty ? subject : 'General',
        dueDate: dueDate,
        priority: priority,
        status: 'pending',
        notes: notes,
      ));
    }

    final cleaned = rawAnswer.replaceAll(tagReg, '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return (cleaned, created);
  }

  Future<({
    String answer,
    int slidesSearched,
    List<SlideSourceRef> sources,
    List<AiVisualAttachment> visuals,
    List<AssignmentItem> addedAssignments,
  })> askSlides({
    required Map<String, dynamic> courses,
    required String question,
    String scope = 'all',
    String semester = '',
    String subject = '',
    String unit = '',
    String filePath = '',
    int? currentPage,
    List<String> knownSubjects = const [],
    List<PageNoteRecord> pageNotes = const [],
    List<AiChatMessage> history = const [],
  }) async {
    final q = question.trim();
    if (q.isEmpty) throw ArgumentError('Please enter a question.');

    final allDocs = await discoverSlides(courses);
    var scoped = allDocs;
    if (scope == 'file' && filePath.isNotEmpty) {
      final clean = filePath.replaceAll('\\', '/').replaceFirst(RegExp(r'^slides/', caseSensitive: false), '').toLowerCase();
      scoped = allDocs.where((d) => d.path.toLowerCase() == clean).toList();
      if (scoped.isEmpty) {
        final withComb = await discoverSlides(courses, includeCombinedDuplicates: true);
        scoped = withComb.where((d) => d.path.toLowerCase() == clean).toList();
      }
    } else {
      if (['semester', 'subject', 'unit'].contains(scope) && semester.isNotEmpty) {
        scoped = scoped.where((d) => d.semester.toLowerCase() == semester.toLowerCase()).toList();
      }
      if (['subject', 'unit'].contains(scope) && subject.isNotEmpty) {
        final sLow = subject.toLowerCase();
        scoped = scoped.where((d) => d.subject.toLowerCase().contains(sLow) || d.subjectCode.toLowerCase() == sLow).toList();
      }
      if (scope == 'unit' && unit.isNotEmpty) {
        final uLow = unit.toLowerCase();
        scoped = scoped.where((d) => d.unit.toLowerCase().contains(uLow)).toList();
      }
    }

    Uint8List? pageImageBytes;
    if (filePath.isNotEmpty && currentPage != null && currentPage > 0) {
      final abs = storage.resolveSlideAbsolutePath(filePath);
      pageImageBytes = await pdfService.renderPage(abs, currentPage - 1, width: 1100);
    }

    String contextText = '';
    List<SlideSourceRef> sources = [];

    if (scoped.isEmpty) {
      final qLow = q.toLowerCase();
      final isTask = qLow.contains('assignment') ||
          qLow.contains('homework') ||
          qLow.contains('due') ||
          qLow.contains('deadline') ||
          qLow.contains('remind') ||
          qLow.contains('task');
      if (scope == 'all' && isTask) {
        contextText = '(No PDF slides synced yet; responding in academic planner & study assistant mode.)';
      } else {
        throw StateError('No PDF slides found for the selected scope. Sync slides first.');
      }
    } else {
      final docPages = <(SlideFileItem, List<Map<String, dynamic>>)>[];
      var totalChars = 0;
      final cleanCurrent = filePath.replaceAll('\\', '/').replaceFirst(RegExp(r'^slides/', caseSensitive: false), '').toLowerCase();
      for (final d in scoped) {
        var pages = await _extractOrCached(d);
        if (pages.isEmpty && currentPage != null && d.path.toLowerCase() == cleanCurrent) {
          pages = [
            {
              'page': currentPage,
              'text': '(This slide page contains visual/diagram content with minimal embedded text — inspect the attached slide screenshot.)',
            }
          ];
        }
        if (pages.isNotEmpty) {
          docPages.add((d, pages));
          for (final p in pages) {
            totalChars += (p['text'] as String).length;
          }
        }
      }
      await storage.writeSlideIndexCache(_textCache);

      if (docPages.isEmpty) {
        if (pageImageBytes != null && filePath.isNotEmpty && currentPage != null) {
          contextText = '[CURRENTLY VIEWED SLIDE PAGE: ${p.basename(filePath)} | path=$filePath | Page $currentPage]\n'
              '(Image-only slide; inspect the attached slide screenshot directly.)';
          sources = [
            SlideSourceRef(
              filePath: filePath,
              title: p.basenameWithoutExtension(filePath),
              breadcrumb: filePath,
              page: currentPage,
              snippet: 'Attached slide screenshot',
              isCurrentPage: true,
            ),
          ];
        } else {
          throw StateError('Selected PDFs have no extractable text.');
        }
      } else {
        (contextText, sources) = _selectRelevantContext(
          q,
          docPages,
          totalChars,
          currentFilePath: filePath,
          currentPage: currentPage,
        );
      }
    }

    final now = DateTime.now();
    const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} (${weekdays[now.weekday - 1]})';
    final subjSet = <String>{
      ...allDocs.map((d) => d.subject).where((s) => s.isNotEmpty),
      ...knownSubjects.where((s) => s.isNotEmpty),
    }.toList()
      ..sort();

    final viewerNote = (currentPage != null && filePath.isNotEmpty)
        ? '\nACTIVE VIEWER CONTEXT: The student is currently viewing "$filePath" Page $currentPage right now (and its rendered slide image is attached). For deictic questions like "what is this?" or "explain this diagram", focus on [CURRENTLY VIEWED SLIDE PAGE] and the attached screenshot.\n'
        : '';

    final scopedPaths = {for (final d in scoped) d.path.toLowerCase(): d};
    final matchingNotes = pageNotes
        .where((n) => scopedPaths.containsKey(n.filePath.toLowerCase()) && (n.pinned || n.noteText.trim().isNotEmpty))
        .take(25)
        .toList();
    final stickyBlock = matchingNotes.isEmpty
        ? ''
        : '\n=== STUDENT PINNED PAGES & STICKY NOTES ===\n'
            '${matchingNotes.map((n) {
              final d = scopedPaths[n.filePath.toLowerCase()];
              final title = d?.name ?? (n.title.isNotEmpty ? n.title : n.filePath);
              final pinTag = n.pinned ? ' [PINNED]' : '';
              final txt = n.noteText.trim().isNotEmpty ? n.noteText.trim() : '(Pinned slide page)';
              return '- [$title | Page ${n.pageNumber}]$pinTag: $txt';
            }).join('\n')}\n';

    final sysPrompt =
        'You are Better PESU Study AI, a clear academic assistant for a PES University student.\n'
        'Today\'s date: $todayStr\n'
        'Known subjects: ${subjSet.isNotEmpty ? subjSet.take(25).join(', ') : 'General'}\n'
        '$viewerNote'
        'Answer accurately using the provided lecture slide excerpts, student sticky notes, and any attached slide image.\n'
        'Cite sources inline using single-page citations like [Filename | Page X] or [Page X] (these become clickable links!).\n'
        'VISUALS & DIAGRAMS (STRICT RULES):\n'
        '- NEVER generate AI images and NEVER search or link Google/external images.\n'
        '- ONLY emit [[SLIDE_IMAGE: <exact path from SOURCE> | page=<N> | caption=<short caption>]] when showing an actual lecture slide screenshot helps explain a figure/diagram.\n'
        '- Whenever a diagram, tree, pipeline, memory layout, or flowchart helps explain a concept, draw a clean ASCII / box-and-line diagram inside a fenced ``` code block using characters like ┌─┐ │ └─┘ ──► [ ].\n'
        'ACTIONS — ADDING ASSIGNMENTS:\n'
        '- Whenever the student asks you to add, create, schedule, or remind them about an assignment/submission/task, emit:\n'
        '  [[ADD_ASSIGNMENT: title=<concise title> | subject=<subject name> | due_date=<YYYY-MM-DD> | priority=<low|medium|high> | notes=<optional short notes>]]\n'
        '- Resolve exact YYYY-MM-DD due dates relative to today\'s date above and confirm in your reply.\n'
        '$stickyBlock\n'
        '=== LECTURE SLIDES CONTEXT (${scoped.length} PDFs in scope) ===\n\n$contextText';

    final msgs = <Map<String, String>>[];
    final startIdx = math.max(0, history.length - 8);
    for (final h in history.sublist(startIdx)) {
      msgs.add({'role': h.role, 'content': h.text});
    }
    msgs.add({'role': 'user', 'content': q});

    final rawAnswer = await _callProvider(
      systemPrompt: sysPrompt,
      messages: msgs,
      temperature: config.temperature,
      maxTokens: 3072,
      imageBytes: pageImageBytes,
    );

    final (answerWithActions, visuals) = await _resolveVisuals(rawAnswer, scoped);
    final (answer, addedAssignments) = parseAddAssignments(answerWithActions, now: now);

    return (
      answer: answer,
      slidesSearched: scoped.length,
      sources: sources,
      visuals: visuals,
      addedAssignments: addedAssignments,
    );
  }

  Future<(String, List<AiVisualAttachment>)> _resolveVisuals(
    String rawAnswer,
    List<SlideFileItem> scoped,
  ) async {
    final visuals = <AiVisualAttachment>[];
    final seen = <String>{};
    final byPath = {for (final d in scoped) d.path: d};
    // Non-greedy match up to `]]` so brackets inside `[Combined]` paths never break parsing
    final tagReg = RegExp(
      r'\[\[(SLIDE_IMAGE|WEB_IMAGE|GENERATE_IMAGE)\s*:\s*(.*?)\]\]',
      caseSensitive: false,
      dotAll: true,
    );

    for (final m in tagReg.allMatches(rawAnswer)) {
      if (visuals.length >= 4) break;
      final kind = (m.group(1) ?? '').toUpperCase();
      if (kind != 'SLIDE_IMAGE') continue; // Slide images only; strip WEB_IMAGE / GENERATE_IMAGE
      final parts = (m.group(2) ?? '').split('|').map((e) => e.trim()).toList();
      if (parts.isEmpty || parts.first.isEmpty) continue;
      final arg = parts.first;
      var pageNum = 1;
      var caption = '';
      for (final extra in parts.skip(1)) {
        final low = extra.toLowerCase();
        if (low.startsWith('page=')) {
          pageNum = int.tryParse(extra.split('=').last.replaceAll(RegExp(r'[^0-9]'), '')) ?? 1;
        } else if (low.startsWith('caption=')) {
          caption = extra.split('=').skip(1).join('=').trim();
        } else if (caption.isEmpty) {
          caption = extra;
        }
      }

      var doc = byPath[arg];
      if (doc == null) {
        final argLow = arg.toLowerCase();
        for (final d in scoped) {
          if (d.path.toLowerCase().endsWith(argLow) || d.name.toLowerCase() == argLow) {
            doc = d;
            break;
          }
        }
      }
      if (doc != null) {
        final key = 'slide:${doc.path}:$pageNum';
        if (seen.add(key)) {
          final abs = storage.resolveSlideAbsolutePath(doc.path);
          final bytes = await pdfService.renderPage(abs, math.max(0, pageNum - 1), width: 1000);
          if (bytes != null) {
            visuals.add(AiVisualAttachment(
              kind: 'slide',
              caption: caption.isNotEmpty ? caption : '${doc.name} · Page $pageNum',
              sourceLabel: 'Slide p.$pageNum',
              localBytes: bytes,
              slidePath: doc.path,
              page: pageNum,
            ));
          }
        }
      }
    }

    final clean = rawAnswer.replaceAll(tagReg, '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return (clean, visuals);
  }

  Future<List<StudySetItem>> generateStudySet({
    required Map<String, dynamic> courses,
    String mode = 'flashcards',
    String questionType = 'mixed',
    String scope = 'all',
    String semester = '',
    String subject = '',
    String unit = '',
    String filePath = '',
    int? currentPage,
    int count = 8,
    List<String> focusTopics = const [],
  }) async {
    final allDocs = await discoverSlides(courses);
    var scoped = allDocs;
    if (scope == 'file' && filePath.isNotEmpty) {
      final clean = filePath.replaceAll('\\', '/').replaceFirst(RegExp(r'^slides/', caseSensitive: false), '').toLowerCase();
      scoped = allDocs.where((d) => d.path.toLowerCase() == clean).toList();
      if (scoped.isEmpty) {
        final withComb = await discoverSlides(courses, includeCombinedDuplicates: true);
        scoped = withComb.where((d) => d.path.toLowerCase() == clean).toList();
      }
    } else {
      if (['semester', 'subject', 'unit'].contains(scope) && semester.isNotEmpty) {
        scoped = scoped.where((d) => d.semester.toLowerCase() == semester.toLowerCase()).toList();
      }
      if (['subject', 'unit'].contains(scope) && subject.isNotEmpty) {
        final sLow = subject.toLowerCase();
        scoped = scoped.where((d) => d.subject.toLowerCase().contains(sLow) || d.subjectCode.toLowerCase() == sLow).toList();
      }
      if (scope == 'unit' && unit.isNotEmpty) {
        final uLow = unit.toLowerCase();
        scoped = scoped.where((d) => d.unit.toLowerCase().contains(uLow)).toList();
      }
    }
    if (scoped.isEmpty) throw StateError('No slides found for this scope.');

    final docPages = <(SlideFileItem, List<Map<String, dynamic>>)>[];
    var totalChars = 0;
    for (final d in scoped) {
      final pages = await _extractOrCached(d);
      if (pages.isNotEmpty) {
        docPages.add((d, pages));
        for (final pg in pages) {
          totalChars += (pg['text'] as String).length;
        }
      }
    }
    if (docPages.isEmpty) throw StateError('Selected slides have no extractable text.');

    final safeCount = count.clamp(3, 15);
    final focusStr = focusTopics.where((e) => e.trim().isNotEmpty).join(', ');
    final seed = focusStr.isNotEmpty ? focusStr : 'key concepts definitions formulas theorems mechanisms examples';
    final (ctxText, _) = _selectRelevantContext(
      seed,
      docPages,
      totalChars,
      maxChars: 32000,
      currentFilePath: filePath,
      currentPage: currentPage,
    );

    final isQuiz = mode == 'quiz';
    final schema = isQuiz
        ? '{"items": [{"id": 1, "type": "mcq" | "2-mark" | "4-mark", "topic": "<short topic>", "marks": 1 | 2 | 4, "question": "<question>", "options": ["A", "B", "C", "D"], "correct_index": 0, "answer": "<model answer>", "explanation": "<why>", "page": 1}]}'
        : '{"items": [{"id": 1, "type": "flashcard", "topic": "<short topic>", "front": "<prompt>", "answer": "<answer>", "explanation": "<example/note>", "page": 1}]}';
    final focusRule = focusStr.isNotEmpty ? '\nFocus especially on weak/missed topics: $focusStr.\n' : '';
    final sysPrompt =
        'You are Better PESU Study Generator.\n'
        'Generate $safeCount ${isQuiz ? 'PESU ISA/ESA practice questions ($questionType)' : 'study flashcards'} grounded in the slides below.$focusRule\n'
        'Return STRICT JSON ONLY matching: $schema\n\n'
        '=== SLIDES ===\n$ctxText';

    final raw = await _callProvider(
      systemPrompt: sysPrompt,
      messages: [
        {'role': 'user', 'content': 'Generate $safeCount items now as strict JSON.'}
      ],
      temperature: 0.35,
      maxTokens: 3072,
    );

    var stripped = raw.trim();
    final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false).firstMatch(stripped);
    if (fence != null) {
      stripped = (fence.group(1) ?? '').trim();
    } else {
      final s = stripped.indexOf('{');
      final e = stripped.lastIndexOf('}');
      if (s >= 0 && e > s) stripped = stripped.substring(s, e + 1);
    }
    final decoded = jsonDecode(stripped);
    final list = (decoded is Map ? decoded['items'] : decoded) as List? ?? [];
    final defaultFp = scoped.first.path;
    final out = <StudySetItem>[];
    var seq = 0;
    for (final rawItem in list.whereType<Map>()) {
      final itype = (rawItem['type'] ?? (isQuiz ? 'mcq' : 'flashcard')).toString().toLowerCase();
      final opts = ((rawItem['options'] as List?) ?? []).map((e) => e.toString()).toList();
      final cIdx = rawItem['correct_index'] is num ? (rawItem['correct_index'] as num).toInt() : (itype == 'mcq' ? 0 : null);
      final front = (rawItem['front'] ?? rawItem['question'] ?? '').toString().trim();
      final ans = (rawItem['answer'] ?? (itype == 'mcq' && cIdx != null && cIdx >= 0 && cIdx < opts.length ? opts[cIdx] : '')).toString().trim();
      if (front.isEmpty) continue;
      seq++;
      out.add(StudySetItem(
        id: seq,
        type: itype,
        topic: (rawItem['topic'] ?? (subject.isNotEmpty ? subject : 'General')).toString().trim(),
        marks: (rawItem['marks'] as num?)?.toInt() ?? (itype == '2-mark' ? 2 : (itype == '4-mark' ? 4 : 1)),
        front: front,
        question: front,
        options: opts,
        correctIndex: cIdx,
        answer: ans,
        explanation: (rawItem['explanation'] ?? '').toString().trim(),
        page: math.max(1, (rawItem['page'] as num?)?.toInt() ?? currentPage ?? 1),
        filePath: (rawItem['file_path'] ?? defaultFp).toString(),
      ));
    }
    if (out.isEmpty) throw StateError('AI returned 0 valid study items. Try again.');
    return out;
  }

  (String, List<SlideSourceRef>) _selectRelevantContext(
    String question,
    List<(SlideFileItem, List<Map<String, dynamic>>)> docPages,
    int totalChars, {
    int maxChars = 48000,
    String currentFilePath = '',
    int? currentPage,
  }) {
    final chunks = <String>[];
    final sources = <SlideSourceRef>[];
    final seenPriority = <String>{};
    final curNorm = currentFilePath
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^slides/', caseSensitive: false), '')
        .toLowerCase();

    var priorityUsed = 0;
    if (currentPage != null && currentPage > 0) {
      final budget = maxChars ~/ 3;
      for (final (doc, pages) in docPages) {
        if (doc.path.toLowerCase() != curNorm && !(docPages.length == 1 && curNorm.isEmpty)) {
          continue;
        }
        final targetSet = {currentPage, currentPage - 1, currentPage + 1};
        final ordered = pages.where((p) => targetSet.contains((p['page'] as num).toInt())).toList()
          ..sort((a, b) {
            final ap = (a['page'] as num).toInt();
            final bp = (b['page'] as num).toInt();
            if (ap == currentPage) return -1;
            if (bp == currentPage) return 1;
            return ap.compareTo(bp);
          });
        for (final page in ordered) {
          final pgNum = (page['page'] as num).toInt();
          final txt = page['text'].toString();
          final isActive = pgNum == currentPage;
          final tag = isActive ? 'CURRENTLY VIEWED SLIDE PAGE' : 'ADJACENT SLIDE PAGE';
          final clipped = txt.length > 4000 ? txt.substring(0, 4000) : txt;
          final block = '[$tag: ${doc.name} | path=${doc.path} | Page $pgNum | ${doc.breadcrumb}]\n$clipped';
          if (priorityUsed + block.length > budget && !isActive) continue;
          seenPriority.add('${doc.path}#$pgNum');
          chunks.add(block);
          priorityUsed += block.length + 10;
          sources.add(SlideSourceRef(
            filePath: doc.path,
            title: doc.name,
            breadcrumb: doc.breadcrumb,
            page: pgNum,
            snippet: txt.replaceAll('\n', ' ').substring(0, math.min(160, txt.length)),
            isCurrentPage: isActive,
          ));
        }
        break;
      }
    }

    if (totalChars + priorityUsed <= maxChars) {
      for (final (doc, pages) in docPages) {
        for (final page in pages) {
          final pgNum = (page['page'] as num).toInt();
          if (seenPriority.contains('${doc.path}#$pgNum')) continue;
          final txt = page['text'].toString();
          chunks.add('[SOURCE: ${doc.name} | path=${doc.path} | Page $pgNum | ${doc.breadcrumb}]\n$txt');
          if (sources.length < 30) {
            sources.add(SlideSourceRef(
              filePath: doc.path,
              title: doc.name,
              breadcrumb: doc.breadcrumb,
              page: pgNum,
              snippet: txt.replaceAll('\n', ' ').substring(0, math.min(160, txt.length)),
            ));
          }
        }
      }
      return (chunks.join('\n\n---\n\n'), sources);
    }

    final qTokens = _tokenize(question);
    final qLow = question.toLowerCase();
    final isOverview = qTokens.length <= 1 ||
        qLow.contains('all slides') ||
        qLow.contains('overview') ||
        qLow.contains('summarize all') ||
        qLow.contains('topics');

    final df = <String, int>{};
    final entries = <(SlideFileItem, int, String, Map<String, int>, String)>[];

    for (final (doc, pages) in docPages) {
      final metaStr = '${doc.subject} ${doc.subjectCode} ${doc.unit} ${doc.name} ${doc.lectureTitle}'.toLowerCase();
      for (final page in pages) {
        final pgNum = (page['page'] as num).toInt();
        final txt = page['text'].toString();
        final toks = _tokenize(txt);
        final tf = <String, int>{};
        for (final t in toks) {
          tf[t] = (tf[t] ?? 0) + 1;
        }
        for (final uniq in tf.keys) {
          df[uniq] = (df[uniq] ?? 0) + 1;
        }
        entries.add((doc, pgNum, txt, tf, metaStr));
      }
    }

    final numPages = math.max(1, entries.length);
    final scored = <(double, SlideFileItem, int, String)>[];

    for (final (doc, pgNum, txt, tf, metaStr) in entries) {
      var score = 0.0;
      final low = txt.toLowerCase();
      for (final tok in qTokens) {
        final cnt = tf[tok] ?? 0;
        if (cnt > 0) {
          final idf = math.log(1.0 + numPages / (1.0 + (df[tok] ?? 0)));
          score += (1.0 + math.log(cnt)) * idf;
        }
        if (metaStr.contains(tok)) score += 2.5;
      }
      if (qTokens.length >= 2) {
        final phrase = qTokens.take(3).join(' ');
        if (low.contains(phrase) || metaStr.contains(phrase)) score += 8.0;
      }
      if (isOverview && pgNum <= 2) score += 1.5;
      if (score > 0 || isOverview) {
        scored.add((score, doc, pgNum, txt));
      }
    }

    scored.sort((a, b) => b.$1.compareTo(a.$1));

    final catLines = <String>['AVAILABLE SLIDES CATALOG:'];
    final grouped = <String, List<String>>{};
    for (final (doc, pages) in docPages) {
      final k = '${doc.semester} > ${doc.subject} > ${doc.unit}';
      grouped.putIfAbsent(k, () => []).add('${doc.name} (${pages.length}p)');
    }
    for (final e in grouped.entries.take(80)) {
      catLines.add('- ${e.key}: ${e.value.take(10).join(', ')}');
    }
    final catBlock = catLines.join('\n');
    chunks.add(catBlock);
    var usedChars = priorityUsed + catBlock.length;

    final perFileCount = <String, int>{};
    final maxPerFile = docPages.length <= 8 ? 6 : 3;

    for (final (_, doc, pgNum, txt) in scored) {
      if (seenPriority.contains('${doc.path}#$pgNum')) continue;
      if ((perFileCount[doc.path] ?? 0) >= maxPerFile) continue;
      final clipped = txt.length > 3500 ? txt.substring(0, 3500) : txt;
      final block = '[SOURCE: ${doc.name} | path=${doc.path} | Page $pgNum | ${doc.breadcrumb}]\n$clipped';
      if (usedChars + block.length + 10 > maxChars) {
        if (sources.length >= 5) break;
        continue;
      }
      perFileCount[doc.path] = (perFileCount[doc.path] ?? 0) + 1;
      usedChars += block.length + 10;
      chunks.add(block);
      sources.add(SlideSourceRef(
        filePath: doc.path,
        title: doc.name,
        breadcrumb: doc.breadcrumb,
        page: pgNum,
        snippet: txt.replaceAll('\n', ' ').substring(0, math.min(160, txt.length)),
      ));
    }

    return (chunks.join('\n\n---\n\n'), sources);
  }

  Future<List<String>> fetchAvailableModels(AiConfigState testCfg) async {
    final prov = testCfg.provider;
    final key = testCfg.activeKey;
    final baseUrl = testCfg.activeBaseUrl;
    final fallback = kAiProviders[prov]?.models ?? const <String>[];

    if (prov != 'custom' && key.isEmpty) {
      throw StateError('Enter an API key first to fetch live models.');
    }

    if (prov == 'gemini') {
      final resp = await _client
          .get(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/models?pageSize=100'),
            headers: {'x-goog-api-key': key},
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 400) _throwApiError(resp, 'Gemini');
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final raw = (data['models'] as List?) ?? [];
      final found = <String>[];
      for (final m in raw.whereType<Map>()) {
        final methods = (m['supportedGenerationMethods'] as List?)?.map((e) => e.toString()).toList() ?? [];
        if (methods.isNotEmpty && !methods.contains('generateContent')) continue;
        final name = (m['name'] ?? '').toString().replaceFirst(RegExp(r'^models/'), '');
        if (name.contains('gemini') && !name.contains('embedding') && !name.contains('imagen')) {
          found.add(name);
        }
      }
      final merged = <String>{...found, ...fallback}.toList();
      merged.sort((a, b) => b.compareTo(a));
      return merged;
    }

    if (prov == 'claude') {
      final resp = await _client
          .get(
            Uri.parse('https://api.anthropic.com/v1/models'),
            headers: {
              'x-api-key': key,
              'anthropic-version': '2023-06-01',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 400) _throwApiError(resp, 'Claude');
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final raw = (data['data'] as List?) ?? [];
      final found = raw
          .whereType<Map>()
          .map((m) => (m['id'] ?? '').toString())
          .where((id) => id.isNotEmpty)
          .toList();
      return <String>{...found, ...fallback}.toList();
    }

    final cleanBase = prov == 'openai'
        ? 'https://api.openai.com/v1'
        : (baseUrl.isNotEmpty ? baseUrl : 'http://localhost:11434/v1').replaceAll(RegExp(r'/+$'), '');
    final headers = <String, String>{};
    if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';

    final resp = await _client
        .get(Uri.parse('$cleanBase/models'), headers: headers)
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode >= 400) _throwApiError(resp, 'AI Provider');
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? [];
    final found = <String>[];
    for (final m in raw.whereType<Map>()) {
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      if (prov == 'openai' && !(id.startsWith('gpt-') || RegExp(r'^o[1345]').hasMatch(id))) {
        continue;
      }
      found.add(id);
    }
    found.sort((a, b) => b.compareTo(a));
    return <String>{...found, ...fallback}.toList();
  }

  Future<String> testConnection(AiConfigState testCfg) async {
    final prev = config;
    config = testCfg;
    try {
      final reply = await _callProvider(
        systemPrompt: 'You are a concise test assistant.',
        messages: const [
          {'role': 'user', 'content': 'Reply with exactly: OK'}
        ],
        temperature: 0.0,
        maxTokens: 32,
      );
      return 'Connected to ${kAiProviders[testCfg.provider]?.label ?? testCfg.provider} (${testCfg.activeModel}): $reply';
    } finally {
      config = prev;
    }
  }

  Future<String> _callProvider({
    required String systemPrompt,
    required List<Map<String, String>> messages,
    required double temperature,
    required int maxTokens,
    Uint8List? imageBytes,
  }) async {
    final prov = config.provider;
    final model = config.activeModel;
    final key = config.activeKey;
    final baseUrl = config.activeBaseUrl;

    if (prov != 'custom' && key.isEmpty) {
      throw StateError('No API key set for ${kAiProviders[prov]?.label ?? prov}. Add your API key in Settings.');
    }

    final imgB64 = imageBytes != null ? base64Encode(imageBytes) : null;
    var lastUserIdx = -1;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i]['role'] != 'assistant') {
        lastUserIdx = i;
        break;
      }
    }

    if (prov == 'gemini') {
      final cleanModel = model.startsWith('models/') ? model.substring(7) : model;
      final url = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$cleanModel:generateContent',
      );
      final contents = <Map<String, dynamic>>[];
      for (var i = 0; i < messages.length; i++) {
        final m = messages[i];
        final parts = <Map<String, dynamic>>[
          {'text': m['content'] ?? ''}
        ];
        if (imgB64 != null && i == lastUserIdx) {
          parts.add({
            'inline_data': {'mime_type': 'image/png', 'data': imgB64}
          });
        }
        contents.add({
          'role': m['role'] == 'assistant' ? 'model' : 'user',
          'parts': parts,
        });
      }
      final resp = await _client
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': key,
            },
            body: jsonEncode({
              'system_instruction': {
                'parts': [
                  {'text': systemPrompt}
                ],
              },
              'contents': contents,
              'generationConfig': {
                'temperature': temperature,
                'maxOutputTokens': maxTokens,
              },
            }),
          )
          .timeout(const Duration(seconds: 90));
      if (resp.statusCode >= 400) _throwApiError(resp, 'Gemini');
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final candidates = (data['candidates'] as List?) ?? [];
      if (candidates.isEmpty) throw StateError('Gemini returned no answer.');
      final parts = ((candidates.first as Map)['content']?['parts'] as List?) ?? [];
      final text = parts.map((p) => (p as Map)['text']?.toString() ?? '').join('\n').trim();
      if (text.isEmpty) throw StateError('Gemini returned an empty response.');
      return text;
    }

    if (prov == 'claude') {
      final claudeMsgs = <Map<String, dynamic>>[];
      for (var i = 0; i < messages.length; i++) {
        final m = messages[i];
        final dynamic content = (imgB64 != null && i == lastUserIdx)
            ? [
                {
                  'type': 'image',
                  'source': {'type': 'base64', 'media_type': 'image/png', 'data': imgB64}
                },
                {'type': 'text', 'text': m['content'] ?? ''}
              ]
            : (m['content'] ?? '');
        claudeMsgs.add({
          'role': m['role'] == 'assistant' ? 'assistant' : 'user',
          'content': content,
        });
      }
      final resp = await _client
          .post(
            Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: {
              'x-api-key': key,
              'anthropic-version': '2023-06-01',
              'content-type': 'application/json',
            },
            body: jsonEncode({
              'model': model,
              'max_tokens': maxTokens,
              'temperature': temperature,
              'system': systemPrompt,
              'messages': claudeMsgs,
            }),
          )
          .timeout(const Duration(seconds: 90));
      if (resp.statusCode >= 400) _throwApiError(resp, 'Claude');
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final content = (data['content'] as List?) ?? [];
      final text = content
          .whereType<Map>()
          .where((b) => b['type'] == 'text')
          .map((b) => b['text']?.toString() ?? '')
          .join('\n')
          .trim();
      if (text.isEmpty) throw StateError('Claude returned an empty response.');
      return text;
    }

    // OpenAI or Custom OpenAI-Compatible
    final String endpoint;
    if (prov == 'openai') {
      endpoint = 'https://api.openai.com/v1/chat/completions';
    } else {
      final cleanBase = (baseUrl.isNotEmpty ? baseUrl : 'https://api.groq.com/openai/v1')
          .replaceAll(RegExp(r'/+$'), '');
      endpoint = cleanBase.endsWith('/chat/completions') ? cleanBase : '$cleanBase/chat/completions';
    }

    final headers = <String, String>{'Content-Type': 'application/json'};
    if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';

    Map<String, dynamic> buildOaiBody(bool attachImg) {
      final oaiMsgs = <Map<String, dynamic>>[
        {'role': 'system', 'content': systemPrompt},
      ];
      for (var i = 0; i < messages.length; i++) {
        final m = messages[i];
        final dynamic content = (attachImg && imgB64 != null && i == lastUserIdx)
            ? [
                {'type': 'text', 'text': m['content'] ?? ''},
                {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,$imgB64'}}
              ]
            : (m['content'] ?? '');
        oaiMsgs.add({
          'role': m['role'] == 'assistant' ? 'assistant' : 'user',
          'content': content,
        });
      }
      final b = <String, dynamic>{'model': model, 'messages': oaiMsgs};
      if (!RegExp(r'^(o1|o3|o4)\b').hasMatch(model.toLowerCase())) {
        b['temperature'] = temperature;
      }
      return b;
    }

    var resp = await _client
        .post(Uri.parse(endpoint), headers: headers, body: jsonEncode(buildOaiBody(imgB64 != null)))
        .timeout(const Duration(seconds: 90));
    if (prov == 'custom' && imgB64 != null && resp.statusCode >= 400) {
      resp = await _client
          .post(Uri.parse(endpoint), headers: headers, body: jsonEncode(buildOaiBody(false)))
          .timeout(const Duration(seconds: 90));
    }
    if (resp.statusCode >= 400) _throwApiError(resp, 'AI Provider');
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final choices = (data['choices'] as List?) ?? [];
    if (choices.isEmpty) throw StateError('AI provider returned no choices.');
    final text = ((choices.first as Map)['message']?['content'] ?? '').toString().trim();
    if (text.isEmpty) throw StateError('AI provider returned an empty response.');
    return text;
  }

  static Never _throwApiError(http.Response resp, String label) {
    var msg = 'HTTP ${resp.statusCode}';
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map && err['message'] != null) {
          msg = err['message'].toString();
        } else if (err is String) {
          msg = err;
        } else if (decoded['message'] != null) {
          msg = decoded['message'].toString();
        }
      }
    } catch (_) {}
    throw StateError('$label error (${resp.statusCode}): $msg');
  }
}
