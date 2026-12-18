import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:syncfusion_flutter_pdf/pdf.dart';

class PdfService {
  static const MethodChannel _channel = MethodChannel('com.betterpesu/pdf');

  Future<int> getPageCount(String filePath) async {
    try {
      final count = await _channel.invokeMethod<int>('getPageCount', {'path': filePath});
      if (count != null && count > 0) return count;
    } catch (_) {}
    try {
      final bytes = await File(filePath).readAsBytes();
      final doc = PdfDocument(inputBytes: bytes);
      final count = doc.pages.count;
      doc.dispose();
      return count;
    } catch (_) {
      return 0;
    }
  }

  Future<Uint8List?> renderPage(String filePath, int pageIndex, {double width = 1200}) async {
    try {
      final data = await _channel.invokeMethod<Uint8List>('renderPage', {
        'path': filePath,
        'pageIndex': pageIndex,
        'width': width,
      });
      return data;
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> extractTextPages(String filePath) async {
    // Prefer native iOS PDFKit when available (very fast & handles complex fonts)
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('extractText', {'path': filePath});
      if (res != null) {
        return res
            .whereType<Map>()
            .map((m) => {
                  'page': (m['page'] as num?)?.toInt() ?? 1,
                  'text': (m['text'] ?? '').toString(),
                })
            .where((m) => (m['text'] as String).trim().isNotEmpty)
            .toList();
      }
    } catch (_) {}

    // Pure-Dart Syncfusion fallback (used on Android & unit tests)
    try {
      final bytes = await File(filePath).readAsBytes();
      final doc = PdfDocument(inputBytes: bytes);
      final extractor = PdfTextExtractor(doc);
      final out = <Map<String, dynamic>>[];
      for (var i = 0; i < doc.pages.count; i++) {
        final raw = extractor.extractText(startPageIndex: i, endPageIndex: i);
        final cleaned = raw.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
        if (cleaned.isNotEmpty) {
          out.add({'page': i + 1, 'text': cleaned});
        }
      }
      doc.dispose();
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<bool> shareFile(String filePath) async {
    try {
      final ok = await _channel.invokeMethod<bool>('shareFile', {'path': filePath});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static bool isCombinedPdf(String filename) {
    final fn = filename.toLowerCase();
    return fn.contains('[combined]') ||
        fn.startsWith('00 - [combined]') ||
        fn.contains('all lectures combined');
  }

  static int _naturalKey(File f) {
    final m = RegExp(r'(\d+)').firstMatch(p.basename(f.path));
    return m != null ? (int.tryParse(m.group(1)!) ?? 999999) : 999999;
  }

  Future<File?> mergeUnitFolder(Directory unitDir) async {
    if (!await unitDir.exists()) return null;
    final entities = await unitDir.list().toList();
    final pdfs = entities
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.pdf') && !isCombinedPdf(p.basename(f.path)))
        .toList();
    if (pdfs.isEmpty) return null;

    pdfs.sort((a, b) {
      final cmp = _naturalKey(a).compareTo(_naturalKey(b));
      return cmp != 0 ? cmp : p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
    });

    final outDoc = PdfDocument();
    outDoc.pageSettings.margins.all = 0;
    var merged = 0;

    for (final srcFile in pdfs) {
      try {
        final bytes = await srcFile.readAsBytes();
        final srcDoc = PdfDocument(inputBytes: bytes);
        for (var i = 0; i < srcDoc.pages.count; i++) {
          final srcPage = srcDoc.pages[i];
          final template = srcPage.createTemplate();
          final section = outDoc.sections!.add();
          section.pageSettings.margins.all = 0;
          section.pageSettings.size = template.size;
          final page = section.pages.add();
          page.graphics.drawPdfTemplate(template, Offset.zero);
        }
        srcDoc.dispose();
        merged++;
      } catch (_) {}
    }

    if (merged == 0) {
      outDoc.dispose();
      return null;
    }

    final unitName = p.basename(unitDir.path);
    final outPath = p.join(unitDir.path, '00 - [Combined] $unitName.pdf');
    final tmpPath = '$outPath.tmp';
    final savedBytes = await outDoc.save();
    outDoc.dispose();
    await File(tmpPath).writeAsBytes(savedBytes);
    final outFile = File(outPath);
    if (await outFile.exists()) await outFile.delete();
    await File(tmpPath).rename(outPath);
    return outFile;
  }

  Future<({int unitsProcessed, int unitsMerged})> mergeAllUnits(Directory slidesDir) async {
    if (!await slidesDir.exists()) return (unitsProcessed: 0, unitsMerged: 0);
    final unitDirs = <Directory>[];
    await for (final entity in slidesDir.list(recursive: true, followLinks: false)) {
      if (entity is Directory) {
        final children = await entity.list().toList();
        final hasPdf = children.whereType<File>().any(
              (f) => f.path.toLowerCase().endsWith('.pdf') && !isCombinedPdf(p.basename(f.path)),
            );
        if (hasPdf) unitDirs.add(entity);
      }
    }
    var merged = 0;
    for (final dir in unitDirs) {
      final res = await mergeUnitFolder(dir);
      if (res != null) merged++;
    }
    return (unitsProcessed: unitDirs.length, unitsMerged: merged);
  }
}
