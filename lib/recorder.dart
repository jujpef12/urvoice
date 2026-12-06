import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Thin wrapper around the `record` package.
///
/// Records real microphone audio as 16 kHz mono 16-bit PCM WAV — exactly
/// what Whisper expects, so no conversion step is needed.
class AudioRecorderService {
  AudioRecorderService() : _recorder = AudioRecorder();

  final AudioRecorder _recorder;

  StreamSubscription<Amplitude>? _ampSub;

  /// Stream of live microphone amplitude (dBFS) while recording.
  /// Emits values 0.0 (silence) .. 1.0 (loud) derived from real input.
  final StreamController<double> levelController =
      StreamController<double>.broadcast();

  bool get isRecording => _isRecording;
  bool _isRecording = false;

  bool get isPaused => _isPaused;
  bool _isPaused = false;

  String? get currentPath => _currentPath;
  String? _currentPath;

  DateTime? get startedAt => _startedAt;
  DateTime? _startedAt;

  Future<bool> hasPermission() async {
    try {
      return await _recorder.hasPermission();
    } catch (_) {
      // Windows has no runtime mic permission prompt; treat errors as
      // "permission granted" and let start() surface real failures.
      return true;
    }
  }

  Future<List<InputDevice>> listMicrophones() async {
    try {
      return await _recorder.listInputDevices();
    } catch (e) {
      throw Exception('Could not list microphones: $e');
    }
  }

  /// Starts recording. Returns the path of the WAV file being written.
  Future<String> start({String? deviceId}) async {
    if (_isRecording) {
      throw StateError('A recording is already in progress.');
    }
    final tempDir = await getTemporaryDirectory();
    final recDir = Directory('${tempDir.path}/urvoice_rec');
    if (!await recDir.exists()) await recDir.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final path = '${recDir.path}/rec_$stamp.wav';

    InputDevice? device;
    if (deviceId != null && deviceId.isNotEmpty) {
      final devices = await _recorder.listInputDevices();
      for (final d in devices) {
        if (d.id == deviceId) {
          device = d;
          break;
        }
      }
    }

    await _recorder.start(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        device: device,
      ),
      path: path,
    );
    _currentPath = path;
    _isRecording = true;
    _isPaused = false;
    _startedAt = DateTime.now();

    // Live level meter from real microphone data.
    await _ampSub?.cancel();
    _ampSub = _recorder
        .onAmplitudeChanged(const Duration(milliseconds: 90))
        .listen((amp) {
      // Amplitude.current is dBFS (roughly -60 silence .. 0 loud).
      final level = ((amp.current + 55) / 55).clamp(0.0, 1.0);
      if (!levelController.isClosed) levelController.add(level);
    });
    return path;
  }

  Future<void> pause() async {
    if (!_isRecording || _isPaused) return;
    await _recorder.pause();
    _isPaused = true;
  }

  Future<void> resume() async {
    if (!_isRecording || !_isPaused) return;
    await _recorder.resume();
    _isPaused = false;
  }

  /// Stops and returns the recorded WAV path, or null if nothing was
  /// recorded.
  Future<String?> stop() async {
    if (!_isRecording) return null;
    await _ampSub?.cancel();
    _ampSub = null;
    final path = await _recorder.stop();
    _isRecording = false;
    _isPaused = false;
    _currentPath = null;
    _startedAt = null;
    if (!levelController.isClosed) levelController.add(0.0);
    return path;
  }

  /// Cancels the recording and deletes the partial file.
  Future<void> cancel() async {
    if (!_isRecording) return;
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      await _recorder.cancel();
    } catch (_) {
      // Fall back to stop + delete.
      try {
        await _recorder.stop();
      } catch (_) {}
    }
    _isRecording = false;
    _isPaused = false;
    if (_currentPath != null) {
      try {
        await File(_currentPath!).delete();
      } catch (_) {}
    }
    _currentPath = null;
    _startedAt = null;
    if (!levelController.isClosed) levelController.add(0.0);
  }

  Future<void> dispose() async {
    await _ampSub?.cancel();
    await levelController.close();
    await _recorder.dispose();
  }
}

/// Deletes temporary recordings older than [maxAge] (default 24h).
/// Never touches transcription history or downloaded models.
Future<void> cleanupTempRecordings({Duration maxAge = const Duration(hours: 24)}) async {
  try {
    final tempDir = await getTemporaryDirectory();
    final recDir = Directory('${tempDir.path}/urvoice_rec');
    if (!await recDir.exists()) return;
    final cutoff = DateTime.now().subtract(maxAge);
    await for (final entity in recDir.list()) {
      try {
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) await entity.delete(recursive: true);
      } catch (_) {}
    }
  } catch (_) {}
}
