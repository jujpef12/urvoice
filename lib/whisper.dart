import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

/// One downloadable Whisper model (multilingual ggml build from the
/// official whisper.cpp Hugging Face repository).
class WhisperModelInfo {
  const WhisperModelInfo({
    required this.id,
    required this.fileName,
    required this.displayName,
    required this.sizeBytes,
    required this.description,
    required this.recommendedFor,
  });

  final String id; // 'tiny' | 'base' | 'small' | 'medium' | 'large-v3'
  final String fileName; // ggml-tiny.bin
  final String displayName;
  final int sizeBytes;
  final String description;
  final String recommendedFor;

  String get url =>
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$fileName';

  String get sizeLabel {
    if (sizeBytes >= 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

const List<WhisperModelInfo> whisperModelCatalog = [
  WhisperModelInfo(
    id: 'tiny',
    fileName: 'ggml-tiny.bin',
    displayName: 'Tiny',
    sizeBytes: 77691713,
    description: 'Fastest. Good for short commands and quick notes.',
    recommendedFor: 'Low-end PCs, quick notes',
  ),
  WhisperModelInfo(
    id: 'base',
    fileName: 'ggml-base.bin',
    displayName: 'Base',
    sizeBytes: 147951465,
    description: 'Good balance of speed and accuracy for everyday use.',
    recommendedFor: 'Most users — recommended',
  ),
  WhisperModelInfo(
    id: 'small',
    fileName: 'ggml-small.bin',
    displayName: 'Small',
    sizeBytes: 487601967,
    description: 'Noticeably more accurate, still fast on modern CPUs.',
    recommendedFor: 'Better accuracy',
  ),
  WhisperModelInfo(
    id: 'medium',
    fileName: 'ggml-medium.bin',
    displayName: 'Medium',
    sizeBytes: 1533763059,
    description: 'High accuracy. Needs a strong CPU and patience.',
    recommendedFor: 'Long, important recordings',
  ),
  WhisperModelInfo(
    id: 'large-v3',
    fileName: 'ggml-large-v3.bin',
    displayName: 'Large v3',
    sizeBytes: 3095033483,
    description: 'Best accuracy. Very slow on CPU, large download.',
    recommendedFor: 'Maximum accuracy only',
  ),
];

WhisperModelInfo modelInfoForId(String id) {
  return whisperModelCatalog.firstWhere(
    (m) => m.id == id,
    orElse: () => whisperModelCatalog[1],
  );
}

/// Result of one transcription run.
class TranscriptionResult {
  TranscriptionResult({
    required this.text,
    required this.language,
    required this.modelId,
    required this.modelName,
    required this.recordingSeconds,
    required this.processingSeconds,
    required this.timestamp,
  });

  final String text;
  final String language; // 'bn', 'en', 'auto' (as requested)
  final String modelId;
  final String modelName;
  final double recordingSeconds;
  final double processingSeconds;
  final DateTime timestamp;

  Map<String, dynamic> toJson() => {
        'text': text,
        'language': language,
        'modelId': modelId,
        'modelName': modelName,
        'recordingSeconds': recordingSeconds,
        'processingSeconds': processingSeconds,
        'timestamp': timestamp.toIso8601String(),
      };

  factory TranscriptionResult.fromJson(Map<String, dynamic> json) {
    return TranscriptionResult(
      text: json['text'] as String? ?? '',
      language: json['language'] as String? ?? 'auto',
      modelId: json['modelId'] as String? ?? 'tiny',
      modelName: json['modelName'] as String? ?? 'Tiny',
      recordingSeconds: (json['recordingSeconds'] as num? ?? 0).toDouble(),
      processingSeconds: (json['processingSeconds'] as num? ?? 0).toDouble(),
      timestamp: DateTime.tryParse(json['timestamp'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// Windows exit code for "illegal instruction" (NTSTATUS 0xC000001D).
/// A whisper-cli built with AVX2 crashes with exactly this code on a PC
/// whose processor does not support AVX2 — the speech engine never
/// starts, so there is no stderr to read.
const int illegalInstructionExitCode = -1073741795;

/// True when [code] is the illegal-instruction crash above.
bool isIllegalInstructionExitCode(int code) =>
    code == illegalInstructionExitCode;

/// Runs the bundled whisper.cpp `whisper-cli` binary as a subprocess.
/// This is genuine local, offline speech recognition — audio never
/// leaves the computer.
class WhisperEngine {
  WhisperEngine();

  Process? _process;
  bool get isRunning => _process != null;

  /// Finds whisper-cli. Search order:
  /// 1. Custom path from settings (if given).
  /// 2. Next to the UrVoice executable (bundled by the installer/CI).
  /// 3. `whisper-cli(.exe)` on PATH.
  Future<String?> locateExecutable({String? customPath}) async {
    if (customPath != null && customPath.isNotEmpty) {
      final f = File(customPath);
      if (await f.exists()) return customPath;
    }
    final exeName = Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli';
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final bundled = File('${exeDir.path}/$exeName');
      if (await bundled.exists()) return bundled.path;
      final bundledBin =
          File('${exeDir.path}/whisper-bin/$exeName');
      if (await bundledBin.exists()) return bundledBin.path;
    } catch (_) {}
    // On PATH?
    try {
      final which = Platform.isWindows ? 'where' : 'which';
      final res = await Process.run(which, [exeName]);
      final out = (res.stdout as String).trim();
      if (res.exitCode == 0 && out.isNotEmpty) {
        return out.split('\n').first.trim();
      }
    } catch (_) {}
    return null;
  }

  /// Finds the compatible whisper-cli (built without AVX/AVX2, for older
  /// processors). Bundled by CI in `whisper-bin-compat/` next to the exe.
  /// Returns null when it is not bundled (or a custom exe is in use).
  Future<String?> locateCompatibleExecutable({String? customPath}) async {
    if (customPath != null && customPath.isNotEmpty) return null;
    if (!Platform.isWindows) return null;
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final compat =
          File('${exeDir.path}/whisper-bin-compat/whisper-cli.exe');
      if (await compat.exists()) return compat.path;
    } catch (_) {}
    return null;
  }

  /// Transcribes [wavPath] (16 kHz mono WAV) with [modelFile].
  /// [language] is 'bn', 'en' or 'auto'.
  /// Calls [onProgress] with 0.0..1.0 when whisper.cpp reports progress.
  /// When [fallbackExe] is given and the main engine crashes with an
  /// illegal-instruction error (older CPU without AVX2), the transcription
  /// is automatically retried once with the compatible engine and
  /// [onFallback] is called with the engine path that worked.
  /// Throws on failure with a human-readable message.
  Future<TranscriptionResult> transcribe({
    required String whisperExe,
    required String modelFile,
    required String wavPath,
    required String language,
    required double recordingSeconds,
    String? fallbackExe,
    void Function(String exePath)? onFallback,
    void Function(double progress)? onProgress,
  }) async {
    final wav = File(wavPath);
    if (!await wav.exists() || await wav.length() < 1000) {
      throw Exception(
          'Recording is empty or too short. Please speak and try again.');
    }
    final model = File(modelFile);
    if (!await model.exists()) {
      throw Exception(
          'Speech model not found. Please download a model first (Models tab).');
    }

    final started = DateTime.now();
    await _runWithFallback(
      whisperExe: whisperExe,
      fallbackExe: fallbackExe,
      modelFile: modelFile,
      wavPath: wavPath,
      language: language,
      onProgress: onProgress,
      onFallback: onFallback,
    );
    final processingSeconds =
        DateTime.now().difference(started).inMilliseconds / 1000.0;
    // _runWithFallback leaves the output file path in _lastOutBase.
    final outFile = File('$_lastOutBase.txt');
    if (!await outFile.exists()) {
      throw Exception(
          'Speech engine finished but produced no text. Try speaking louder or closer to the microphone.');
    }
    var text = await outFile.readAsString(encoding: utf8);
    text = text.trim();
    // whisper.cpp txt output can contain a trailing blank line / markers.
    text = text.replaceAll(RegExp(r'\[.*?\]'), '').trim();
    try {
      await outFile.delete();
    } catch (_) {}
    if (text.isEmpty) {
      throw Exception(
          'No speech was recognized. The recording may be silent — please try again.');
    }

    final modelId = modelFile.contains('tiny')
        ? 'tiny'
        : modelFile.contains('base')
            ? 'base'
            : modelFile.contains('small')
                ? 'small'
                : modelFile.contains('medium')
                    ? 'medium'
                    : modelFile.contains('large')
                        ? 'large-v3'
                        : 'custom';
    final info = whisperModelCatalog
        .where((m) => m.id == modelId)
        .toList();

    return TranscriptionResult(
      text: text,
      language: language,
      modelId: modelId,
      modelName: info.isNotEmpty ? info.first.displayName : modelId,
      recordingSeconds: recordingSeconds,
      processingSeconds: processingSeconds,
      timestamp: DateTime.now(),
    );
  }

  String? _lastOutBase;

  /// Runs whisper-cli once, retrying with [fallbackExe] on an
  /// illegal-instruction crash. Returns the exe path that produced output.
  Future<String> _runWithFallback({
    required String whisperExe,
    required String? fallbackExe,
    required String modelFile,
    required String wavPath,
    required String language,
    required void Function(String exePath)? onFallback,
    required void Function(double progress)? onProgress,
  }) async {
    try {
      return await _runOnce(
        whisperExe: whisperExe,
        modelFile: modelFile,
        wavPath: wavPath,
        language: language,
        onProgress: onProgress,
      );
    } on _IllegalInstructionCrash {
      if (fallbackExe == null || fallbackExe == whisperExe) {
        throw Exception(
            'The speech engine crashed on this computer (illegal instruction). '
            'This usually means the processor is too old for the fast engine — '
            'use the compatible engine from the Models tab.');
      }
      // Older CPU: retry with the compatible engine.
      try {
        final used = await _runOnce(
          whisperExe: fallbackExe,
          modelFile: modelFile,
          wavPath: wavPath,
          language: language,
          onProgress: onProgress,
        );
        onFallback?.call(fallbackExe);
        return used;
      } on _IllegalInstructionCrash {
        throw Exception(
            'The speech engine crashed on this computer (illegal instruction), '
            'even with the compatible engine. This PC may be too old to run '
            'local speech recognition.');
      }
    }
  }

  /// One whisper-cli run. Throws [_IllegalInstructionCrash] when the
  /// process dies with the illegal-instruction exit code.
  Future<String> _runOnce({
    required String whisperExe,
    required String modelFile,
    required String wavPath,
    required String language,
    required void Function(double progress)? onProgress,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final outBase =
        '${tempDir.path}/urvoice_out_${DateTime.now().millisecondsSinceEpoch}';
    _lastOutBase = outBase;

    final args = <String>[
      '-m', modelFile,
      '-f', wavPath,
      '-l', language,
      '-otxt',
      '-of', outBase,
      '-nt', // no timestamps in the text output
      '-pp', // print progress to stderr
    ];

    late Process proc;
    try {
      proc = await Process.start(whisperExe, args, runInShell: false);
    } catch (e) {
      throw Exception('Could not start the speech engine ($e). '
          'Is whisper-cli installed next to UrVoice?');
    }
    _process = proc;

    final stderrBuf = StringBuffer();
    final progressRe = RegExp(r'progress\s*=\s*(\d+)%');
    proc.stderr.transform(utf8.decoder).listen((chunk) {
      stderrBuf.write(chunk);
      final m = progressRe.allMatches(chunk).toList();
      if (m.isNotEmpty && onProgress != null) {
        final pct = int.tryParse(m.last.group(1) ?? '') ?? 0;
        onProgress(pct / 100.0);
      }
    });
    // Drain stdout so the process never blocks on a full pipe.
    proc.stdout.drain<void>();

    final exitCode = await proc.exitCode;
    _process = null;

    if (exitCode != 0) {
      if (isIllegalInstructionExitCode(exitCode)) {
        throw _IllegalInstructionCrash();
      }
      final err = stderrBuf.toString();
      final tail = err.length > 500 ? err.substring(err.length - 500) : err;
      throw Exception(
          'Speech recognition failed (exit $exitCode). $tail'.trim());
    }
    return whisperExe;
  }

  /// Cancels a running transcription.
  void cancel() {
    try {
      _process?.kill();
    } catch (_) {}
    _process = null;
  }
}

/// Internal marker: whisper-cli died with the illegal-instruction exit
/// code (0xC000001D) — its AVX2 code cannot run on this processor.
class _IllegalInstructionCrash implements Exception {}

/// Downloads, verifies, lists and deletes Whisper models.
class ModelManager {
  ModelManager();

  final Dio _dio = Dio();

  /// Default models folder: `<Documents>/UrVoice/models`
  Future<Directory> defaultModelsDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/UrVoice/models');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Folder next to the UrVoice executable (bundled models from CI).
  Directory? bundledModelsDir() {
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final dir = Directory('${exeDir.path}/models');
      if (dir.existsSync()) return dir;
    } catch (_) {}
    return null;
  }

  /// All installed model files (user folder + bundled folder).
  Future<List<File>> installedModels({String? customDir}) async {
    final files = <File>[];
    final seen = <String>{};
    for (final dir in await _modelDirs(customDir)) {
      if (!await dir.exists()) continue;
      await for (final e in dir.list()) {
        if (e is File &&
            e.path.toLowerCase().endsWith('.bin') &&
            seen.add(e.path.toLowerCase())) {
          files.add(e);
        }
      }
    }
    return files;
  }

  Future<List<Directory>> _modelDirs(String? customDir) async {
    final dirs = <Directory>[];
    if (customDir != null && customDir.isNotEmpty) {
      dirs.add(Directory(customDir));
    } else {
      dirs.add(await defaultModelsDir());
    }
    final bundled = bundledModelsDir();
    if (bundled != null) dirs.add(bundled);
    return dirs;
  }

  /// Resolves a model file name to a full path, or null if not installed.
  Future<String?> resolveModelPath(String fileName,
      {String? customDir}) async {
    for (final dir in await _modelDirs(customDir)) {
      final f = File('${dir.path}/$fileName');
      if (await f.exists()) return f.path;
    }
    return null;
  }

  /// Downloads [info] into the models folder.
  /// [onProgress] receives (receivedBytes, totalBytes).
  /// Returns the downloaded file. Verifies size; deletes partial files.
  Future<File> downloadModel(
    WhisperModelInfo info, {
    String? customDir,
    required void Function(int received, int total) onProgress,
    required CancelToken cancelToken,
  }) async {
    final dir = customDir != null && customDir.isNotEmpty
        ? Directory(customDir)
        : await defaultModelsDir();
    if (!await dir.exists()) await dir.create(recursive: true);
    final target = File('${dir.path}/${info.fileName}');
    final tmp = File('${target.path}.part');

    try {
      await _dio.download(
        info.url,
        tmp.path,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        options: Options(
          followRedirects: true,
          headers: {'User-Agent': 'UrVoice/1.0'},
        ),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        try {
          await tmp.delete();
        } catch (_) {}
        throw Exception('Download cancelled.');
      }
      try {
        await tmp.delete();
      } catch (_) {}
      throw Exception('Model download failed: ${e.message}');
    }

    // Verify: size must match the published size. A partial or
    // corrupted download is never treated as installed.
    final actualSize = await tmp.length();
    if (actualSize != info.sizeBytes) {
      try {
        await tmp.delete();
      } catch (_) {}
      throw Exception(
          'Downloaded model is incomplete (got $actualSize bytes, expected ${info.sizeBytes}). Please retry.');
    }
    await tmp.rename(target.path);
    return target;
  }

  Future<void> deleteModel(File file) async {
    try {
      await file.delete();
    } catch (e) {
      throw Exception('Could not delete model: $e');
    }
  }

  Future<int> installedModelsTotalBytes({String? customDir}) async {
    var total = 0;
    for (final f in await installedModels(customDir: customDir)) {
      try {
        total += await f.length();
      } catch (_) {}
    }
    return total;
  }
}
