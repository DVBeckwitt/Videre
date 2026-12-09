import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../globals.dart';
import '../../network/network_proxy.dart';
import '../../network/instance_redirect_refused.dart';
import '../../network/nerdvpn_origin.dart';
import '../../player/media_source.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/playback_recovery.dart';
import '../../service.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../utils/interfaces/db.dart';
import '../models/download_source_plan.dart';
import '../states/resumable_download.dart';
import 'download_space.dart';

/// A different extractor may return the missing compatible rendition.
class DownloadFormatsUnavailable implements Exception {
  const DownloadFormatsUnavailable();
}

/// Release the queue and leave this job paused for an explicit resume.
class DownloadCooldown implements Exception {
  final DateTime retryAt;
  const DownloadCooldown(this.retryAt);
}

class DownloadRecovery {
  static const maximumAttempts = 3;
  static const _maximumWait = Duration(seconds: 10);
  static final _cooldowns = Expando<Map<String, DateTime>>();

  final Service _client;
  final IDbClient _database;
  final IDbClient _owner;
  final CancelToken _token;
  final DownloadSourcePlan? _plan;
  BackendPlayback _route;
  int _sourceIndex;

  DownloadRecovery._(this._client, this._database, this._owner, this._token,
      this._route, this._plan, this._sourceIndex);

  int get sourceIndex => _sourceIndex;
  Server get account => _route.preferredServer;

  static String _cooldownKey(Server server) {
    // Legacy NerdVPN entries could be either a 429 or an outage.
    final prefix =
        isNerdVpnUrl(server.url) ? 'download-outage' : 'download-cooldown';
    return '$prefix-${sha256.convert(utf8.encode(Uri.parse(server.url).origin))}';
  }

  static DateTime? retryAtFor(Service client, IDbClient owner, Server server) {
    final key = _cooldownKey(server);
    final memory = _cooldowns[client]?[key];
    final saved = DateTime.tryParse(owner.getSettings(key)?.value ?? '');
    final deadline = memory != null && (saved == null || memory.isAfter(saved))
        ? memory
        : saved;
    return deadline != null && deadline.isAfter(DateTime.now())
        ? deadline
        : null;
  }

  static Future<DownloadRecovery> start(
      Service client, IDbClient owner, Server account, CancelToken token,
      {DownloadSourcePlan? plan, int sourceIndex = 0}) async {
    final database = db;
    final prepared =
        await client.preparePlaybackServer(serverOverride: account);
    final recovery = DownloadRecovery._(
        client,
        database,
        owner,
        token,
        BackendPlayback(prepared, health: client.backendHealth),
        plan,
        sourceIndex);
    recovery.checkCurrent();
    return recovery;
  }

  void checkCurrent() {
    _checkScope();
    final saved = _plan == null
        ? _owner.getAccount(account.accountId)
        : _plan.accountAt(_owner, _sourceIndex);
    if (saved == null ||
        !_route.matchesConnection(saved) ||
        saved.gatewayEnabled != account.gatewayEnabled) {
      throw StateError('The download connection changed.');
    }
  }

  void _checkScope() {
    if (_token.isCancelled) throw _token.cancelError!;
    if (!identical(db, _database) ||
        db.profileId != _owner.profileId ||
        NetworkProxy.instance.isChanging) {
      throw StateError('The download connection changed.');
    }
  }

  Future<bool> _advanceInstance() async {
    final plan = _plan;
    if (plan == null) return false;
    for (var index = _sourceIndex + 1; index < plan.accounts.length; index++) {
      final saved = plan.accountAt(_owner, index);
      if (saved == null || retryAtFor(_client, _owner, saved) != null) continue;
      checkCurrent();
      final prepared =
          await _client.preparePlaybackServer(serverOverride: saved);
      checkCurrent();
      _route = BackendPlayback(prepared, health: _client.backendHealth);
      _sourceIndex = index;
      checkCurrent();
      return true;
    }
    return false;
  }

  /// Three attempts total across metadata, track discovery and transfer.
  /// A server cooldown applies to every download backend on the same origin.
  Future<T> run<T>(Future<T> Function(BackendPlayback route) operation,
      {void Function(DateTime? retryAt)? onWaiting,
      bool Function()? selectNextAudioRendition,
      bool Function(Server, Uri)? admitsCompanion,
      Future<void> Function()? onTransportFailure,
      bool Function()? canSwitchInstance,
      bool Function()? isTransferStage,
      int usedAttempts = 0,
      Future<void> Function(int sourceIndex, Server account)? onAttempt,
      Future<void> Function(int usedAttempts, int sourceIndex)?
          onFailure}) async {
    final cooldowns = _cooldowns[_client] ??= {};
    cooldowns.removeWhere((_, deadline) => !deadline.isAfter(DateTime.now()));
    var renewedExpiredUrl = false;
    for (var attempt = usedAttempts + 1;; attempt++) {
      checkCurrent();
      while (true) {
        final deadline = retryAtFor(_client, _owner, _route.server);
        if (deadline == null) break;
        final remaining = deadline.difference(DateTime.now());
        if (remaining > _maximumWait) throw DownloadCooldown(deadline);
        await _wait(remaining, onWaiting);
      }
      await onAttempt?.call(_sourceIndex, account);
      checkCurrent();
      try {
        return await operation(_route);
      } catch (error) {
        checkCurrent();
        final response = _responseError(error);
        if (response?.isRateLimited == true &&
            isNerdVpnUrl(_route.server.url)) {
          rethrow;
        }
        if (response != null && response.isGatewayAccessFailure) {
          final temporary = const {'rate_limited', 'unavailable'}
              .contains(response.errorCode);
          if (!temporary ||
              (response.retryAfter == null && !response.retryAfterIsInvalid)) {
            rethrow;
          }
        }
        if (response != null &&
            (response.isGatewayAccessFailure ||
                response.isRateLimited ||
                response.retryAfterIsInvalid ||
                (response.retryAfter ?? Duration.zero) > Duration.zero)) {
          // Missing/invalid rate-limit guidance pauses the job. Give other
          // queued jobs a local quiet period as well.
          final delay = response.retryAfter ?? const Duration(seconds: 30);
          final now = DateTime.now().toUtc();
          final prior = retryAtFor(_client, _owner, _route.server);
          // Keep very large valid delays representable by Dart's DateTime.
          final latest = DateTime.utc(9999, 12, 31);
          final proposed =
              delay >= latest.difference(now) ? latest : now.add(delay);
          final deadline =
              prior != null && prior.isAfter(proposed) ? prior : proposed;
          if (deadline != prior) {
            final key = _cooldownKey(_route.server);
            cooldowns[key] = deadline;
            await _owner.saveSetting(
                SettingsValue(key, deadline.toUtc().toIso8601String()));
          }
          // A gateway refusal always pauses the job, even for short delays.
          if (response.isGatewayAccessFailure ||
              response.retryAfter == null ||
              delay > _maximumWait ||
              attempt >= maximumAttempts ||
              const {401, 403, 404, 410, 451}.contains(response.statusCode)) {
            throw DownloadCooldown(deadline);
          }
          await onFailure?.call(attempt, _sourceIndex);
          if (delay <= Duration.zero) {
            await _wait(Duration(seconds: attempt), onWaiting);
          }
          continue; // Keep the same route after an instance-wide limit.
        }
        if (isDownloadOutOfSpace(error)) rethrow;
        if (response == null &&
            (error is SocketException ||
                error is TimeoutException ||
                _transportFailure(error))) {
          await onTransportFailure?.call();
          checkCurrent();
        }
        final failure = response ?? error;
        _route.recordFailure(failure);
        if (attempt >= maximumAttempts) {
          await onFailure?.call(attempt, _sourceIndex);
          rethrow;
        }
        final expiredMedia = _expiredMediaUrl(error, admitsCompanion);
        if (!renewedExpiredUrl && expiredMedia) {
          await onFailure?.call(attempt, _sourceIndex);
          renewedExpiredUrl = true;
          await _wait(Duration(seconds: attempt), onWaiting);
          continue;
        }
        final refusedRedirect = error is InstanceRedirectRefused ||
            (error is DioException && error.error is InstanceRedirectRefused);
        final transferring = isTransferStage?.call() == true;
        final retryableRequest = transferring
            ? isBackendRetryable(failure)
            : isPlaybackMetadataRetryable(failure);
        final retryableSource = retryableRequest ||
            _transportFailure(error) ||
            error is DownloadFormatsUnavailable ||
            (transferring &&
                !refusedRedirect &&
                !expiredMedia &&
                (const {404, 410}.contains(response?.statusCode) ||
                    error is UnexpectedDownloadMedia ||
                    error is InvalidDownloadRange));
        if (retryableSource &&
            canSwitchInstance?.call() != false &&
            await _advanceInstance()) {
          await onFailure?.call(attempt, _sourceIndex);
          renewedExpiredUrl = false;
          continue;
        }
        await onFailure?.call(attempt, _sourceIndex);
        // A missing or off-instance media file can have a usable alternative
        // on this extractor. Never change renditions to retry an access denial.
        if ((refusedRedirect ||
                const {404, 410}.contains(response?.statusCode)) &&
            selectNextAudioRendition?.call() == true) {
          continue;
        }
        final alternateAllowed = refusedRedirect ||
            isBackendRetryable(failure) ||
            error is DownloadFormatsUnavailable ||
            _transportFailure(error);
        final alternate = alternateAllowed ? _route.next() : null;
        if (alternate != null) {
          _route = alternate;
          if (attempt == 2) await _wait(const Duration(seconds: 2), onWaiting);
          continue;
        }
        // Explicit Companion startup/block reports already identify this
        // extractor as unavailable. Leave Retry to the user if no eligible
        // alternative remains.
        if (failure is InvidiousServiceError && isUnavailableBackend(failure)) {
          rethrow;
        }
        final refreshSameRoute = (alternateAllowed &&
                !refusedRedirect &&
                error is! DownloadFormatsUnavailable) ||
            error is SocketException;
        if (!refreshSameRoute || _route.retryIndex > 0) rethrow;
        await _wait(Duration(seconds: attempt), onWaiting);
      }
    }
  }

  Future<void> _wait(
      Duration duration, void Function(DateTime?)? onWaiting) async {
    if (duration <= Duration.zero) return;
    onWaiting?.call(DateTime.now().add(duration));
    final elapsed = Completer<void>();
    final timer = Timer(duration, elapsed.complete);
    try {
      await Future.any([elapsed.future, _token.whenCancel]);
    } finally {
      timer.cancel();
      onWaiting?.call(null);
    }
    checkCurrent();
  }

  // A signed URL can expire during a long transfer. Renew metadata once on
  // the same route when the URL itself confirms expiry. Access denials for
  // current URLs never authorize another backend.
  bool _expiredMediaUrl(
      Object error, bool Function(Server, Uri)? admitsCompanion) {
    if (error is! DioException ||
        !const {403, 410}.contains(error.response?.statusCode)) {
      return false;
    }
    // Media redirects may replace the signed media URL. Only the URL
    // that actually returned the refusal can establish that a renewal is due.
    final uri = error.response!.realUri;
    if (validatedMediaUrl(uri.toString(), _route.server) == null &&
        admitsCompanion?.call(_route.server, uri) != true) {
      return false;
    }
    final String? expiry;
    try {
      expiry = uri.queryParametersAll['expire']?.singleOrNull;
    } on FormatException {
      return false;
    }
    if (expiry == null || !RegExp(r'^\d+$').hasMatch(expiry)) return false;
    final expires = int.tryParse(expiry);
    return expires != null &&
        expires > 0 &&
        expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  InvidiousServiceError? _responseError(Object error) {
    if (error is InvidiousServiceError) return error;
    if (error is! DioException) return null;
    if (error.error case final InvidiousServiceError cause) return cause;
    final response = error.response;
    if (response == null) return null;
    final values = response.headers[HttpHeaders.retryAfterHeader];
    final delay =
        values?.length == 1 ? _client.retryAfterDelay(values!.first) : null;
    return InvidiousServiceError('Download request failed.',
        statusCode: response.statusCode,
        retryAfter: delay,
        retryAfterIsInvalid: values != null && delay == null);
  }

  static bool _transportFailure(Object error) {
    if (error is InstanceRedirectRefused ||
        (error is DioException && error.error is InstanceRedirectRefused)) {
      return false;
    }
    if (error is HttpException) return true;
    if (error is! DioException) return false;
    return const {
          DioExceptionType.connectionTimeout,
          DioExceptionType.receiveTimeout,
          DioExceptionType.sendTimeout
        }.contains(error.type) ||
        isBackendRetryable(error.error ?? error) ||
        error.error is HttpException;
  }
}
