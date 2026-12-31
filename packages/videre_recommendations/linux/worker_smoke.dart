import 'dart:io';

import 'package:videre_recommendations/src/recommendation_worker.dart';

Future<void> main(List<String> args) async {
  final worker = RecommendationWorker(Directory(args.single).absolute);
  const candidate = {
    'id': 'fixture',
    'title': 'Guitar melody\n吉他教学零基础入门🌙',
    'author': 'Fixture',
    'authorId': 'UCfixture',
    'artistKey': 'UCfixtureArtist',
    'artist': 'Fixture Artist',
    'durationSeconds': 240,
    'genre': 'rock',
  };
  const batch = {
    'nowMs': 1800000000000,
    'candidates': [candidate],
    'events': [
      {
        'id': 'fixture-listen',
        'type': 'listen',
        'candidate': candidate,
        'playedMs': 220000,
        'durationMs': 240000,
        'timeMs': 1800000000000,
      },
    ],
  };
  try {
    await Future.wait([
      for (final domain in ['video', 'music'])
        () async {
          final request = {...batch, 'domain': domain};
          final result = await worker.evaluate(request);
          if (result['domain'] != domain ||
              result['summary']['appliedEvents'] != 1 ||
              result['state']['domain'] != domain) {
            throw StateError('Failed to learn $domain event');
          }
          if (domain == 'video') {
            final topics = result['state']['globalVector']['topics'] as Map;
            if (!topics.containsKey('吉他') || !topics.containsKey('基础')) {
              throw StateError('Missing ICU word boundaries');
            }
          }
          final replay = await worker.evaluate({
            ...request,
            'state': result['state'],
          });
          if (replay['summary']['appliedEvents'] != 0 ||
              replay['ranked'] is! List) {
            throw StateError('Failed to replay $domain snapshot');
          }
        }(),
    ]);
    try {
      await worker.evaluate({'domain': 'unknown'});
      throw StateError('Invalid request accepted');
    } on RecommendationFailure catch (e) {
      if (e.code != 'invalid_recommendation_input') rethrow;
    }
    final recovered = await worker.evaluate({
      ...batch,
      'domain': 'video',
      'events': [],
    });
    if (recovered['ranked'].single['id'] != candidate['id']) {
      throw StateError('Failed to rank after a rejected batch');
    }
  } finally {
    await worker.close();
  }
}
