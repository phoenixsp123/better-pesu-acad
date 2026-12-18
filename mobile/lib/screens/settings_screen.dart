import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../services/ai_service.dart';
import '../state/app_state.dart';
import '../theme/app_themes.dart';
import 'login_dialog.dart';

class SettingsScreen extends StatefulWidget {
  final AppState state;
  const SettingsScreen({super.key, required this.state});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late String _aiProvider;
  late String _aiModel;
  bool _customModelMode = false;
  final _customModelCtrl = TextEditingController();
  final _baseUrlCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  final _macUrlCtrl = TextEditingController();

  bool _showKey = false;
  bool _testingAi = false;
  bool _fetchingModels = false;
  final Map<String, List<String>> _dynamicModels = {};
  String? _aiStatusMsg;
  bool _aiStatusOk = true;
  bool _syncingAll = false;
  bool _mergingPdfs = false;
  bool _syncingMac = false;
  String _macStatus = '';

  @override
  void initState() {
    super.initState();
    _loadFromState();
  }

  void _loadFromState() {
    final cfg = widget.state.aiService.config;
    _aiProvider = cfg.provider;
    _syncProviderFields(_aiProvider);
    _macUrlCtrl.text = widget.state.macServerUrl;
  }

  List<String> _modelsFor(String provider) =>
      _dynamicModels[provider] ?? kAiProviders[provider]!.models;

  void _syncProviderFields(String provider) {
    final cfg = widget.state.aiService.config;
    final meta = kAiProviders[provider]!;
    final models = _modelsFor(provider);
    final savedModel = cfg.models[provider] ?? meta.defaultModel;
    if (models.contains(savedModel)) {
      _aiModel = savedModel;
      _customModelMode = false;
      _customModelCtrl.text = '';
    } else {
      _aiModel = '__custom__';
      _customModelMode = true;
      _customModelCtrl.text = savedModel;
    }
    _baseUrlCtrl.text = cfg.baseUrls[provider] ?? meta.defaultBaseUrl;
    _apiKeyCtrl.text = cfg.keys[provider] ?? '';
  }

  @override
  void dispose() {
    _customModelCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _macUrlCtrl.dispose();
    super.dispose();
  }

  AiConfigState _buildUpdatedAiConfig() {
    final prev = widget.state.aiService.config;
    final keys = Map<String, String>.from(prev.keys);
    final models = Map<String, String>.from(prev.models);
    final baseUrls = Map<String, String>.from(prev.baseUrls);

    final chosenModel = _customModelMode
        ? _customModelCtrl.text.trim()
        : _aiModel;
    if (chosenModel.isNotEmpty) {
      models[_aiProvider] = chosenModel;
    }
    keys[_aiProvider] = _apiKeyCtrl.text.trim();
    if (kAiProviders[_aiProvider]!.requiresBaseUrl) {
      baseUrls[_aiProvider] = _baseUrlCtrl.text.trim();
    }

    return AiConfigState(
      provider: _aiProvider,
      temperature: prev.temperature,
      keys: keys,
      models: models,
      baseUrls: baseUrls,
    );
  }

  Future<void> _saveAi() async {
    final next = _buildUpdatedAiConfig();
    await widget.state.saveAiConfig(next);
    setState(() {
      _aiStatusOk = true;
      _aiStatusMsg = 'AI settings saved on this device.';
    });
  }

  Future<void> _testAi() async {
    setState(() {
      _testingAi = true;
      _aiStatusMsg = 'Testing connection…';
      _aiStatusOk = true;
    });
    try {
      final next = _buildUpdatedAiConfig();
      await widget.state.saveAiConfig(next);
      final msg = await widget.state.aiService.testConnection(next);
      if (mounted) {
        setState(() {
          _aiStatusOk = true;
          _aiStatusMsg = msg;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _aiStatusOk = false;
          _aiStatusMsg = e.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _testingAi = false);
    }
  }

  Future<void> _fetchModels() async {
    setState(() {
      _fetchingModels = true;
      _aiStatusMsg = 'Fetching available models…';
      _aiStatusOk = true;
    });
    try {
      final next = _buildUpdatedAiConfig();
      final fetched = await widget.state.aiService.fetchAvailableModels(next);
      if (mounted && fetched.isNotEmpty) {
        setState(() {
          _dynamicModels[_aiProvider] = fetched;
          if (!fetched.contains(_aiModel) && !_customModelMode) {
            _aiModel = fetched.first;
          }
          _aiStatusOk = true;
          _aiStatusMsg = 'Loaded ${fetched.length} models.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _aiStatusOk = false;
          _aiStatusMsg = e.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  Future<void> _editProfileDialog() async {
    final p = widget.state.profile ?? StudentProfile();
    final nameCtrl = TextEditingController(text: p.name);
    final srnCtrl = TextEditingController(text: p.srn);
    final prnCtrl = TextEditingController(text: p.prn);
    final semCtrl = TextEditingController(text: p.semester);
    final secCtrl = TextEditingController(text: p.section);
    final branchCtrl = TextEditingController(text: p.branch);
    final campusCtrl = TextEditingController(text: p.campus);
    final emailCtrl = TextEditingController(text: p.email);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.state.theme.bgCard,
        title: const Text('Edit Student Profile'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full Name')),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: TextField(controller: srnCtrl, decoration: const InputDecoration(labelText: 'SRN'))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: prnCtrl, decoration: const InputDecoration(labelText: 'PRN'))),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: TextField(controller: semCtrl, decoration: const InputDecoration(labelText: 'Semester'))),
                  const SizedBox(height: 8),
                  Expanded(child: TextField(controller: secCtrl, decoration: const InputDecoration(labelText: 'Section'))),
                ],
              ),
              const SizedBox(height: 8),
              TextField(controller: branchCtrl, decoration: const InputDecoration(labelText: 'Branch')),
              const SizedBox(height: 8),
              TextField(controller: campusCtrl, decoration: const InputDecoration(labelText: 'Campus')),
              const SizedBox(height: 8),
              TextField(controller: emailCtrl, decoration: const InputDecoration(labelText: 'Email')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );

    if (ok == true) {
      await widget.state.saveProfile(StudentProfile(
        name: nameCtrl.text.trim(),
        srn: srnCtrl.text.trim(),
        prn: prnCtrl.text.trim(),
        semester: semCtrl.text.trim(),
        section: secCtrl.text.trim(),
        branch: branchCtrl.text.trim(),
        campus: campusCtrl.text.trim(),
        email: emailCtrl.text.trim(),
        authProvider: p.authProvider,
      ));
    }

    for (final c in [nameCtrl, srnCtrl, prnCtrl, semCtrl, secCtrl, branchCtrl, campusCtrl, emailCtrl]) {
      c.dispose();
    }
  }

  Future<void> _syncFromMac() async {
    final url = _macUrlCtrl.text.trim();
    setState(() {
      _syncingMac = true;
      _macStatus = url.isEmpty ? 'Searching for Better PESU on Wi-Fi…' : 'Connecting…';
    });
    try {
      final res = await widget.state.syncFromMacServer(
        url,
        onStatus: (st) {
          if (mounted) setState(() => _macStatus = st);
        },
      );
      if (mounted) {
        _macUrlCtrl.text = widget.state.macServerUrl;
        setState(() => _macStatus =
            'Two-way merge complete! Downloaded ${res.downloaded} PDF(s), uploaded ${res.uploaded} PDF(s) (${res.totalPdfs} total).');
      }
    } catch (e) {
      if (mounted) setState(() => _macStatus = 'Mac sync error: $e');
    } finally {
      if (mounted) setState(() => _syncingMac = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final t = s.theme;
    final meta = kAiProviders[_aiProvider]!;
    final p = s.profile;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // 1. AI ASSISTANT & API KEYS CARD
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome, color: t.accent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('AI Slides Assistant & API Keys',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.textMain)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Choose Gemini, Claude, GPT, or any OpenAI-compatible API key to ask questions across all your slides.',
                  style: TextStyle(fontSize: 12, color: t.textSubtle),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('settings_ai_prov_$_aiProvider'),
                  initialValue: _aiProvider,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'AI Provider'),
                  items: kAiProviders.values
                      .map((m) => DropdownMenuItem(value: m.id, child: Text(m.label)))
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      _aiProvider = v;
                      _syncProviderFields(v);
                      _aiStatusMsg = null;
                    });
                  },
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('settings_ai_model_${_aiProvider}_${_aiModel}_${_modelsFor(_aiProvider).length}'),
                        initialValue: _customModelMode ? '__custom__' : _aiModel,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Model'),
                        items: [
                          ..._modelsFor(_aiProvider).map((m) => DropdownMenuItem(value: m, child: Text(m))),
                          const DropdownMenuItem(value: '__custom__', child: Text('Custom model…')),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setState(() {
                            _aiModel = v;
                            _customModelMode = (v == '__custom__');
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _fetchingModels ? null : _fetchModels,
                      child: Text(_fetchingModels ? '…' : 'Refresh'),
                    ),
                  ],
                ),
                if (_customModelMode) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _customModelCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Custom Model ID',
                      hintText: 'e.g. gemini-3.1-pro-preview or gpt-5.4',
                    ),
                  ),
                ],
                if (meta.requiresBaseUrl) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _baseUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Base URL (OpenAI-Compatible)',
                      hintText: 'https://api.groq.com/openai/v1',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: meta.presets.map((pr) {
                      return ActionChip(
                        label: Text(pr.name, style: const TextStyle(fontSize: 11)),
                        onPressed: () {
                          setState(() {
                            _baseUrlCtrl.text = pr.baseUrl;
                            if (meta.models.contains(pr.model)) {
                              _aiModel = pr.model;
                              _customModelMode = false;
                            } else {
                              _aiModel = '__custom__';
                              _customModelMode = true;
                              _customModelCtrl.text = pr.model;
                            }
                          });
                        },
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _apiKeyCtrl,
                  obscureText: !_showKey,
                  decoration: InputDecoration(
                    labelText: 'API Key',
                    hintText: meta.keyPlaceholder,
                    suffixIcon: IconButton(
                      icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility, size: 18),
                      onPressed: () => setState(() => _showKey = !_showKey),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(meta.help, style: TextStyle(fontSize: 11, color: t.textDim)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(onPressed: _saveAi, child: const Text('Save AI Settings')),
                    OutlinedButton(
                      onPressed: _testingAi ? null : _testAi,
                      child: Text(_testingAi ? 'Testing…' : 'Test Connection'),
                    ),
                    if (_apiKeyCtrl.text.isNotEmpty)
                      TextButton(
                        onPressed: () async {
                          _apiKeyCtrl.clear();
                          await _saveAi();
                        },
                        child: const Text('Remove Key', style: TextStyle(color: BetterThemeTokens.dangerText)),
                      ),
                  ],
                ),
                if (_aiStatusMsg != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _aiStatusMsg!,
                    style: TextStyle(
                      fontSize: 12,
                      color: _aiStatusOk ? BetterThemeTokens.safeText : BetterThemeTokens.dangerText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 2. PESU ACADEMY ACCOUNT & PROFILE
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('PESU Academy Account',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.textMain)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: (s.isAuthenticated ? BetterThemeTokens.safe : BetterThemeTokens.warn)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        s.isAuthenticated ? 'Connected' : (p != null ? 'Offline' : 'Not Connected'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: s.isAuthenticated ? BetterThemeTokens.safeText : BetterThemeTokens.warnText,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (p != null && p.name.isNotEmpty) ...[
                  Text(p.name, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.textMain)),
                  Text(
                    'SRN: ${p.srn.isEmpty ? '–' : p.srn} · PRN: ${p.prn.isEmpty ? '–' : p.prn}\n'
                    '${p.branch} · ${p.semester} ${p.section}\n${p.campus}',
                    style: TextStyle(fontSize: 12, color: t.textSubtle),
                  ),
                ] else
                  Text('Sign in to sync slides, attendance, timetable, and ISA marks.',
                      style: TextStyle(fontSize: 12.5, color: t.textSubtle)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: () => showPesuLoginDialog(context, s),
                      child: Text(s.isAuthenticated ? 'Reconnect' : 'Connect PESU'),
                    ),
                    OutlinedButton(
                      onPressed: _editProfileDialog,
                      child: const Text('✎ Edit Profile'),
                    ),
                    OutlinedButton(
                      onPressed: _syncingAll
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.of(context);
                              setState(() => _syncingAll = true);
                              try {
                                await s.syncAllAcademicData();
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('Attendance, timetable & ISA marks synced!')),
                                );
                              } catch (e) {
                                messenger.showSnackBar(SnackBar(content: Text('$e')));
                              } finally {
                                if (mounted) setState(() => _syncingAll = false);
                              }
                            },
                      child: Text(_syncingAll ? 'Syncing…' : '↻ Sync Academic Data'),
                    ),
                    if (s.isAuthenticated || p != null)
                      TextButton(
                        onPressed: s.logoutPesu,
                        child: const Text('Log Out', style: TextStyle(color: BetterThemeTokens.dangerText)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 3. APPEARANCE PICKER (DARK / LIGHT)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Appearance',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.textMain)),
                const SizedBox(height: 10),
                ...kAppThemes.values.map((th) {
                  final active = s.themeId == th.id;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: th.bgApp,
                      child: CircleAvatar(radius: 7, backgroundColor: th.accent),
                    ),
                    title: Text(th.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(th.description, style: TextStyle(fontSize: 11.5, color: t.textDim)),
                    trailing: active ? Icon(Icons.check_circle, color: t.accent) : null,
                    onTap: () => s.setTheme(th.id),
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 4. MAC COMPANION SYNC & SLIDE TOOLS
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Two-Way Mac ↔ Phone Wi-Fi Sync',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.textMain)),
                const SizedBox(height: 4),
                Text(
                  'Merge assignments, pinned pages, sticky notes, ISA marks, attendance, AI keys, and PDF slides across Mac & iPhone over Wi-Fi. Leave URL blank to auto-find your Mac.',
                  style: TextStyle(fontSize: 12, color: t.textSubtle),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _macUrlCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Mac URL (optional auto-find)',
                          hintText: 'http://192.168.1.X:5055',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _syncingMac ? null : _syncFromMac,
                      child: Text(_syncingMac ? 'Syncing…' : 'Sync Both'),
                    ),
                  ],
                ),
                if (_macStatus.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(_macStatus, style: TextStyle(fontSize: 11.5, color: t.textSubtle)),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _mergingPdfs
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.of(context);
                              setState(() => _mergingPdfs = true);
                              try {
                                final res = await s.mergeAllUnitPdfs();
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text('Merged ${res.unitsMerged} / ${res.unitsProcessed} unit PDFs.'),
                                  ),
                                );
                              } finally {
                                if (mounted) setState(() => _mergingPdfs = false);
                              }
                            },
                      icon: const Icon(Icons.picture_as_pdf, size: 16),
                      label: Text(_mergingPdfs ? 'Merging…' : 'Combine Unit PDFs'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final res = await s.indexSlidesForAi(force: true);
                        messenger.showSnackBar(
                          SnackBar(content: Text('Indexed ${res.filesIndexed} PDFs (${res.pagesWithText} pages).')),
                        );
                      },
                      icon: const Icon(Icons.manage_search, size: 16),
                      label: const Text('Rebuild AI Slide Index'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
