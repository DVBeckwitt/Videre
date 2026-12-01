import '../../music/services/cached_music.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../models/music_offline_policy.dart';

/// An upcoming selection belongs to the queue's account even when a different
/// account supplies the transfer. Older jobs bound both roles to one account.
bool matchesMusicQueueDownloadOwner(
    IDbClient library, MusicOfflinePolicy? policy, Server legacySource) {
  final request = policy?.queueRequest;
  if (request == null) return policy?.queueAccountId == null;
  final id = policy?.queueAccountId;
  final queueOwner = id == null ? legacySource : library.getAccount(id);
  return queueOwner != null &&
      queueOwner.profileId == library.profileId &&
      cachedMusicOwner(queueOwner) == request.sourceOwner;
}
