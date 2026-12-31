import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A private pipe to the bundled Flow engine. Only one batch may be in flight.
class RecommendationWorker {
  RecommendationWorker(this.directory);

  final Directory directory;
  Process? _process;
  StreamIterator<String>? _lines;
  Timer? _idle;
  Future<void> _pending = Future.value();

  Future<Map<String, dynamic>> evaluate(Map<String, Object?> request) {
    final result = _pending.then((_) => _evaluate(request));
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Map<String, dynamic>> _evaluate(Map<String, Object?> request) async {
    _idle?.cancel();
    try {
      if (_process == null) {
        final java = Platform.isWindows ? 'java.exe' : 'java';
        final process = await Process.start(
          '${directory.path}/runtime/bin/$java',
          [
            '-Xmx384m',
            '-XX:+UseSerialGC',
            '-jar',
            '${directory.path}/videre-recommendations.jar',
          ],
          includeParentEnvironment: false,
          environment: const {'LANG': 'C.UTF-8'},
        );
        _process = process;
        process.stderr.drain<void>().ignore();
        process.stdin.done.ignore();
        _lines = StreamIterator(
          process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
      }
      final response = await _exchange(request).timeout(
        const Duration(seconds: 30),
      );
      _idle = Timer(const Duration(minutes: 1), _stop);
      return response;
    } on RecommendationFailure {
      _stop();
      rethrow;
    } on Exception {
      _stop();
      throw const RecommendationFailure('recommendation_failed');
    }
  }

  Future<Map<String, dynamic>> _exchange(Map<String, Object?> request) async {
    final lines = _lines!;
    final input = _process!.stdin;
    input.add(utf8.encode('${jsonEncode(request)}\n'));
    await input.flush();
    if (!await lines.moveNext()) {
      throw const FormatException('No response from recommendation engine');
    }
    final response = jsonDecode(lines.current);
    if (response is Map &&
        response['error'] == 'invalid_recommendation_input') {
      throw const RecommendationFailure('invalid_recommendation_input');
    }
    if (response is! Map<String, dynamic> ||
        response['domain'] != request['domain'] ||
        response['schemaVersion'] != 1) {
      throw const RecommendationFailure('recommendation_failed');
    }
    return response;
  }

  Future<void> close() => _pending.then((_) => _stop());

  void _stop() {
    _idle?.cancel();
    _lines?.cancel().ignore();
    _lines = null;
    _process?.stdin.close().ignore();
    _process?.kill();
    _process = null;
  }
}

class RecommendationFailure implements Exception {
  const RecommendationFailure(this.code);

  final String code;
}
