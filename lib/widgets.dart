import 'package:flutter/material.dart';

import 'app_state.dart';

/// Makes the [AppState] available down the widget tree.
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
      : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found in widget tree');
    return scope!.notifier!;
  }
}

/// Real-time microphone level meter driven by actual input amplitude.
/// Shows a row of bars that light up with the voice — never fake data.
class LevelMeter extends StatelessWidget {
  const LevelMeter({super.key, required this.level, this.height = 46});

  /// 0.0 (silence) .. 1.0 (loud), from the live microphone.
  final double level;
  final double height;

  @override
  Widget build(BuildContext context) {
    const bars = 28;
    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(bars, (i) {
          // Pseudo-waveform: each bar's height follows the live level
          // with a fixed per-bar weight so the shape looks like audio.
          final weight = 0.35 + 0.65 * (((i * 37) % 10) / 10);
          final h = (4 + level * weight * (height - 8)).clamp(4.0, height);
          final active = level * weight > 0.12;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 90),
                height: h,
                decoration: BoxDecoration(
                  color: active
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// Big round microphone button. Color + icon follow the recording state.
class RecordButton extends StatelessWidget {
  const RecordButton({super.key, required this.state, required this.onTap});

  final RecordingState state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRecording = state == RecordingState.recording;
    final isPaused = state == RecordingState.paused;
    final busy = state == RecordingState.initializing ||
        state == RecordingState.stopping ||
        state == RecordingState.processing ||
        state == RecordingState.transcribing;

    final Color color;
    final IconData icon;
    if (isRecording) {
      color = Colors.red;
      icon = Icons.stop;
    } else if (isPaused) {
      color = Colors.orange;
      icon = Icons.play_arrow;
    } else if (busy) {
      color = theme.colorScheme.primary;
      icon = Icons.hourglass_top;
    } else if (state == RecordingState.error) {
      color = Colors.red;
      icon = Icons.mic;
    } else {
      color = theme.colorScheme.primary;
      icon = Icons.mic;
    }

    return GestureDetector(
      onTap: busy ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        width: 96,
        height: 96,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: 0.16),
          border: Border.all(color: color, width: 2.5),
          boxShadow: isRecording
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.35),
                    blurRadius: 24,
                    spreadRadius: 4,
                  ),
                ]
              : null,
        ),
        child: busy
            ? Padding(
                padding: const EdgeInsets.all(28),
                child: CircularProgressIndicator(
                  color: color,
                  strokeWidth: 3,
                ),
              )
            : Icon(icon, size: 44, color: color),
      ),
    );
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.state});

  final RecordingState state;

  @override
  Widget build(BuildContext context) {
    final Color color;
    switch (state) {
      case RecordingState.recording:
        color = Colors.red;
        break;
      case RecordingState.paused:
        color = Colors.orange;
        break;
      case RecordingState.error:
        color = Colors.red;
        break;
      case RecordingState.done:
        color = Colors.green;
        break;
      case RecordingState.transcribing:
      case RecordingState.processing:
      case RecordingState.initializing:
      case RecordingState.stopping:
        color = Colors.blue;
        break;
      case RecordingState.idle:
        color = Colors.grey;
        break;
    }
    return Chip(
      label: Text(state.label),
      avatar: CircleAvatar(backgroundColor: color, radius: 6),
      visualDensity: VisualDensity.compact,
    );
  }
}

String formatDuration(double seconds) {
  final total = seconds.round();
  final m = total ~/ 60;
  final s = total % 60;
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

String languageLabel(String code) {
  switch (code) {
    case 'bn':
      return 'বাংলা (Bengali)';
    case 'en':
      return 'English';
    default:
      return 'Auto-detect';
  }
}
