part of '../../service.dart';

/// Loads display fields for one admitted Watch occurrence. The caller controls
/// when details may run and retires the load when its playback source changes.
typedef WatchDetailsLoader = Future<Video?> Function({
  required bool Function() isCurrent,
});

const _watchOptionalMetadataFields = {
  'description',
  'descriptionHtml',
  'keywords',
  'authorThumbnails',
  'recommendedVideos',
};

enum _PlaybackMetadataProjection {
  playbackOnly,
  watch,
  music,
  musicBrowse;

  String get fields {
    if (this == playbackOnly) {
      return '${Service._playbackMetadataFields},chapters';
    }
    const common = '${Service._playbackMetadataFields},author,authorId,'
        'authorUrl,videoThumbnails,isShort,chapters,musicMetadata,authorVerified,'
        'genre,viewCount,published';
    if (this == music) return '$common,description,authorThumbnails';
    return this == musicBrowse
        ? '$common,description,descriptionHtml,authorThumbnails'
        : '$common,viewCountText,publishedText,likeCount,dislikeCount,'
            'isFamilyFriendly,allowedRegions,genreUrl,subCountText,'
            'allowRatings,rating';
  }
}

bool _rejectsVideoFieldSelection(InvidiousServiceError error) {
  if (error.statusCode != 400 || error.responseWasHtml) return false;
  final code = error.errorCode?.toLowerCase() ?? '';
  return (code.contains('field') || code.contains('selection')) &&
      const ['invalid', 'unsupported', 'unknown', 'unrecognized', 'not support']
          .any(code.contains);
}

extension _VideoRequestFields on ServerRequest {
  ServerRequest withoutVideoFields() {
    final query = Map.of(uri.queryParametersAll)..remove('fields');
    return ServerRequest(
        uri: uri.replace(queryParameters: query),
        headers: headers,
        server: server);
  }
}

extension _DeferredWatchDetails on Service {
  WatchDetailsLoader _watchDetailsLoader(
      Video admitted, Map<String, dynamic>? initialDetails,
      {Video? publicProof}) {
    final route = admitted.playbackConnection!;
    final owner = db;
    final profile = owner.profileId;
    final session = _sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    final preferenceRevision = InstanceActivityPreferences.revision.value;
    final proof = publicProof ?? admitted;

    return ({required bool Function() isCurrent}) async {
      bool current() =>
          isCurrent() &&
          identical(db, owner) &&
          owner.profileId == profile &&
          _sessionRevision == session &&
          !NetworkProxy.instance.isChanging &&
          NetworkProxy.instance.revision == proxyRevision &&
          InstanceActivityPreferences.revision.value == preferenceRevision &&
          route.isAdmitted(owner);

      void check() {
        if (!current()) throw StateError('The Watch details changed.');
      }

      try {
        check();
        if (!await _playbackRouteIsCurrent(route, owner)) return null;
        check();
        var publiclyListed = isKnownPublicRecording(proof);
        var details = initialDetails;
        if (details == null) {
          final server = route.server;
          if (!Service._recordingId.hasMatch(admitted.videoId) ||
              _recordingCooldown(server) != null) {
            return null;
          }
          final request = await _buildRequest(urlGetVideo,
              pathParams: {':id': admitted.videoId},
              query: {
                'fields': [
                  'videoId',
                  'title',
                  'isListed',
                  'paid',
                  'premium',
                  ..._watchOptionalMetadataFields,
                ].join(','),
              },
              migrateNerdVpnKey: false,
              serverOverride: server);
          check();
          final reply = await _readInstance(request, () async => check())
              .timeout(const Duration(seconds: 5));
          check();
          if ((reply.request?.url.origin ?? request.uri.origin) !=
              request.uri.origin) {
            return null;
          }
          final Object? decoded;
          try {
            decoded = _handleResponse(reply, logRoute: urlGetVideo);
          } on InvidiousServiceError catch (error) {
            if (current() &&
                (error.statusCode == 429 ||
                    (error.statusCode == 503 &&
                        !error.isGatewayAccessFailure))) {
              _rememberRecordingCooldown(server, error);
            }
            return null;
          }
          if (decoded is! Map<String, dynamic> ||
              decoded['videoId'] != admitted.videoId ||
              decoded['title'] == privateVideoString) {
            return null;
          }
          publiclyListed = publiclyListed &&
              decoded['isListed'] == true &&
              decoded['paid'] != true &&
              decoded['premium'] != true;
          details = decoded;
        }

        final rows = details['recommendedVideos'];
        final presentation = Video.fromJson({
          'videoId': admitted.videoId,
          'title': admitted.title,
          for (final key in _watchOptionalMetadataFields)
            if (key != 'recommendedVideos' && details.containsKey(key))
              key: details[key],
        });
        final recommendations = await postProcessVideos(
            rows is List ? Video.parseFeedRows(rows, deduplicate: false) : [],
            enrichResults: false);
        check();
        final display = presentation.copyWith(
            recommendedVideos: recommendations
                .map((item) => _bindAccountListing(item, route.server))
                .toList());
        if (!publiclyListed) return display;

        final branded = await DeArrow.processVideos([display],
            owner: owner.forProfile(profile),
            timeout: const Duration(seconds: 2),
            isCurrent: current);
        check();
        return branded.single;
      } catch (_) {
        // Optional details never replace a playable source or its load error.
        return null;
      }
    };
  }
}

const watchPreviewMetadataLifetime = Duration(seconds: 16);

/// The response remains reusable only while its original scope and expiry hold.
typedef WatchPreviewOffer = ({
  Video video,
  Duration Function() remaining,
});

/// Reads only the playback projection from the chosen public Invidious route.
/// No retries, redirects, account migration or optional Watch requests run.
extension WatchPreviewMetadata on Service {
  Future<WatchPreviewOffer?> readWatchPreviewMetadata(String videoId,
      BackendPlayback route, HttpRequestCancellation cancellation,
      {required bool Function() isCurrent,
      required Future<bool> Function() networkAllowed}) async {
    final server = route.server;
    final owner = db;
    final session = _sessionRevision;
    final origin = Uri.tryParse(server.url);
    bool scopeCurrent() =>
        identical(db, owner) &&
        _sessionRevision == session &&
        route.isAdmitted(owner);
    bool current() =>
        isCurrent() &&
        scopeCurrent() &&
        musicSpeculationCooldown(server) == null;

    // The Dart Wi-Fi notifier does not distinguish unmetered from metered
    // Wi-Fi. Recheck native admission across the speculative metadata read.
    Future<bool> networkCurrent() async =>
        current() &&
        !cancellation.isCancelled &&
        await networkAllowed() &&
        current() &&
        !cancellation.isCancelled;

    if (origin == null ||
        origin.scheme != 'https' ||
        origin.userInfo.isNotEmpty ||
        isOfficialYoutubeUrl(origin) ||
        origin.host.endsWith('.onion') ||
        NerdVpnAccess.supports(server) ||
        server.gatewayEnabled ||
        server.backendSelector != null ||
        server.authToken != null ||
        server.sidCookie != null ||
        server.customHeaders.isNotEmpty ||
        Service._recordingId.stringMatch(videoId) != videoId ||
        !current()) {
      this.log.fine('WATCH_PAUSED_METADATA stage=admission reason=declined');
      return null;
    }
    final request = await _buildRequest(urlGetVideo,
        pathParams: {':id': videoId},
        query: {'fields': _PlaybackMetadataProjection.watch.fields},
        migrateNerdVpnKey: false,
        serverOverride: server);
    if (!current() || request.uri.origin != origin.origin) {
      this.log.fine('WATCH_PAUSED_METADATA stage=dispatch reason=routeChanged');
      return null;
    }
    final scope = _speculativeMusicScope(server);
    final recent = _speculativeFailures[scope];
    final timer = Timer(const Duration(seconds: 4), cancellation.cancel);
    try {
      final reply = await cancellation.run(() async {
        if (!await networkCurrent()) {
          this.log.fine(
              'WATCH_PAUSED_METADATA stage=dispatch reason=networkChanged');
          return null;
        }
        final get = http.Request('GET', request.uri)
          ..followRedirects = false
          ..headers.addAll(
              {...request.headers, 'User-Agent': MyHttpOverrides.userAgent});
        final client =
            _usesDefaultTransport ? _mediaMetadataClient : httpClient;
        final response = await client.send(get);
        if (!scopeCurrent() ||
            (response.request?.url.origin ?? request.uri.origin) !=
                origin.origin) {
          await response.stream.listen(null).cancel();
          return null;
        }
        this.log.info('WATCH_PAUSED_METADATA status=${response.statusCode}');
        final status = response.statusCode;
        final retryAfter = _retryAfter(response);
        if (status != 200) {
          // This is an anonymous, non-gateway request. Its received header
          // applies even if the error body or speculative network is retired.
          if (status == 429 || status == 503) {
            _rememberRecordingCooldown(
                server,
                InvidiousServiceError('Watch preview deferred.',
                    statusCode: status, retryAfter: retryAfter));
          }
          _observeSpeculativeResult(scope, recent, status, retryAfter);
          await response.stream.listen(null).cancel();
          return null;
        }
        final metadata = await http.Response.fromStream(response);
        return await networkCurrent() ? metadata : null;
      }).timeout(const Duration(seconds: 4));
      if (reply == null || !current() || cancellation.isCancelled) {
        this.log.fine('WATCH_PAUSED_METADATA stage=complete reason=cancelled');
        return null;
      }
      _observeSpeculativeResult(
          scope, recent, reply.statusCode, _retryAfter(reply));
      final responseExpiry =
          _musicResponseExpiry(reply, maximum: watchPreviewMetadataLifetime);
      if (responseExpiry == null) {
        this
            .log
            .fine('WATCH_PAUSED_METADATA stage=complete reason=cachePolicy');
        return null;
      }
      final video = _decodeVideoMetadata(reply,
              projection: _PlaybackMetadataProjection.watch)
          .video;
      final admitted = video.videoId == videoId &&
          isKnownPublicRecording(video) &&
          // The decoder separately requires indexed static DASH or a
          // combined MP4. This projection may omit a false live flag.
          video.liveNow != true &&
          video.isUpcoming != true &&
          !video.isShort &&
          (video.lengthSeconds ?? 0) > 0 &&
          video.musicMetadata == null;
      if (!admitted) {
        this.log.fine('WATCH_PAUSED_METADATA stage=complete reason=ineligible');
        return null;
      }
      final urls = <String>[
        if (video.dashUrl case final url?) url,
        if (video.hlsUrl case final url?) url,
        ...?video.formatStreams?.map((format) => format.url),
        ...?video.adaptiveFormats?.map((format) => format.url),
      ];
      final now = _now();
      final expiry = _playbackStreamExpiry(urls, responseExpiry, now);
      if (urls.isEmpty || expiry == null || !expiry.isAfter(now)) {
        this
            .log
            .fine('WATCH_PAUSED_METADATA stage=complete reason=streamExpiry');
        return null;
      }
      this.log.fine('WATCH_PAUSED_METADATA stage=complete reason=admitted');
      return (
        video: video.copyWith(playbackConnection: route),
        remaining: () => current() ? expiry.difference(_now()) : Duration.zero,
      );
    } catch (_) {
      this.log.fine('WATCH_PAUSED_METADATA stage=complete reason=failed');
      return null;
    } finally {
      timer.cancel();
    }
  }
}
