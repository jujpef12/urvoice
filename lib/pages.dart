import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'whisper.dart';
import 'widgets.dart';

// ======================================================================
// HOME / TRANSCRIBE
// ======================================================================

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _editorController = TextEditingController();
  TranscriptionResult? _seenResult;

  @override
  void dispose() {
    _editorController.dispose();
    super.dispose();
  }

  void _syncEditor(AppState app) {
    if (app.lastResult != null && app.lastResult != _seenResult) {
      _seenResult = app.lastResult;
      final text = app.transcript;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editorController.text != text) {
          _editorController.text = text;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        _syncEditor(app);
        final state = app.state;
        final isRecording = state == RecordingState.recording;
        final isPaused = state == RecordingState.paused;
        final isTranscribing = state == RecordingState.transcribing ||
            state == RecordingState.processing;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  StatusChip(state: app.state),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      app.statusMessage,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
              if (app.errorMessage != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: Colors.red.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.error_outline, color: Colors.red),
                      const SizedBox(width: 8),
                      Expanded(child: Text(app.errorMessage!)),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),
              // Microphone selector
              Row(
                children: [
                  const Icon(Icons.mic, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: app.settings.micId.isEmpty
                          ? ''
                          : (app.microphones.any(
                                  (m) => m.id == app.settings.micId)
                              ? app.settings.micId
                              : ''),
                      items: [
                        const DropdownMenuItem(
                            value: '', child: Text('System default microphone')),
                        ...app.microphones.map(
                          (m) => DropdownMenuItem(
                              value: m.id, child: Text(m.label)),
                        ),
                      ],
                      onChanged: (v) async {
                        if (v == null) return;
                        final label = v.isEmpty
                            ? ''
                            : app.microphones
                                .firstWhere((m) => m.id == v)
                                .label;
                        await app.selectMicrophone(v, label);
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh microphones',
                    icon: const Icon(Icons.refresh),
                    onPressed: app.refreshMicrophones,
                  ),
                ],
              ),
              if (app.micStatus != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    app.micStatus!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 16),
              Center(
                child: Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Live dictation'),
                      selected: app.settings.dictationMode == 'live',
                      onSelected: app.canRecord
                          ? (_) => setState(
                              () => app.settings.dictationMode = 'live')
                          : null,
                    ),
                    ChoiceChip(
                      label: const Text('Single recording'),
                      selected: app.settings.dictationMode == 'single',
                      onSelected: app.canRecord
                          ? (_) => setState(
                              () => app.settings.dictationMode = 'single')
                          : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Center(
                child: Text(
                  app.settings.dictationMode == 'live'
                      ? 'Speak once — words keep appearing where your cursor is'
                      : 'Record once, stop, then get the transcription',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: RecordButton(
                  state: state,
                  onTap: app.toggleRecording,
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: Text(
                  formatDuration(app.elapsedSeconds),
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ),
              const SizedBox(height: 8),
              LevelMeter(level: isRecording ? app.micLevel : 0.0),
              const SizedBox(height: 4),
              Center(
                child: Text(
                  isRecording
                      ? (app.isLive
                          ? 'Live — your words appear where your cursor is'
                          : 'Listening… speak Bengali, English or mixed')
                      : isPaused
                          ? 'Paused'
                          : 'Microphone level',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  if (isRecording && !app.isLive)
                    FilledButton.icon(
                      onPressed: app.pauseRecording,
                      icon: const Icon(Icons.pause),
                      label: const Text('Pause'),
                    ),
                  if (isPaused && !app.isLive)
                    FilledButton.icon(
                      onPressed: app.resumeRecording,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Resume'),
                    ),
                  if (isRecording || isPaused) ...[
                    FilledButton.icon(
                      onPressed: app.stopRecording,
                      icon: const Icon(Icons.stop),
                      label: Text(app.isLive
                          ? 'Stop live dictation'
                          : 'Stop & Transcribe'),
                    ),
                    OutlinedButton.icon(
                      onPressed: app.cancelRecording,
                      icon: const Icon(Icons.close),
                      label: const Text('Cancel'),
                    ),
                  ],
                  if (isTranscribing)
                    OutlinedButton.icon(
                      onPressed: app.cancelTranscription,
                      icon: const Icon(Icons.close),
                      label: const Text('Cancel transcription'),
                    ),
                ],
              ),
              if (isTranscribing) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: app.transcribeProgress > 0
                      ? app.transcribeProgress
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  app.transcribeProgress > 0
                      ? 'Transcribing… ${(app.transcribeProgress * 100).round()}%'
                      : 'Transcribing…',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 20),
              const Divider(),
              Row(
                children: [
                  Text('Transcript',
                      style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  if (app.lastResult != null)
                    Text(
                      '${languageLabel(app.lastResult!.language)} • '
                      '${app.lastResult!.modelName} • '
                      '${app.lastResult!.recordingSeconds.toStringAsFixed(1)}s audio • '
                      '${app.lastResult!.processingSeconds.toStringAsFixed(1)}s',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _editorController,
                maxLines: 8,
                minLines: 5,
                decoration: InputDecoration(
                  hintText: app.lastResult == null
                      ? 'Your transcription will appear here after you record and stop.'
                      : 'Edit the recognized text…',
                  border: const OutlineInputBorder(),
                ),
                onChanged: (v) => app.transcript = v,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _editorController.text.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(ClipboardData(
                                text: _editorController.text));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text('Copied to clipboard')),
                              );
                            }
                          },
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _editorController.text.isEmpty
                        ? null
                        : () {
                            _editorController.clear();
                            app.clearTranscript();
                          },
                    icon: const Icon(Icons.clear),
                    label: const Text('Clear'),
                  ),
                  OutlinedButton.icon(
                    onPressed: !app.hasLastRecording
                        ? null
                        : app.retryTranscription,
                    icon: const Icon(Icons.replay),
                    label: const Text('Retry transcription'),
                  ),
                  FilledButton.icon(
                    onPressed: _editorController.text.isEmpty
                        ? null
                        : () {
                            app.transcript = _editorController.text;
                            app.acceptTranscript();
                            _editorController.clear();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text(
                                      'Accepted and saved to history')),
                            );
                          },
                    icon: const Icon(Icons.check),
                    label: const Text('Accept'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                app.engineAvailable
                    ? 'Engine: local Whisper (offline) • Model: ${modelInfoForId(app.settings.modelId).displayName}'
                    : 'Engine: local Whisper not found — transcription is unavailable until whisper-cli is next to UrVoice.exe',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        );
      },
    );
  }
}

// ======================================================================
// HISTORY
// ======================================================================

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        final items = app.history
            .where((h) =>
                _query.isEmpty ||
                h.text.toLowerCase().contains(_query.toLowerCase()))
            .toList();
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: 'Search history…',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: app.history.isEmpty
                        ? null
                        : () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (c) => AlertDialog(
                                title: const Text('Clear all history?'),
                                content: const Text(
                                    'This deletes all saved transcriptions. This cannot be undone.'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(c, false),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(c, true),
                                    child: const Text('Clear all'),
                                  ),
                                ],
                              ),
                            );
                            if (ok == true) await app.clearHistory();
                          },
                    icon: const Icon(Icons.delete_sweep),
                    label: const Text('Clear all'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: items.isEmpty
                  ? const Center(
                      child: Text(
                        'No transcriptions yet.\nRecord something and it will show up here.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (context, i) {
                        final item = items[i];
                        final realIndex = app.history.indexOf(item);
                        return Card(
                          margin: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 6),
                          child: ListTile(
                            title: Text(
                              item.text,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${_formatDate(item.timestamp)} • '
                              '${languageLabel(item.language)} • '
                              '${item.modelName} • '
                              '${item.recordingSeconds.toStringAsFixed(1)}s',
                            ),
                            trailing: IconButton(
                              tooltip: 'Delete',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () =>
                                  app.deleteHistoryAt(realIndex),
                            ),
                            onTap: () => _showDetail(context, app, realIndex),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  String _formatDate(DateTime d) {
    final dd = d.day.toString().padLeft(2, '0');
    final mm = d.month.toString().padLeft(2, '0');
    final hh = d.hour.toString().padLeft(2, '0');
    final min = d.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${d.year} $hh:$min';
  }

  Future<void> _showDetail(
      BuildContext context, AppState app, int index) async {
    final item = app.history[index];
    final controller = TextEditingController(text: item.text);
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(_formatDate(item.timestamp)),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${languageLabel(item.language)} • ${item.modelName} • '
                '${item.recordingSeconds.toStringAsFixed(1)}s audio • '
                'processed in ${item.processingSeconds.toStringAsFixed(1)}s',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                maxLines: 10,
                minLines: 4,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                  ClipboardData(text: controller.text));
              if (!context.mounted) return;
              Navigator.pop(c);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied to clipboard')),
              );
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy'),
          ),
          TextButton.icon(
            onPressed: () async {
              await app.updateHistoryAt(index, controller.text);
              if (context.mounted) Navigator.pop(c);
            },
            icon: const Icon(Icons.save),
            label: const Text('Save edits'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    controller.dispose();
  }
}

// ======================================================================
// MODELS
// ======================================================================

class ModelsPage extends StatefulWidget {
  const ModelsPage({super.key});

  @override
  State<ModelsPage> createState() => _ModelsPageState();
}

class _ModelsPageState extends State<ModelsPage> {
  final Map<String, double> _progress = {};
  final Map<String, CancelToken> _tokens = {};

  @override
  void dispose() {
    for (final t in _tokens.values) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                child: ListTile(
                  leading: Icon(
                    app.engineAvailable ? Icons.check_circle : Icons.error,
                    color: app.engineAvailable ? Colors.green : Colors.red,
                  ),
                  title: const Text('Local speech engine'),
                  subtitle: Text(
                    app.engineAvailable
                        ? 'whisper-cli found:\n${app.whisperExePath}\n${app.engineVariantDescription}'
                        : 'whisper-cli was NOT found. Transcription needs whisper-cli next to UrVoice.exe. Reinstall UrVoice or set a custom path in Settings.',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  title: const Text('Speech engine'),
                  subtitle: const Text(
                      'Auto uses the fast engine and falls back to the compatible one on older processors. '
                      'If transcription ever fails with an "illegal instruction" error, pick Compatible.'),
                  trailing: DropdownButton<String>(
                    value: app.settings.engineVariant,
                    items: const [
                      DropdownMenuItem(
                          value: 'auto', child: Text('Auto')),
                      DropdownMenuItem(
                          value: 'fast', child: Text('Fast')),
                      DropdownMenuItem(
                          value: 'compat', child: Text('Compatible')),
                    ],
                    onChanged: (v) async {
                      if (v != null) {
                        app.settings.engineVariant = v;
                        await app.refreshEngine();
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Speech models (offline, Bengali + English)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              const Text(
                'Models run fully offline on this computer. Nothing is uploaded. '
                'Download a model once, then use it without internet.',
              ),
              const SizedBox(height: 12),
              ...whisperModelCatalog.map((info) {
                final installed = app.isModelInstalled(info.fileName);
                final isActive = app.settings.modelId == info.id;
                final downloading = _progress.containsKey(info.id);
                final progress = _progress[info.id] ?? 0;
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Radio<String>(
                              value: info.id,
                              groupValue: app.settings.modelId,
                              onChanged: installed
                                  ? (v) {
                                      if (v != null) {
                                        app.settings.modelId = v;
                                        app.refreshModels();
                                      }
                                    }
                                  : null,
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${info.displayName}  •  ${info.sizeLabel}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                  Text(info.description),
                                  Text(
                                    'Best for: ${info.recommendedFor}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ],
                              ),
                            ),
                            Chip(
                              label: Text(
                                installed
                                    ? (isActive ? 'Active' : 'Installed')
                                    : 'Not installed',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            if (!installed && !downloading)
                              FilledButton.icon(
                                onPressed: () => _download(context, app, info),
                                icon: const Icon(Icons.download),
                                label: const Text('Download'),
                              ),
                            if (downloading) ...[
                              Expanded(
                                child: LinearProgressIndicator(
                                    value: progress),
                              ),
                              const SizedBox(width: 8),
                              Text('${(progress * 100).round()}%'),
                              IconButton(
                                tooltip: 'Cancel download',
                                icon: const Icon(Icons.close),
                                onPressed: () {
                                  _tokens[info.id]?.cancel();
                                },
                              ),
                            ],
                            if (installed)
                              OutlinedButton.icon(
                                onPressed: () => _delete(context, app, info),
                                icon: const Icon(Icons.delete_outline),
                                label: const Text('Delete'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.storage),
                  title: const Text('Model storage'),
                  subtitle: Text(
                    'Installed models use ${_formatBytes(app.installedModelsBytes)}.\n'
                    'Folder: ${app.settings.modelDir.isEmpty ? '(default) Documents/UrVoice/models' : app.settings.modelDir}',
                  ),
                  trailing: TextButton(
                    onPressed: () async {
                      final dir =
                          await FilePicker.platform.getDirectoryPath();
                      if (dir != null) {
                        app.settings.modelDir = dir;
                        await app.refreshModels();
                      }
                    },
                    child: const Text('Change folder'),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    return '$bytes B';
  }

  Future<void> _download(
      BuildContext context, AppState app, WhisperModelInfo info) async {
    final token = CancelToken();
    setState(() {
      _tokens[info.id] = token;
      _progress[info.id] = 0;
    });
    try {
      final manager = ModelManager();
      await manager.downloadModel(
        info,
        customDir: app.settings.modelDir.isEmpty
            ? null
            : app.settings.modelDir,
        onProgress: (received, total) {
          if (total > 0) {
            setState(() => _progress[info.id] = received / total);
          }
        },
        cancelToken: token,
      );
      await app.refreshModels();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${info.displayName} model installed.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      setState(() {
        _progress.remove(info.id);
        _tokens.remove(info.id);
      });
    }
  }

  Future<void> _delete(
      BuildContext context, AppState app, WhisperModelInfo info) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${info.displayName} model?'),
        content: const Text(
            'The model file will be removed. You can download it again later.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final manager = ModelManager();
      final path = await manager.resolveModelPath(
        info.fileName,
        customDir:
            app.settings.modelDir.isEmpty ? null : app.settings.modelDir,
      );
      if (path != null) await manager.deleteModel(File(path));
      if (app.settings.modelId == info.id) {
        app.settings.modelId = 'tiny';
      }
      await app.refreshModels();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }
}

// ======================================================================
// SETTINGS
// ======================================================================

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.settings;
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _section(context, 'Language', [
                ListTile(
                  title: const Text('Recognition language'),
                  subtitle: const Text(
                      'Bengali, English, or let the engine detect it. Mixed Bengali-English speech works best with Auto-detect.'),
                  trailing: DropdownButton<String>(
                    value: s.language,
                    items: const [
                      DropdownMenuItem(
                          value: 'auto', child: Text('Auto-detect')),
                      DropdownMenuItem(
                          value: 'bn', child: Text('বাংলা (Bengali)')),
                      DropdownMenuItem(
                          value: 'en', child: Text('English')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => s.language = v);
                      }
                    },
                  ),
                ),
              ]),
              _section(context, 'Recognition', [
                ListTile(
                  title: const Text('Active model'),
                  subtitle: const Text('Change or download models in the Models tab.'),
                  trailing: DropdownButton<String>(
                    value: s.modelId,
                    items: whisperModelCatalog
                        .map((m) => DropdownMenuItem(
                            value: m.id, child: Text(m.displayName)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => s.modelId = v);
                        app.refreshModels();
                      }
                    },
                  ),
                ),
                SwitchListTile(
                  title: const Text('Prefer offline recognition'),
                  subtitle: const Text(
                      'UrVoice only uses the local Whisper engine. Audio is never sent to any server.'),
                  value: s.preferOffline,
                  onChanged: (v) => setState(() => s.preferOffline = v),
                ),
                ListTile(
                  title: const Text('Speech engine path (optional)'),
                  subtitle: Text(s.whisperExePath.isEmpty
                      ? 'Auto-detected next to UrVoice.exe'
                      : s.whisperExePath),
                  trailing: TextButton(
                    onPressed: () async {
                      final res = await FilePicker.platform.pickFiles(
                        type: FileType.custom,
                        allowedExtensions: ['exe'],
                      );
                      if (res != null && res.files.single.path != null) {
                        setState(() =>
                            s.whisperExePath = res.files.single.path!);
                        await app.refreshEngine();
                      }
                    },
                    child: const Text('Browse'),
                  ),
                ),
              ]),
              _section(context, 'Microphone', [
                ListTile(
                  title: const Text('Selected microphone'),
                  subtitle: Text(app.selectedMicLabel()),
                  trailing: DropdownButton<String>(
                    value: s.micId.isEmpty
                        ? ''
                        : (app.microphones
                                .any((m) => m.id == s.micId)
                            ? s.micId
                            : ''),
                    items: [
                      const DropdownMenuItem(
                          value: '', child: Text('System default')),
                      ...app.microphones.map((m) => DropdownMenuItem(
                          value: m.id, child: Text(m.label))),
                    ],
                    onChanged: (v) async {
                      if (v == null) return;
                      final label = v.isEmpty
                          ? ''
                          : app.microphones
                              .firstWhere((m) => m.id == v)
                              .label;
                      await app.selectMicrophone(v, label);
                      setState(() {});
                    },
                  ),
                ),
                if (app.micStatus != null)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Text(app.micStatus!,
                        style: Theme.of(context).textTheme.bodySmall),
                  ),
              ]),
              _section(context, 'Audio', [
                const ListTile(
                  title: Text('Recording format'),
                  subtitle: Text(
                      '16 kHz mono 16-bit PCM WAV — exactly what Whisper needs. No quality loss from conversion.'),
                ),
              ]),
              _section(context, 'History', [
                SwitchListTile(
                  title: const Text('Save transcription history'),
                  subtitle: const Text(
                      'Only text is saved. Raw audio recordings are never kept.'),
                  value: s.historyEnabled,
                  onChanged: (v) => setState(() => s.historyEnabled = v),
                ),
                ListTile(
                  title: const Text('Keep history for'),
                  trailing: DropdownButton<int>(
                    value: s.historyRetentionDays,
                    items: const [
                      DropdownMenuItem(value: 7, child: Text('7 days')),
                      DropdownMenuItem(value: 30, child: Text('30 days')),
                      DropdownMenuItem(value: 90, child: Text('90 days')),
                      DropdownMenuItem(value: 0, child: Text('Forever')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => s.historyRetentionDays = v);
                      }
                    },
                  ),
                ),
                SwitchListTile(
                  title: const Text('Auto-clean temporary recordings'),
                  subtitle: const Text(
                      'Temporary audio files are deleted after 24 hours.'),
                  value: s.autoCleanupTemp,
                  onChanged: (v) => setState(() => s.autoCleanupTemp = v),
                ),
              ]),
              _section(context, 'Appearance', [
                ListTile(
                  title: const Text('Theme'),
                  trailing: DropdownButton<String>(
                    value: s.themeMode,
                    items: const [
                      DropdownMenuItem(value: 'dark', child: Text('Dark')),
                      DropdownMenuItem(value: 'light', child: Text('Light')),
                      DropdownMenuItem(
                          value: 'system', child: Text('System')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => s.themeMode = v);
                    },
                  ),
                ),
              ]),
              _section(context, 'Floating widget', [
                const ListTile(
                  title: Text('A small mic bubble'),
                  subtitle: Text(
                      'The widget is just a small round mic icon that floats above other windows. '
                      'Click it to start/stop recording, double-click it to open the full window, '
                      'and press Ctrl+Alt+U to show or hide it.'),
                ),
                SwitchListTile(
                  title: const Text('Start in floating widget mode'),
                  value: s.compactOnStart,
                  onChanged: (v) => setState(() => s.compactOnStart = v),
                ),
                SwitchListTile(
                  title: const Text('Keep widget inside the screen'),
                  subtitle: const Text(
                      'Prevents the floating widget from being dragged off-screen.'),
                  value: s.snapToEdge,
                  onChanged: (v) => setState(() => s.snapToEdge = v),
                ),
                ListTile(
                  title: const Text('Widget mode'),
                  subtitle: Text(app.compactMode
                      ? 'Floating widget is active'
                      : 'Full window is active'),
                  trailing: FilledButton(
                    onPressed: () =>
                        app.setCompactMode(!app.compactMode),
                    child: Text(app.compactMode
                        ? 'Expand to full window'
                        : 'Switch to floating widget'),
                  ),
                ),
              ]),
              _section(context, 'Dictation mode', [
                ListTile(
                  title: const Text('How recording works'),
                  subtitle: const Text(
                      'Live dictation: speak once and words keep appearing where your cursor is, in short chunks. '
                      'Single recording: record once, stop, then get the whole transcription.'),
                  trailing: DropdownButton<String>(
                    value: s.dictationMode,
                    items: const [
                      DropdownMenuItem(
                          value: 'live', child: Text('Live')),
                      DropdownMenuItem(
                          value: 'single', child: Text('Single')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => s.dictationMode = v);
                    },
                  ),
                ),
              ]),
              _section(context, 'Voice typing', [
                SwitchListTile(
                  title: const Text('Type the text where my cursor is'),
                  subtitle: const Text(
                      'After transcription, UrVoice types the text into the window where your cursor was — '
                      'Notepad, Word, your browser, anywhere. Turn off to keep the text only inside UrVoice.'),
                  value: s.autoInsertText,
                  onChanged: (v) => setState(() => s.autoInsertText = v),
                ),
              ]),
              _section(context, 'Keyboard shortcuts', [
                ListTile(
                  title: const Text('Start / stop recording'),
                  trailing: DropdownButton<String>(
                    value: s.recordHotkey,
                    items: const [
                      DropdownMenuItem(
                          value: 'ctrl_shift_r',
                          child: Text('Ctrl + Shift + R')),
                      DropdownMenuItem(
                          value: 'ctrl_alt_r',
                          child: Text('Ctrl + Alt + R')),
                      DropdownMenuItem(
                          value: 'alt_shift_r',
                          child: Text('Alt + Shift + R')),
                      DropdownMenuItem(value: 'off', child: Text('Off')),
                    ],
                    onChanged: (v) async {
                      if (v != null) {
                        setState(() => s.recordHotkey = v);
                        await app.reregisterHotkeys();
                      }
                    },
                  ),
                ),
                ListTile(
                  title: const Text('Show / hide widget'),
                  trailing: DropdownButton<String>(
                    value: s.toggleHotkey,
                    items: const [
                      DropdownMenuItem(
                          value: 'ctrl_shift_u',
                          child: Text('Ctrl + Shift + U')),
                      DropdownMenuItem(
                          value: 'ctrl_alt_u',
                          child: Text('Ctrl + Alt + U')),
                      DropdownMenuItem(
                          value: 'alt_shift_u',
                          child: Text('Alt + Shift + U')),
                      DropdownMenuItem(value: 'off', child: Text('Off')),
                    ],
                    onChanged: (v) async {
                      if (v != null) {
                        setState(() => s.toggleHotkey = v);
                        await app.reregisterHotkeys();
                      }
                    },
                  ),
                ),
                if (!app.hotkeysAvailable && app.hotkeyMessage != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 4),
                    child: Text(app.hotkeyMessage!,
                        style: const TextStyle(color: Colors.orange)),
                  ),
              ]),
              _section(context, 'Privacy', [
                const ListTile(
                  title: Text('Your audio stays on this computer'),
                  subtitle: Text(
                      'UrVoice uses a local Whisper model. Recordings are processed offline, never uploaded, and temporary audio is deleted automatically. History stores text only.'),
                ),
              ]),
              _section(context, 'About', [
                const ListTile(
                  title: Text('UrVoice 1.0.2'),
                  subtitle: Text(
                      'Offline AI voice-to-text for Windows.\nEngine: whisper.cpp (local Whisper) • Languages: Bengali, English, auto-detect'),
                ),
              ]),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }

  Widget _section(
      BuildContext context, String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Text(title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                  )),
        ),
        Card(child: Column(children: children)),
      ],
    );
  }
}

// ======================================================================
// FLOATING WIDGET (tiny mic bubble, 72x72)
// ======================================================================

/// A small round mic bubble that floats above all other windows.
/// Single click: start/stop recording. Double-click: open the full
/// UrVoice window. Ctrl+Alt+U shows/hides the bubble. The bubble is the
/// whole window (72x72) — no text, no level meter, just the mic.
class FloatingPill extends StatelessWidget {
  const FloatingPill({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        final state = app.state;
        final isRecording = state == RecordingState.recording;
        final isPaused = state == RecordingState.paused;
        final busy = state == RecordingState.initializing ||
            state == RecordingState.stopping ||
            state == RecordingState.processing ||
            state == RecordingState.transcribing;

        final Color color;
        if (isRecording) {
          color = Colors.red;
        } else if (isPaused) {
          color = Colors.orange;
        } else if (state == RecordingState.error) {
          color = Colors.red;
        } else {
          color = Theme.of(context).colorScheme.primary;
        }

        return Tooltip(
          message: 'Click: speak / stop • Double-click: open UrVoice • '
              'Ctrl+Alt+U: hide bubble',
          child: GestureDetector(
            onTap: busy ? null : app.toggleRecording,
            onDoubleTap: () => app.setCompactMode(false),
            child: Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.surface,
                border: Border.all(color: color, width: 2.5),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.4),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                  if (isRecording)
                    BoxShadow(
                      color: Colors.red.withValues(alpha: 0.35),
                      blurRadius: 20,
                      spreadRadius: 2,
                    ),
                ],
              ),
              child: Center(
                child: busy
                    ? SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: color,
                        ),
                      )
                    : Icon(
                        isRecording
                            ? Icons.stop
                            : isPaused
                                ? Icons.play_arrow
                                : Icons.mic,
                        color: color,
                        size: 32,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
