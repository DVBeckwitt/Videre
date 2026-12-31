import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'src/recommendation_worker.dart';

/// Batched, local recommendation calculations. The caller owns durable state.
class VidereRecommendations {
  static const MethodChannel _channel = MethodChannel('videre/recommendations');
  static final _linux = RecommendationWorker(
    Directory.fromUri(File(Platform.resolvedExecutable)
        .parent
        .uri
        .resolve('lib/recommendations/')),
  );
  static bool _licensesRegistered = false;

  static void registerLicenses() {
    if (_licensesRegistered) return;
    _licensesRegistered = true;
    LicenseRegistry.addLicense(() async* {
      final notice = await rootBundle.loadString(
        'packages/videre_recommendations/assets/NOTICE.txt',
      );
      yield LicenseEntryWithLineBreaks(
        ['Flow Android Client and recommendation data contributors'],
        notice,
      );
    });
  }

  static Future<Map<String, dynamic>> evaluate(
    Map<String, Object?> request,
  ) async {
    registerLicenses();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
      try {
        return await _linux.evaluate(request);
      } on RecommendationFailure catch (error) {
        throw PlatformException(code: error.code);
      }
    }
    final result = await _channel.invokeMethod<Object?>('evaluate', request);
    if (result is! Map) {
      throw const FormatException('Invalid recommendation response');
    }
    return jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
  }
}
