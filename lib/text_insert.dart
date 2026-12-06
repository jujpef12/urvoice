import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Windows-only "type where my cursor is".
///
/// While UrVoice runs, this watches which window is in the foreground
/// (ignoring UrVoice's own window). After a transcription finishes, the
/// text is typed into that window with real Unicode keystrokes
/// (SendInput), exactly as if the user had typed it — in Notepad, Word,
/// a browser, anywhere. Nothing is pasted from the clipboard, and the
/// transcript also stays in UrVoice's editor.
class TextInserter {
  TextInserter._();

  static Timer? _timer;
  static int _targetHwnd = 0;
  static String _targetTitle = '';
  static int _ourHwnd = 0;
  static int _polls = 0;

  /// The window the text would be typed into, if any.
  static bool get hasTarget => _targetHwnd != 0;
  static String get targetTitle => _targetTitle;

  /// Start watching the foreground window. Windows only; no-op elsewhere.
  static void startTracking() {
    if (!Platform.isWindows) return;
    _timer ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      _poll();
    });
  }

  static void stopTracking() {
    _timer?.cancel();
    _timer = null;
  }

  static void _poll() {
    try {
      _polls++;
      // Our own window handle (same for full window and bubble).
      // Re-resolve occasionally in case it changed.
      if (_ourHwnd == 0 || _polls % 20 == 0) {
        _ourHwnd = _findOurWindow();
      }
      final fg = GetForegroundWindow();
      if (fg == 0 || fg == _ourHwnd) return;
      _targetHwnd = fg;
      _targetTitle = _windowTitle(fg);
    } catch (_) {
      // Tracking is best-effort; a failure here must never break recording.
    }
  }

  static int _findOurWindow() {
    try {
      final name = 'UrVoice — Voice to Text'.toNativeUtf16();
      final hwnd = FindWindow(nullptr, name);
      calloc.free(name);
      return hwnd;
    } catch (_) {
      return 0;
    }
  }

  static String _windowTitle(int hwnd) {
    try {
      final buf = calloc<Uint16>(256);
      final len = GetWindowText(hwnd, buf.cast<Utf16>(), 256);
      final title = len > 0 ? buf.cast<Utf16>().toDartString() : '';
      calloc.free(buf);
      return title;
    } catch (_) {
      return '';
    }
  }

  /// Brings the target window to the front and types [text] into it.
  /// Returns true when the keystrokes were sent, false otherwise
  /// (in that case the transcript stays in UrVoice's editor).
  static Future<bool> typeTranscript(String text) async {
    if (!Platform.isWindows) return false;
    if (text.isEmpty) return false;
    // Type where the cursor is RIGHT NOW: if the user is already typing
    // in another window, that window is the target. Otherwise fall back
    // to the last window they clicked into.
    final hwnd = _currentTarget();
    if (hwnd == 0) return false;
    try {
      if (!_bringToFront(hwnd)) return false;
      // Give the target window a moment to take focus.
      await Future.delayed(const Duration(milliseconds: 200));
      if (GetForegroundWindow() != hwnd) return false;
      final sent = _typeUnicode(text);
      return sent;
    } catch (_) {
      return false;
    }
  }

  /// The window to type into: the foreground window now (when it is not
  /// UrVoice itself), otherwise the last tracked window.
  static int _currentTarget() {
    try {
      final fg = GetForegroundWindow();
      if (fg != 0 && fg != _ourHwnd) {
        _targetHwnd = fg;
        _targetTitle = _windowTitle(fg);
        return fg;
      }
    } catch (_) {}
    return _targetHwnd;
  }

  static bool _bringToFront(int hwnd) {
    try {
      final curForeground = GetForegroundWindow();
      if (curForeground == hwnd) return true;
      final foreThread =
          GetWindowThreadProcessId(curForeground, nullptr);
      final ourThread = GetCurrentThreadId();
      // Attach our input to the foreground thread so Windows lets us
      // set the foreground window (foreground-lock workaround).
      if (foreThread != 0 && foreThread != ourThread) {
        AttachThreadInput(ourThread, foreThread, TRUE);
      }
      final ok = SetForegroundWindow(hwnd) != 0;
      if (foreThread != 0 && foreThread != ourThread) {
        AttachThreadInput(ourThread, foreThread, FALSE);
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Sends [text] as Unicode keystrokes (one key-down + key-up per
  /// UTF-16 code unit). Returns true when all keystrokes were accepted.
  static bool _typeUnicode(String text) {
    final units = text.codeUnits;
    if (units.isEmpty) return true;
    var sentTotal = 0;
    var offset = 0;
    // SendInput in chunks so very long transcripts stay within limits.
    const chunkInputs = 512; // inputs per SendInput call
    while (offset < units.length) {
      final take = (units.length - offset) * 2;
      final count = take > chunkInputs ? chunkInputs : take;
      final chars = count ~/ 2;
      final inputs = calloc<INPUT>(count);
      for (var i = 0; i < chars; i++) {
        final downInput = (inputs + i * 2).ref;
        downInput.type = INPUT_KEYBOARD;
        final down = downInput.Anonymous.ki;
        down.wVk = 0;
        down.wScan = units[offset + i];
        down.dwFlags = KEYEVENTF_UNICODE;
        down.time = 0;
        down.dwExtraInfo = 0;
        final upInput = (inputs + i * 2 + 1).ref;
        upInput.type = INPUT_KEYBOARD;
        final up = upInput.Anonymous.ki;
        up.wVk = 0;
        up.wScan = units[offset + i];
        up.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
        up.time = 0;
        up.dwExtraInfo = 0;
      }
      final sent = SendInput(count, inputs, sizeOf<INPUT>());
      calloc.free(inputs);
      if (sent <= 0) return sentTotal > 0 && offset >= units.length;
      sentTotal += sent;
      offset += chars;
      if (sent < count) return false;
    }
    return sentTotal > 0;
  }
}
