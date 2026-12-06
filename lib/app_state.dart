import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:record/record.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'recorder.dart';
import 'store.dart';
import 'text_insert.dart';
import 'whisper.dart';

enum RecordingState {
  idle,
  initializing,
  recording,
  paused,
  stopping,
  processing,
  transcribing,
  done,
  error,
}

extension RecordingStateLabel on RecordingState {
  String get label {
    switch (this) {
      case RecordingState.idle:
        return 'Ready';
      case RecordingState.initializing:
        return 'Starting microphone…';
      case RecordingState.recording:
        return 'Recording…';
      case RecordingState.paused:
        return 'Paused';
      case RecordingState.stopping:
        return 'Stopping…';
      case RecordingState.processing:
        return 'Processing audio…';
      case RecordingState.transcribing:
        return 'Transcribing…';
      case RecordingState.done:
        return 'Transcription complete';
      case RecordingState.error:
        return 'Error';
    }
  }
}

// ------------------------------------------------------------------
// Live dictation: continuous speech, cut into short segments that are
// transcribed one after another and typed at the cursor as they finish.
// Whisper itself is not a streaming engine, so segments are the honest
// way to get "speak and it keeps writing" with a fully offline engine.
// ------------------------------------------------------------------

/// Microphone level below this counts as silence (0.0..1.0, from real
/// input amplitude; ~-48 dBFS).
const double liveSilenceLevel = 0.10;

/// Silence lasting this long ends the current segment.
const double liveSilenceCutSeconds = 1.2;

/// A segment is never cut before this long (avoids one-word fragments).
const double liveMinSegmentSeconds = 2.0;

/// A segment is always cut by this long, even mid-sentence, so words
/// keep flowing instead of waiting for a pause.
const double liveMaxSegmentSeconds = 8.0;

/// A segment whose loudest moment stays below this had no real speech
/// in it — it is discarded, never transcribed (Whisper can hallucinate
/// words out of pure silence/noise).
const double liveMinSpeechLevel = 0.10;

/// Should the current live segment be cut now?
bool shouldCutSegment({
  required double segmentSeconds,
  required double silentSeconds,
}) {
  if (segmentSeconds < liveMinSegmentSeconds) return false;
  if (silentSeconds >= liveSilenceCutSeconds) return true;
  return segmentSeconds >= liveMaxSegmentSeconds;
}

/// True when a segment contains no real speech.
bool isSilentSegment(double maxLevel) => maxLevel < liveMinSpeechLevel;

/// Appends one transcribed chunk to the running live transcript.
String joinLiveTranscript(String existing, String addition) {
  final a = existing.trim();
  final b = addition.trim();
  if (a.isEmpty) return b;
  if (b.isEmpty) return a;
  return '$a $b';
}

/// Central app state: recording, transcription, microphones, models,
/// history, settings and the floating widget.
class AppState extends ChangeNotifier with WindowListener {
  AppState({
    required this.settings,
    required this.historyStore,
  })  : _recorder = AudioRecorderService(),
        _engine = WhisperEngine(),
        _models = ModelManager();

  final SettingsStore settings;
  final HistoryStore historyStore;
  final AudioRecorderService _recorder;
  final WhisperEngine _engine;
  final ModelManager _models;

  // ---- recording / transcription ----
  RecordingState state = RecordingState.idle;
  String statusMessage = 'Ready — press the microphone to start.';
  String? errorMessage;

  double micLevel = 0.0;
  double elapsedSeconds = 0.0;
  double transcribeProgress = 0.0;

  String transcript = '';
  TranscriptionResult? lastResult;
  String? _lastWavPath;
  double _lastRecordingSeconds = 0;

  Timer? _elapsedTimer;
  Stopwatch? _recordingStopwatch;
  StreamSubscription<double>? _levelSub;

  // ---- microphones ----
  List<InputDevice> microphones = [];
  String? micStatus;

  // ---- engine / models ----
  String? whisperExePath;
  String? whisperCompatExePath;
  bool engineAvailable = false;
  /// Engine that produced the last transcription: 'fast' | 'compat' | ''.
  String engineInUse = '';
  List<File> installedModels = [];
  int installedModelsBytes = 0;
  bool modelsLoading = false;

  /// Human-readable engine status for the Models tab.
  String get engineVariantDescription {
    final variant = settings.engineVariant;
    final compat = whisperCompatExePath != null;
    final inUse = engineInUse.isEmpty
        ? 'not used yet'
        : engineInUse == 'compat'
            ? 'compatible engine'
            : 'fast engine';
    switch (variant) {
      case 'compat':
        return 'Using the compatible engine (older PCs). Engine in use: $inUse.';
      case 'fast':
        return 'Using the fast engine only (needs a modern processor). Engine in use: $inUse.';
      default:
        return 'Auto — fast engine, compatible fallback'
            '${compat ? '' : ' (compatible engine not bundled)'}'
            '. Engine in use: $inUse.';
    }
  }

  // ---- history ----
  List<TranscriptionResult> history = [];

  // ---- live dictation ----
  bool liveMode = false;
  String liveTranscript = '';
  final List<_LiveSegment> _liveQueue = [];
  bool _liveProcessing = false;
  bool _liveStopping = false;
  bool _liveStopFailed = false;
  bool _cuttingSegment = false;
  Stopwatch? _segmentStopwatch;
  DateTime? _lastLoudAt;
  double _segmentMaxLevel = 0;
  double _liveTotalRecordingSeconds = 0;
  double _liveTotalProcessingSeconds = 0;
  int _liveFailedSegments = 0;
  Future<void>? _liveDrainFuture;

  bool get isLive => liveMode;

  // ---- floating widget ----
  bool compactMode = false;
  bool hotkeysAvailable = false;
  String? hotkeyMessage;

  bool get isBusy =>
      state == RecordingState.initializing ||
      state == RecordingState.stopping ||
      state == RecordingState.processing ||
      state == RecordingState.transcribing;

  bool get canRecord =>
      state == RecordingState.idle ||
      state == RecordingState.done ||
      state == RecordingState.error;

  Future<void> init() async {
    windowManager.addListener(this);
    _levelSub = _recorder.levelController.stream.listen((level) {
      micLevel = level;
      // Live dictation: watch for pauses. A pause ends the current
      // segment so its words can be transcribed and typed right away.
      if (liveMode && state == RecordingState.recording) {
        if (level > _segmentMaxLevel) _segmentMaxLevel = level;
        final now = DateTime.now();
        if (level >= liveSilenceLevel) {
          _lastLoudAt = now;
        } else if (_lastLoudAt != null && !_cuttingSegment) {
          final segmentSeconds =
              (_segmentStopwatch?.elapsedMilliseconds ?? 0) / 1000.0;
          final silentSeconds =
              now.difference(_lastLoudAt!).inMilliseconds / 1000.0;
          if (shouldCutSegment(
            segmentSeconds: segmentSeconds,
            silentSeconds: silentSeconds,
          )) {
            unawaited(_cutSegment());
          }
        }
      }
      notifyListeners();
    });
    await refreshMicrophones();
    await refreshEngine();
    await refreshModels();
    await refreshHistory();
    await _registerHotkeys();
    TextInserter.startTracking();
    if (settings.autoCleanupTemp) {
      unawaited(cleanupTempRecordings());
    }
    if (settings.compactOnStart) {
      await setCompactMode(true);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    TextInserter.stopTracking();
    _elapsedTimer?.cancel();
    _levelSub?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------
  // Microphones
  // ------------------------------------------------------------------
  Future<void> refreshMicrophones() async {
    try {
      microphones = await _recorder.listMicrophones();
      if (microphones.isEmpty) {
        micStatus = 'No microphone found. Please connect a microphone.';
      } else {
        micStatus =
            '${microphones.length} microphone(s) found. Using ${selectedMicLabel()}.';
      }
    } catch (e) {
      microphones = [];
      micStatus = 'Could not list microphones: $e';
    }
    notifyListeners();
  }

  String selectedMicLabel() {
    if (settings.micId.isEmpty) return 'System default';
    final match = microphones.where((m) => m.id == settings.micId);
    if (match.isNotEmpty) return match.first.label;
    if (settings.micLabel.isNotEmpty) {
      return '${settings.micLabel} (unavailable)';
    }
    return 'System default';
  }

  Future<void> selectMicrophone(String deviceId, String label) async {
    settings.micId = deviceId;
    settings.micLabel = label;
    micStatus = 'Microphone set to $label.';
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Engine + models
  // ------------------------------------------------------------------
  Future<void> refreshEngine() async {
    final customPath =
        settings.whisperExePath.isEmpty ? null : settings.whisperExePath;
    final fast = await _engine.locateExecutable(customPath: customPath);
    whisperCompatExePath =
        await _engine.locateCompatibleExecutable(customPath: customPath);
    // Pick the engine per the user's variant setting.
    switch (settings.engineVariant) {
      case 'compat':
        whisperExePath = whisperCompatExePath ?? fast;
        break;
      case 'fast':
        whisperExePath = fast ?? whisperCompatExePath;
        break;
      default: // 'auto'
        whisperExePath = fast ?? whisperCompatExePath;
    }
    engineAvailable = whisperExePath != null;
    notifyListeners();
  }

  Future<void> refreshModels() async {
    modelsLoading = true;
    notifyListeners();
    final dir = settings.modelDir.isEmpty ? null : settings.modelDir;
    installedModels = await _models.installedModels(customDir: dir);
    installedModelsBytes =
        await _models.installedModelsTotalBytes(customDir: dir);
    modelsLoading = false;
    notifyListeners();
  }

  bool isModelInstalled(String fileName) {
    return installedModels.any(
        (f) => f.path.toLowerCase().endsWith(fileName.toLowerCase()));
  }

  Future<String?> activeModelPath() async {
    final info = modelInfoForId(settings.modelId);
    final dir = settings.modelDir.isEmpty ? null : settings.modelDir;
    return _models.resolveModelPath(info.fileName, customDir: dir);
  }

  // ------------------------------------------------------------------
  // History
  // ------------------------------------------------------------------
  Future<void> refreshHistory() async {
    history = await historyStore.readAll();
    notifyListeners();
  }

  Future<void> deleteHistoryAt(int index) async {
    await historyStore.removeAt(index);
    await refreshHistory();
  }

  Future<void> clearHistory() async {
    await historyStore.clear();
    await refreshHistory();
  }

  Future<void> updateHistoryAt(int index, String newText) async {
    if (index < 0 || index >= history.length) return;
    final old = history[index];
    final updated = TranscriptionResult(
      text: newText,
      language: old.language,
      modelId: old.modelId,
      modelName: old.modelName,
      recordingSeconds: old.recordingSeconds,
      processingSeconds: old.processingSeconds,
      timestamp: old.timestamp,
    );
    await historyStore.update(index, updated);
    await refreshHistory();
  }

  // ------------------------------------------------------------------
  // Recording
  // ------------------------------------------------------------------
  /// Starts dictation in the mode the user picked: live (continuous —
  /// speak and words appear where the cursor is) or single (record
  /// once, then transcribe).
  Future<void> startDictation() async {
    if (!canRecord) return;
    if (settings.dictationMode == 'live') {
      await startLiveDictation();
    } else {
      await startRecording();
    }
  }

  /// Toggles recording: stops whatever is running, otherwise starts
  /// dictation in the picked mode. Used by the record button, the
  /// floating bubble and the global hotkey.
  Future<void> toggleRecording() async {
    if (state == RecordingState.recording ||
        state == RecordingState.paused) {
      await stopRecording();
    } else if (canRecord) {
      await startDictation();
    }
  }

  Future<void> startRecording() async {
    if (!canRecord) return;
    _setState(RecordingState.initializing,
        'Starting microphone…');
    errorMessage = null;
    transcript = '';
    lastResult = null;
    transcribeProgress = 0;

    try {
      final ok = await _recorder.hasPermission();
      if (!ok) {
        throw Exception(
            'Microphone access was denied. Allow microphone access in Windows Settings → Privacy → Microphone, then try again.');
      }
      if (microphones.isEmpty) await refreshMicrophones();
      if (microphones.isEmpty) {
        throw Exception(
            'No microphone found. Please connect a microphone and try again.');
      }
      final deviceId =
          settings.micId.isEmpty ? null : settings.micId;
      if (deviceId != null &&
          !microphones.any((m) => m.id == deviceId)) {
        statusMessage =
            'Saved microphone is unavailable — using system default.';
      }
      await _recorder.start(deviceId: deviceId);
      _recordingStopwatch = Stopwatch()..start();
      _elapsedTimer?.cancel();
      _elapsedTimer = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) {
          elapsedSeconds =
              (_recordingStopwatch?.elapsedMilliseconds ?? 0) / 1000.0;
          notifyListeners();
        },
      );
      _setState(RecordingState.recording,
          'Recording — speak now. ${selectedMicLabel()}');
    } catch (e) {
      _setError('Could not start recording: ${_friendlyError(e)}');
    }
  }

  Future<void> pauseRecording() async {
    if (state != RecordingState.recording) return;
    try {
      await _recorder.pause();
      _recordingStopwatch?.stop();
      _setState(RecordingState.paused, 'Paused — resume or stop.');
    } catch (e) {
      _setError('Could not pause recording: ${_friendlyError(e)}');
    }
  }

  Future<void> resumeRecording() async {
    if (state != RecordingState.paused) return;
    try {
      await _recorder.resume();
      _recordingStopwatch?.start();
      _setState(RecordingState.recording, 'Recording — speak now.');
    } catch (e) {
      _setError('Could not resume recording: ${_friendlyError(e)}');
    }
  }

  Future<void> cancelRecording() async {
    if (liveMode) {
      await cancelLiveDictation();
      return;
    }
    await _cancelSingleRecording();
  }

  Future<void> _cancelSingleRecording() async {
    if (state != RecordingState.recording &&
        state != RecordingState.paused) {
      return;
    }
    _elapsedTimer?.cancel();
    _recordingStopwatch?.stop();
    await _recorder.cancel();
    elapsedSeconds = 0;
    micLevel = 0;
    _setState(RecordingState.idle, 'Recording cancelled.');
  }

  Future<void> stopRecording() async {
    if (liveMode) {
      await stopLiveDictation();
      return;
    }
    await _stopSingleRecording();
  }

  Future<void> _stopSingleRecording() async {
    if (state != RecordingState.recording &&
        state != RecordingState.paused) {
      return;
    }
    _setState(RecordingState.stopping, 'Stopping…');
    _elapsedTimer?.cancel();
    _recordingStopwatch?.stop();
    _lastRecordingSeconds = elapsedSeconds;
    String? path;
    try {
      path = await _recorder.stop();
    } catch (e) {
      _setError('Could not stop recording: ${_friendlyError(e)}');
      return;
    }
    elapsedSeconds = 0;
    micLevel = 0;
    if (path == null) {
      _setError('Recording produced no audio file. Please try again.');
      return;
    }
    _lastWavPath = path;
    await _transcribe(path, _lastRecordingSeconds);
  }

  // ------------------------------------------------------------------
  // Live dictation (continuous)
  // ------------------------------------------------------------------
  Future<void> startLiveDictation() async {
    if (!canRecord) return;
    _setState(RecordingState.initializing, 'Starting live dictation…');
    errorMessage = null;
    transcript = '';
    liveTranscript = '';
    lastResult = null;
    transcribeProgress = 0;
    _liveQueue.clear();
    _liveStopping = false;
    _liveStopFailed = false;
    _liveFailedSegments = 0;
    _liveTotalRecordingSeconds = 0;
    _liveTotalProcessingSeconds = 0;

    try {
      final ok = await _recorder.hasPermission();
      if (!ok) {
        throw Exception(
            'Microphone access was denied. Allow microphone access in Windows Settings → Privacy → Microphone, then try again.');
      }
      if (microphones.isEmpty) await refreshMicrophones();
      if (microphones.isEmpty) {
        throw Exception(
            'No microphone found. Please connect a microphone and try again.');
      }
      liveMode = true;
      // Session timer (shown as the elapsed time); each segment has
      // its own stopwatch for the cut rules.
      _recordingStopwatch = Stopwatch()..start();
      _elapsedTimer?.cancel();
      _elapsedTimer = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) {
          elapsedSeconds =
              (_recordingStopwatch?.elapsedMilliseconds ?? 0) / 1000.0;
          notifyListeners();
        },
      );
      await _startSegment();
      _setState(RecordingState.recording,
          'Live dictation — speak, your words appear where your cursor is.');
    } catch (e) {
      liveMode = false;
      _setError('Could not start live dictation: ${_friendlyError(e)}');
    }
  }

  Future<void> _startSegment() async {
    _segmentMaxLevel = 0;
    _lastLoudAt = DateTime.now();
    _segmentStopwatch = Stopwatch()..start();
    final deviceId = settings.micId.isEmpty ? null : settings.micId;
    try {
      await _recorder.start(deviceId: deviceId);
    } catch (_) {
      // The recorder can need a beat right after a stop — retry once.
      await Future.delayed(const Duration(milliseconds: 300));
      await _recorder.start(deviceId: deviceId);
    }
  }

  /// Ends the current segment: its audio is queued for transcription
  /// while the next segment starts recording right away, so speaking
  /// never pauses for transcription.
  Future<void> _cutSegment() async {
    if (_cuttingSegment || !liveMode) return;
    if (state != RecordingState.recording) return;
    _cuttingSegment = true;
    try {
      final segmentSeconds =
          (_segmentStopwatch?.elapsedMilliseconds ?? 0) / 1000.0;
      _segmentStopwatch?.stop();
      String? path;
      try {
        path = await _recorder.stop();
      } catch (_) {
        path = null;
      }
      micLevel = 0;
      if (path != null &&
          segmentSeconds >= 1.0 &&
          !isSilentSegment(_segmentMaxLevel)) {
        _liveTotalRecordingSeconds += segmentSeconds;
        _liveQueue.add(_LiveSegment(path, segmentSeconds));
        unawaited(_processLiveQueue());
      }
      // Keep going with the next segment unless we are stopping.
      if (liveMode && !_liveStopping) {
        try {
          await _startSegment();
        } catch (_) {
          await stopLiveDictation();
        }
      }
    } finally {
      _cuttingSegment = false;
    }
  }

  /// Transcribes queued live segments strictly in order and types each
  /// finished chunk at the cursor. One bad chunk is skipped; three bad
  /// chunks in a row stop live dictation with an error.
  Future<void> _processLiveQueue() async {
    if (_liveProcessing) return;
    _liveProcessing = true;
    try {
      while (_liveQueue.isNotEmpty && liveMode) {
        final seg = _liveQueue.removeAt(0);
        try {
          final result = await _runTranscription(seg.wavPath, seg.seconds);
          _liveFailedSegments = 0;
          _liveTotalProcessingSeconds += result.processingSeconds;
          liveTranscript = joinLiveTranscript(liveTranscript, result.text);
          transcript = liveTranscript;
          lastResult = result;
          // Type this chunk where the cursor is, if enabled. The
          // transcript also accumulates in UrVoice's editor.
          if (Platform.isWindows && settings.autoInsertText && liveMode) {
            await TextInserter.typeTranscript(result.text);
          }
          notifyListeners();
        } catch (_) {
          _liveFailedSegments++;
          if (_liveFailedSegments >= 3) {
            _liveStopping = true;
            _liveStopFailed = true;
          }
        }
      }
    } finally {
      _liveProcessing = false;
    }
    // Stopping was requested (by the user or by repeated failures) —
    // finish it now that the queue is empty.
    if (_liveStopping && liveMode) {
      unawaited(stopLiveDictation());
    }
  }

  Future<void> _drainLiveQueue() async {
    while (_liveQueue.isNotEmpty || _liveProcessing || _cuttingSegment) {
      await Future.delayed(const Duration(milliseconds: 150));
    }
  }

  Future<void> stopLiveDictation() async {
    if (!liveMode) return;
    if (_liveDrainFuture != null) {
      await _liveDrainFuture;
      return;
    }
    _liveStopping = true;
    _liveDrainFuture = _stopLiveDictationImpl();
    await _liveDrainFuture;
    _liveDrainFuture = null;
  }

  Future<void> _stopLiveDictationImpl() async {
    // Cut the final segment first (state is still "recording" here).
    await _cutSegment();
    _setState(RecordingState.stopping, 'Finishing live dictation…');
    await _drainLiveQueue();
    await _finishLiveStop(failed: _liveStopFailed);
  }

  Future<void> _finishLiveStop({required bool failed}) async {
    _elapsedTimer?.cancel();
    _recordingStopwatch?.stop();
    _segmentStopwatch?.stop();
    elapsedSeconds = 0;
    micLevel = 0;
    final text = liveTranscript.trim();
    if (text.isNotEmpty && settings.historyEnabled) {
      final entry = TranscriptionResult(
        text: text,
        language: settings.language,
        modelId: settings.modelId,
        modelName: modelInfoForId(settings.modelId).displayName,
        recordingSeconds: _liveTotalRecordingSeconds,
        processingSeconds: _liveTotalProcessingSeconds,
        timestamp: DateTime.now(),
      );
      lastResult = entry;
      transcript = text;
      await historyStore.add(
        entry,
        retentionDays: settings.historyRetentionDays,
      );
      await refreshHistory();
    }
    liveMode = false;
    _liveStopping = false;
    _liveStopFailed = false;
    _liveQueue.clear();
    if (failed) {
      _setError(
          'Live dictation stopped: transcription kept failing. Check the Models tab — the speech engine or model may be missing.');
    } else if (text.isEmpty) {
      _setState(
          RecordingState.idle, 'Live dictation stopped — nothing was said.');
    } else {
      _setState(RecordingState.done,
          'Live dictation stopped — ${text.length} characters. Saved to History.');
    }
  }

  Future<void> cancelLiveDictation() async {
    if (!liveMode) return;
    _liveStopping = true;
    _elapsedTimer?.cancel();
    _recordingStopwatch?.stop();
    _segmentStopwatch?.stop();
    try {
      await _recorder.cancel();
    } catch (_) {}
    _liveQueue.clear();
    liveTranscript = '';
    transcript = '';
    lastResult = null;
    liveMode = false;
    _liveStopping = false;
    _liveStopFailed = false;
    elapsedSeconds = 0;
    micLevel = 0;
    _setState(RecordingState.idle, 'Live dictation cancelled.');
  }

  bool get hasLastRecording => _lastWavPath != null;

  Future<void> retryTranscription() async {
    if (_lastWavPath == null) return;
    await _transcribe(_lastWavPath!, _lastRecordingSeconds);
  }

  Future<void> cancelTranscription() async {
    _engine.cancel();
    _setState(RecordingState.idle, 'Transcription cancelled.');
  }

  Future<void> _transcribe(String wavPath, double recordingSeconds) async {
    _setState(RecordingState.processing, 'Processing audio…');
    try {
      _setState(RecordingState.transcribing,
          'Transcribing with ${modelInfoForId(settings.modelId).displayName}…');
      final result = await _runTranscription(wavPath, recordingSeconds);
      lastResult = result;
      transcript = result.text;
      transcribeProgress = 1.0;
      if (settings.historyEnabled) {
        await historyStore.add(
          result,
          retentionDays: settings.historyRetentionDays,
        );
        await refreshHistory();
      }
      // Type the text where the cursor was (Notepad, Word, browser…).
      // The transcript also stays in UrVoice's editor either way.
      var typed = false;
      var typeAttempted = false;
      if (Platform.isWindows &&
          settings.autoInsertText &&
          TextInserter.hasTarget) {
        typeAttempted = true;
        typed = await TextInserter.typeTranscript(result.text);
      }
      final doneMessage =
          'Done in ${result.processingSeconds.toStringAsFixed(1)}s — ${result.text.length} characters recognized.'
          '${typed ? ' Typed where your cursor was.' : ''}'
          '${typeAttempted && !typed ? ' Could not type into the other window — the text is in the editor, press Copy.' : ''}';
      _setState(RecordingState.done, doneMessage);
    } catch (e) {
      _setError('Transcription failed: ${_friendlyError(e)}');
    }
  }

  /// One transcription run against the engine (with compatible-engine
  /// fallback). Shared by single-shot recording and live dictation.
  Future<TranscriptionResult> _runTranscription(
      String wavPath, double recordingSeconds) async {
    if (!engineAvailable || whisperExePath == null) {
      await refreshEngine();
    }
    if (whisperExePath == null) {
      throw Exception(
          'Speech engine (whisper-cli) was not found. It should be installed next to UrVoice.exe — please reinstall UrVoice, or set a custom engine path in Settings.');
    }
    final modelPath = await activeModelPath();
    if (modelPath == null) {
      final info = modelInfoForId(settings.modelId);
      throw Exception(
          'Model "${info.displayName}" is not installed. Open the Models tab and download it first.');
    }
    // The compatible engine is the fallback when the fast engine
    // crashes on an older processor (illegal instruction).
    final fallbackExe =
        settings.engineVariant == 'compat' ? null : whisperCompatExePath;
    var usedCompat = whisperExePath == whisperCompatExePath;
    final result = await _engine.transcribe(
      whisperExe: whisperExePath!,
      fallbackExe: fallbackExe,
      modelFile: modelPath,
      wavPath: wavPath,
      language: settings.language,
      recordingSeconds: recordingSeconds,
      onFallback: (_) {
        usedCompat = true;
        // Remember: this PC needs the compatible engine. Next time it
        // is used directly, without crashing first.
        settings.engineVariant = 'compat';
      },
      onProgress: (p) {
        transcribeProgress = p;
        notifyListeners();
      },
    );
    engineInUse = usedCompat ? 'compat' : 'fast';
    return result;
  }

  void acceptTranscript() {
    // Transcript is already saved to history on completion.
    // Accept simply clears the editor state back to idle.
    transcript = '';
    lastResult = null;
    _setState(RecordingState.idle, 'Ready — press the microphone to start.');
  }

  void clearTranscript() {
    transcript = '';
    lastResult = null;
    if (state == RecordingState.done || state == RecordingState.error) {
      _setState(RecordingState.idle, 'Ready — press the microphone to start.');
    } else {
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // Floating widget
  // ------------------------------------------------------------------
  Future<void> setCompactMode(bool compact) async {
    compactMode = compact;
    notifyListeners();
    try {
      if (compact) {
        final pos = await _compactPosition();
        // IMPORTANT: the main window's minimum size is 720x520 — the
        // bubble can only shrink below that after lowering the minimum.
        // (This was the bug that made the "floating widget" a giant
        // black rectangle.)
        await windowManager.setMinimumSize(const Size(72, 72));
        await windowManager.setAsFrameless();
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setSize(const Size(72, 72));
        await windowManager.setPosition(pos);
        await windowManager.setSkipTaskbar(false);
      } else {
        await windowManager.setMinimumSize(const Size(720, 520));
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setSize(const Size(1080, 720));
        await windowManager.center();
      }
    } catch (_) {
      // Window control is best-effort (e.g. unsupported platform).
    }
    notifyListeners();
  }

  Future<Offset> _compactPosition() async {
    try {
      if (settings.widgetX >= 0 && settings.widgetY >= 0) {
        return Offset(settings.widgetX, settings.widgetY);
      }
      final display = await screenRetriever.getPrimaryDisplay();
      final size = display.size;
      return Offset(size.width - 100, size.height - 180);
    } catch (_) {
      return const Offset(1200, 700);
    }
  }

  Future<void> toggleWidgetVisibility() async {
    try {
      if (await windowManager.isVisible()) {
        await _saveWidgetPosition();
        await windowManager.hide();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    } catch (_) {}
  }

  Future<void> _saveWidgetPosition() async {
    if (!compactMode) return;
    try {
      final pos = await windowManager.getPosition();
      settings.widgetX = pos.dx;
      settings.widgetY = pos.dy;
    } catch (_) {}
  }

  @override
  void onWindowClose() async {
    await _saveWidgetPosition();
  }

  @override
  void onWindowMove() async {
    // Keep the floating widget inside the screen while dragging.
    if (!compactMode || !settings.snapToEdge) return;
    try {
      final display = await screenRetriever.getPrimaryDisplay();
      final pos = await windowManager.getPosition();
      final size = await windowManager.getSize();
      final maxX = display.size.width - size.width;
      final maxY = display.size.height - size.height;
      final clamped = Offset(
        pos.dx.clamp(0.0, maxX < 0 ? 0.0 : maxX),
        pos.dy.clamp(0.0, maxY < 0 ? 0.0 : maxY),
      );
      if ((clamped.dx - pos.dx).abs() > 1 ||
          (clamped.dy - pos.dy).abs() > 1) {
        await windowManager.setPosition(clamped);
      }
    } catch (_) {}
  }

  // ------------------------------------------------------------------
  // Global hotkeys
  // ------------------------------------------------------------------
  HotKey? _hotKeyFor(String setting, PhysicalKeyboardKey key) {
    switch (setting) {
      case 'ctrl_shift_r':
      case 'ctrl_shift_u':
        return HotKey(key: key,
            modifiers: [HotKeyModifier.control, HotKeyModifier.shift],
            scope: HotKeyScope.system);
      case 'ctrl_alt_r':
      case 'ctrl_alt_u':
        return HotKey(key: key,
            modifiers: [HotKeyModifier.control, HotKeyModifier.alt],
            scope: HotKeyScope.system);
      case 'alt_shift_r':
      case 'alt_shift_u':
        return HotKey(key: key,
            modifiers: [HotKeyModifier.alt, HotKeyModifier.shift],
            scope: HotKeyScope.system);
      default:
        return null;
    }
  }

  Future<void> _registerHotkeys() async {
    try {
      await hotKeyManager.unregisterAll();
      final recordKey =
          _hotKeyFor(settings.recordHotkey, PhysicalKeyboardKey.keyR);
      if (recordKey != null) {
        await hotKeyManager.register(
          recordKey,
          keyDownHandler: (_) async => toggleRecording(),
        );
      }
      final toggleKey =
          _hotKeyFor(settings.toggleHotkey, PhysicalKeyboardKey.keyU);
      if (toggleKey != null) {
        await hotKeyManager.register(
          toggleKey,
          keyDownHandler: (_) async => toggleWidgetVisibility(),
        );
      }
      hotkeysAvailable = true;
      hotkeyMessage = null;
    } catch (e) {
      hotkeysAvailable = false;
      hotkeyMessage =
          'Global shortcuts could not be registered on this system: $e';
    }
    notifyListeners();
  }

  Future<void> reregisterHotkeys() async => _registerHotkeys();

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------
  void _setState(RecordingState next, String message) {
    state = next;
    statusMessage = message;
    if (next != RecordingState.error) errorMessage = null;
    notifyListeners();
  }

  void _setError(String message) {
    state = RecordingState.error;
    errorMessage = message;
    statusMessage = message;
    notifyListeners();
  }

  String _friendlyError(Object e) {
    var s = e.toString();
    if (s.startsWith('Exception: ')) s = s.substring('Exception: '.length);
    return s;
  }
}

/// One finished live-dictation segment waiting to be transcribed.
class _LiveSegment {
  _LiveSegment(this.wavPath, this.seconds);

  final String wavPath;
  final double seconds;
}
