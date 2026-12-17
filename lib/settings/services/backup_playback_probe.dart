import 'dart:async';

import 'package:http/http.dart' as http;

import '../../globals.dart' show db, service;
import '../../music/services/music_playability_probe.dart';
import '../../music/services/music_video_match.dart';
import '../../network/gateway_session_bridge.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/music_startup_budget.dart';
import '../../player/models/playback_recovery.dart';
import '../models/db/server.dart';
import '../models/errors/invidious_service_error.dart';
import '../models/instance_activity_preferences.dart';
import 'media_companion_probe.dart';

enum BackupProbeOutcome {
  decoded,
  inconclusive,
  audioFailed,
  metadataFailed,
  missing,
  cooldown,
  access,
  timeout,
}

typedef BackupProbeResult = ({BackupProbeOutcome outcome, Duration elapsed});

/// Test one fixed public sample, never the user's queue. No player, history,
/// source handoff, server selection or reliability ranking is involved.
Future<void> testPlaybackBackups(
  InstanceActivity activity, {
  required HttpRequestCancellation cancellation,
  required bool Function() isCurrent,
  required void Function(Server, BackupProbeResult?) onProgress,
  http.Client Function()? openClient,
}) async {
  if (activity == InstanceActivity.downloads) return;
  final source = db;
  final owner = source.forProfile(source.profileId);
  final api = service;
  final session = api.sessionRevision;
  final proxy = NetworkProxy.instance;
  final network = proxy.revision;
  final changes = InstanceActivityPreferences.revision;
  final version = changes.value;
  bool current() =>
      !cancellation.isCancelled &&
      isCurrent() &&
      identical(db, source) &&
      source.profileId == owner.profileId &&
      identical(service, api) &&
      api.sessionRevision == session &&
      !proxy.isChanging &&
      proxy.revision == network &&
      changes.value == version;
  void check() {
    if (!current()) throw const HttpRequestCancelled();
  }

  changes.addListener(cancellation.cancel);
  proxy.changes.addListener(cancellation.cancel);
  try {
    check();
    final accounts = await owner.getServers();
    check();
    final selected = accounts.where((account) => account.inUse).firstOrNull;
    final primary =
        InstanceActivityPreferences.resolvePrimary(owner, activity, selected);
    if (primary == null) return;
    final backups = InstanceActivityPreferences.resolveBackups(
        owner, activity, primary, accounts,
        allowSharedPlayback: true);
    for (final account in backups) {
      bool admitted() =>
          current() &&
          InstanceActivityPreferences.resolvePrimary(
                  owner, activity, selected) ==
              primary &&
          InstanceActivityPreferences.revalidateBackup(
                  owner, activity, primary, account,
                  allowSharedPlayback: true) ==
              account;
      if (!admitted()) throw const HttpRequestCancelled();
      onProgress(account, null);
      final watch = Stopwatch()..start();
      final request = HttpRequestCancellation();
      final release = cancellation.onCancel(request.cancel);
      final BackupProbeOutcome outcome;
      try {
        outcome = await request
            .run(() => MusicStartupBudget.speculate(() => _probe(
                  account,
                  quality: MusicStreamingQuality.forDatabase(owner),
                  isCurrent: () => !request.isCancelled && admitted(),
                  openClient: openClient,
                )))
            .timeout(const Duration(seconds: 20), onTimeout: () {
          request.cancel();
          return BackupProbeOutcome.timeout;
        });
      } finally {
        release();
      }
      if (!admitted()) throw const HttpRequestCancelled();
      onProgress(account, (outcome: outcome, elapsed: watch.elapsed));
    }
  } finally {
    changes.removeListener(cancellation.cancel);
    proxy.changes.removeListener(cancellation.cancel);
  }
}

Future<BackupProbeOutcome> _probe(
  Server account, {
  required MusicStreamingQuality quality,
  required bool Function() isCurrent,
  required http.Client Function()? openClient,
}) async {
  final api = service;
  void check() {
    if (!isCurrent()) throw const HttpRequestCancelled();
  }

  var probingAudio = false;
  try {
    check();
    if (api.musicSpeculationCooldown(account) != null) {
      return BackupProbeOutcome.cooldown;
    }
    // A test must not import or rewrite legacy credentials.
    if (NerdVpnAccess.supports(account) &&
        account.customHeaders.keys.any(NerdVpnAccess.isKeyHeader)) {
      return BackupProbeOutcome.access;
    }
    // This scoped metadata read makes one attempt on the specified account.
    // The speculation scope honors Retry-After before every redirect.
    final video = await api.getDownloadVideo(setupSampleVideoId,
        route: BackendPlayback(account), checkCurrent: check);
    check();
    if (video.videoId != setupSampleVideoId ||
        !isKnownPublicRecording(video) ||
        !automaticMusicCandidate(video)) {
      return BackupProbeOutcome.metadataFailed;
    }

    probingAudio = true;
    var failed = false;
    final opened = await probeMusicRenditions(video, account,
        quality: quality,
        isCurrent: () =>
            isCurrent() && api.musicSpeculationCooldown(account) == null,
        openClient: openClient,
        onRouteFailure: () => failed = true,
        onInstanceRetryAfter: (status, header) {
          // Match Android's fallback for a rate limit with no usable delay.
          final delay = api.retryAfterDelay(header) ??
              (status == 429 ? const Duration(seconds: 30) : null);
          if (isCurrent() && delay != null && delay > Duration.zero) {
            api.rememberMusicMediaCooldown(account, delay);
          }
        },
        // Require the native audio decoder without retaining a signed URL.
        onDecodedRendition: (_) {});
    if (opened == true) return BackupProbeOutcome.decoded;
    return failed || opened == false
        ? BackupProbeOutcome.audioFailed
        : BackupProbeOutcome.inconclusive;
  } on HttpRequestCancelled {
    rethrow;
  } on RecordingRetryCooldown {
    return BackupProbeOutcome.cooldown;
  } on TimeoutException {
    return BackupProbeOutcome.timeout;
  } catch (error) {
    if (isUnavailableMusicVideo(error)) {
      return BackupProbeOutcome.missing;
    }
    if (error is NerdVpnAccessRequired ||
        error is GatewayAuthenticationRequired ||
        error is InvidiousServiceError &&
            (error.isGatewayAccessFailure || error.isAuthenticationFailure)) {
      return BackupProbeOutcome.access;
    }
    return probingAudio
        ? BackupProbeOutcome.inconclusive
        : BackupProbeOutcome.metadataFailed;
  }
}
