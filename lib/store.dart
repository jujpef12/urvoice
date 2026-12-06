import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'whisper.dart';

/// Persistent user settings (SharedPreferences).
class SettingsStore {
  SettingsStore(this._prefs);

  final SharedPreferences _prefs;

  static Future<SettingsStore> load() async {
    final prefs = await SharedPreferences.getInstance();
    // v1.0.1: the show/hide widget shortcut changed from Ctrl+Shift+U
    // to Ctrl+Alt+U. Users who never changed it get the new default.
    if (prefs.getString('toggleHotkey') == 'ctrl_shift_u') {
      await prefs.setString('toggleHotkey', 'ctrl_alt_u');
    }
    return SettingsStore(prefs);
  }

  // Language: 'bn' | 'en' | 'auto'
  String get language => _prefs.getString('language') ?? 'auto';
  set language(String v) => _prefs.setString('language', v);

  // Active model id: 'tiny' | 'base' | 'small' | 'medium' | 'large-v3'
  String get modelId => _prefs.getString('modelId') ?? 'tiny';
  set modelId(String v) => _prefs.setString('modelId', v);

  // Selected microphone device id (empty = system default)
  String get micId => _prefs.getString('micId') ?? '';
  set micId(String v) => _prefs.setString('micId', v);

  String get micLabel => _prefs.getString('micLabel') ?? '';
  set micLabel(String v) => _prefs.setString('micLabel', v);

  // Prefer offline recognition (always true for now — no online provider
  // is configured, and audio is never sent anywhere).
  bool get preferOffline => _prefs.getBool('preferOffline') ?? true;
  set preferOffline(bool v) => _prefs.setBool('preferOffline', v);

  bool get historyEnabled => _prefs.getBool('historyEnabled') ?? true;
  set historyEnabled(bool v) => _prefs.setBool('historyEnabled', v);

  /// Keep history for this many days (0 = keep forever).
  int get historyRetentionDays => _prefs.getInt('historyRetentionDays') ?? 30;
  set historyRetentionDays(int v) =>
      _prefs.setInt('historyRetentionDays', v);

  bool get autoCleanupTemp => _prefs.getBool('autoCleanupTemp') ?? true;
  set autoCleanupTemp(bool v) => _prefs.setBool('autoCleanupTemp', v);

  // 'dark' | 'light' | 'system'
  String get themeMode => _prefs.getString('themeMode') ?? 'dark';
  set themeMode(String v) => _prefs.setString('themeMode', v);

  // Floating widget
  bool get compactOnStart => _prefs.getBool('compactOnStart') ?? false;
  set compactOnStart(bool v) => _prefs.setBool('compactOnStart', v);

  bool get snapToEdge => _prefs.getBool('snapToEdge') ?? true;
  set snapToEdge(bool v) => _prefs.setBool('snapToEdge', v);

  double get widgetX => _prefs.getDouble('widgetX') ?? -1;
  set widgetX(double v) => _prefs.setDouble('widgetX', v);
  double get widgetY => _prefs.getDouble('widgetY') ?? -1;
  set widgetY(double v) => _prefs.setDouble('widgetY', v);

  // Global hotkeys: 'ctrl_shift_r' | 'ctrl_alt_r' | 'alt_shift_r' | 'off'
  String get recordHotkey => _prefs.getString('recordHotkey') ?? 'ctrl_shift_r';
  set recordHotkey(String v) => _prefs.setString('recordHotkey', v);

  // Show/hide the floating bubble. Default Ctrl+Alt+U (v1.0.1).
  String get toggleHotkey => _prefs.getString('toggleHotkey') ?? 'ctrl_alt_u';
  set toggleHotkey(String v) => _prefs.setString('toggleHotkey', v);

  // Type the finished transcript into the window where the cursor was
  // (Notepad, Word, browser…). Off keeps text only inside UrVoice.
  bool get autoInsertText => _prefs.getBool('autoInsertText') ?? true;
  set autoInsertText(bool v) => _prefs.setBool('autoInsertText', v);

  // Speech engine variant: 'auto' | 'fast' | 'compat'.
  // 'auto' uses the fast (AVX2) engine and falls back to the compatible
  // engine when the PC's processor does not support it.
  String get engineVariant => _prefs.getString('engineVariant') ?? 'auto';
  set engineVariant(String v) => _prefs.setString('engineVariant', v);

  // Dictation mode: 'live' (continuous — speak, words appear where the
  // cursor is) or 'single' (record once, then transcribe).
  String get dictationMode => _prefs.getString('dictationMode') ?? 'live';
  set dictationMode(String v) => _prefs.setString('dictationMode', v);

  // Custom model storage folder (empty = default Documents/UrVoice/models)
  String get modelDir => _prefs.getString('modelDir') ?? '';
  set modelDir(String v) => _prefs.setString('modelDir', v);

  // Custom whisper-cli path (empty = auto-detect next to the exe)
  String get whisperExePath => _prefs.getString('whisperExePath') ?? '';
  set whisperExePath(String v) => _prefs.setString('whisperExePath', v);
}

/// Transcription history stored as a JSON file in the app documents
/// folder. Raw audio recordings are never kept — only text.
class HistoryStore {
  HistoryStore._(this._file);

  final File _file;

  static Future<HistoryStore> load() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/UrVoice');
    if (!await dir.exists()) await dir.create(recursive: true);
    return HistoryStore._(File('${dir.path}/history.json'));
  }

  Future<List<TranscriptionResult>> readAll() async {
    try {
      if (!await _file.exists()) return [];
      final raw = await _file.readAsString(encoding: utf8);
      final list = jsonDecode(raw) as List;
      return list
          .map((e) => TranscriptionResult.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> add(TranscriptionResult item, {int retentionDays = 30}) async {
    final all = await readAll();
    all.insert(0, item);
    if (retentionDays > 0) {
      final cutoff = DateTime.now().subtract(Duration(days: retentionDays));
      all.removeWhere((e) => e.timestamp.isBefore(cutoff));
    }
    final trimmed = all.take(200).toList();
    await _write(trimmed);
  }

  Future<void> update(int index, TranscriptionResult item) async {
    final all = await readAll();
    if (index < 0 || index >= all.length) return;
    all[index] = item;
    await _write(all);
  }

  Future<void> removeAt(int index) async {
    final all = await readAll();
    if (index < 0 || index >= all.length) return;
    all.removeAt(index);
    await _write(all);
  }

  Future<void> clear() async {
    await _write([]);
  }

  Future<void> _write(List<TranscriptionResult> items) async {
    final raw = jsonEncode(items.map((e) => e.toJson()).toList());
    await _file.writeAsString(raw, encoding: utf8);
  }
}
