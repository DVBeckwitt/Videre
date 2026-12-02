import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum TranscriptClipboardResult { copied, empty, tooLong, failed }

Future<TranscriptClipboardResult> copyTranscriptText(String text) async {
  if (text.isEmpty) return TranscriptClipboardResult.empty;
  // Android sends UTF-16 text through the shared Binder buffer.
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      text.length > 250000) {
    return TranscriptClipboardResult.tooLong;
  }
  try {
    await Clipboard.setData(ClipboardData(text: text));
    return TranscriptClipboardResult.copied;
  } on Exception {
    return TranscriptClipboardResult.failed;
  }
}
