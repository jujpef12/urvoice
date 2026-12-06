import 'package:flutter_test/flutter_test.dart';
import 'package:urvoice/whisper.dart';

void main() {
  test('model catalog has the expected offline models', () {
    expect(whisperModelCatalog.length, 5);
    final tiny = modelInfoForId('tiny');
    expect(tiny.fileName, 'ggml-tiny.bin');
    expect(tiny.sizeBytes, 77691713);
    expect(tiny.url,
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin');
    expect(modelInfoForId('base').sizeLabel, '141 MB');
    expect(modelInfoForId('unknown').id, 'base'); // fallback
  });

  test('transcription result survives a JSON round trip', () {
    final original = TranscriptionResult(
      text: 'আমি বাংলায় কথা বলছি',
      language: 'bn',
      modelId: 'tiny',
      modelName: 'Tiny',
      recordingSeconds: 4.5,
      processingSeconds: 1.2,
      timestamp: DateTime.utc(2026, 12, 6, 14, 0, 0),
    );
    final restored =
        TranscriptionResult.fromJson(original.toJson());
    expect(restored.text, 'আমি বাংলায় কথা বলছি');
    expect(restored.language, 'bn');
    expect(restored.recordingSeconds, 4.5);
    expect(restored.processingSeconds, 1.2);
  });

  test('illegal-instruction exit code is recognised', () {
    // The exact code the user saw on his PC: whisper-cli built with
    // AVX2 crashes with STATUS_ILLEGAL_INSTRUCTION (0xC000001D) on a
    // processor without AVX2. The app must detect this and fall back
    // to the compatible engine instead of showing a bare exit code.
    expect(isIllegalInstructionExitCode(-1073741795), isTrue);
    expect(isIllegalInstructionExitCode(0), isFalse);
    expect(isIllegalInstructionExitCode(1), isFalse);
    expect(isIllegalInstructionExitCode(-1073741515), isFalse);
  });
}
