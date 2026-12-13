import 'dart:async';

import '../../service.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../videos/services/watch_history.dart';
import '../models/subscription.dart';

/// Discover upload sources only when the account feed endpoint itself fails.
/// Follow and channel reads must stay on the account that owned that request.
Future<List<String>> accountFeedFallbackChannels({
  required Service api,
  required Server server,
  required Object feedError,
  required Future<void> Function() checkCurrent,
}) async {
  if (!hasHistoryAccount(server) || !canUseAccountFeedFallback(feedError)) {
    throw feedError;
  }
  await checkCurrent();
  final recent = api.savedFeedRoster(server, recent: true);
  if (recent != null) return recent;
  final ({List<Subscription> follows, int rawCount}) result;
  try {
    result = await api.getAccountFollows(
        server: server, beforeRequest: checkCurrent);
  } on InvidiousServiceError catch (error) {
    if (!error.allowsAlternateFeedEndpoint) rethrow;
    await checkCurrent();
    final saved = api.savedFeedRoster(server, recent: false);
    if (saved != null) return saved;
    rethrow;
  } on TimeoutException {
    await checkCurrent();
    final saved = api.savedFeedRoster(server, recent: false);
    if (saved != null) return saved;
    rethrow;
  } on FormatException {
    throw feedError;
  }
  await checkCurrent();
  final channels = {
    for (final follow in result.follows)
      if (Service.canSearchChannel(follow.authorId)) follow.authorId,
  };
  if (channels.isEmpty && result.rawCount > 0) throw feedError;
  return channels.toList();
}

bool canUseAccountFeedFallback(Object error) {
  return error is TimeoutException ||
      error is FormatException ||
      (error is InvidiousServiceError && error.allowsAlternateFeedEndpoint);
}
