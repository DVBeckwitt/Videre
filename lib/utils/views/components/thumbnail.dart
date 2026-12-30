import 'package:clipious/utils/motion.dart';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/services/music_artwork_cache.dart';
import 'package:clipious/network/youtube_privacy.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/instance_certificates.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/states/thumbnail.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'artwork_image_builder.dart';

class Thumbnail extends StatelessWidget {
  final Widget? child;

  /// Decorative content to show while optional artwork is loading or missing.
  /// Candidate retries and account-scoped caching still follow the same policy.
  final Widget? fallback;

  /// Avoid starting a second artwork request while the first is pending.
  final Widget? loadingPlaceholder;

  /// Presents a decoded image with its cached provider and rendered child.
  final ArtworkImageBuilder? artworkImageBuilder;
  final double? height;
  final double? width;

  final List<String>? thumbnails;
  final List<ImageObject>? images;
  final String? fallbackUrl;
  final String? deArrowThumbnail;
  final BoxDecoration decoration;

  /// Route YouTube artwork through the selected instance. Independent public
  /// image providers can opt out; official YouTube hosts are still excluded.
  final bool useInvidiousProxy;

  /// Music catalog images use only the active instance, even when metadata
  /// contains an independently supported image provider.
  final bool instanceOnly;

  final bool channelAvatar;

  /// Keep on-screen Music artwork in the owning profile's catalog cache.
  final bool musicArtwork;

  final BackendPlayback? playbackSource;

  const Thumbnail(
      {super.key,
      this.child,
      this.fallback,
      this.loadingPlaceholder,
      this.artworkImageBuilder,
      this.thumbnails,
      this.images,
      this.fallbackUrl,
      this.deArrowThumbnail,
      this.useInvidiousProxy = true,
      this.instanceOnly = false,
      this.channelAvatar = false,
      this.musicArtwork = false,
      this.playbackSource,
      required this.decoration,
      this.width,
      this.height});

  @override
  Widget build(BuildContext context) {
    if (!useInvidiousProxy &&
        !instanceOnly &&
        (!musicArtwork || (images ?? thumbnails ?? const []).isEmpty)) {
      return _build(context, null);
    }
    return ListenableBuilder(
        listenable: InstanceCertificates.instance,
        builder: (context, _) => _withServer(context));
  }

  Widget _withServer(BuildContext context) {
    if (playbackSource case final route?) {
      return ListenableBuilder(
          listenable: InstanceActivityPreferences.revision,
          builder: (context, _) =>
              _build(context, route.isAdmitted(db) ? route.server : null));
    }
    if (!musicArtwork ||
        context.dependOnInheritedWidgetOfExactType<ServerScope>() != null) {
      return SelectedServerBuilder(builder: _build);
    }
    return SelectedServerBuilder(
        builder: (context, selected) => ListenableBuilder(
            listenable: InstanceActivityPreferences.revision,
            builder: (context, _) => _build(
                context,
                ActivityInstanceRoute.primaryFor(
                    db, InstanceActivity.music, selected))));
  }

  Widget _build(BuildContext context, Server? owner) {
    final server = useInvidiousProxy || instanceOnly ? owner : null;
    final wrongMusicProfile = musicArtwork &&
        (owner == null ||
            owner.profileId != db.profileId ||
            context.select<AppCubit?, bool>((app) =>
                app != null && app.state.profileId != owner.profileId));
    final canUseReplacement = deArrowThumbnail != null &&
        server != null &&
        !instanceOnly &&
        (context.select<SettingsCubit?, bool?>((settings) => settings == null
                ? null
                : settings.state.dearrow && settings.state.dearrowThumbnails) ??
            true) &&
        server.profileId == db.profileId &&
        DeArrow.thumbnailsEnabled(db);
    final replacement = canUseReplacement ? deArrowThumbnail : null;
    String? resolveUrl(String url) => server == null
        ? url
        : channelAvatar && !instanceOnly
            ? invidiousAvatarUrl(url, server)
            : invidiousImageUrl(url, server, allowDeArrow: url == replacement);
    ColorScheme colors = Theme.of(context).colorScheme;
    final artworkFallback = artworkImageBuilder == null ? null : fallback;
    return wrongMusicProfile ||
            ((useInvidiousProxy || instanceOnly) && server == null)
        ? Container(
            decoration: decoration,
            width: width,
            height: height,
            child: fallback ?? child)
        : LayoutBuilder(builder: (context, constraints) {
            final ratio = MediaQuery.devicePixelRatioOf(context);
            final physicalWidth =
                (width?.isFinite == true ? width! : constraints.maxWidth) *
                    ratio;
            final physicalHeight =
                (height?.isFinite == true ? height! : constraints.maxHeight) *
                    ratio;
            final candidates = [
              if (replacement != null) replacement,
              if (images == null)
                ...?thumbnails
              else
                ...ImageObject.getThumbnailUrlsForSize(images,
                    width: physicalWidth, height: physicalHeight),
              if (fallbackUrl != null) fallbackUrl!,
            ];
            // Google host aliases can resolve to the same cached image.
            // Retrying that key keeps its failed Image stream alive and
            // prevents later sizes from being tried.
            final seen = <String>{};
            final urls = candidates.where((url) {
              if (url.trim().isEmpty) return false;
              if (server == null) {
                final uri = Uri.tryParse(url);
                if (uri == null ||
                    !const {'http', 'https'}.contains(uri.scheme) ||
                    uri.host.isEmpty ||
                    isDeArrowThumbnailHost(uri.host) ||
                    isOfficialYoutubeUrl(uri)) {
                  return false;
                }
              }
              final resolved = resolveUrl(url);
              if (resolved == null) return false;
              if (instanceOnly &&
                  Uri.parse(resolved).origin != Uri.parse(server!.url).origin) {
                return false;
              }
              return seen.add(resolved);
            }).toList();
            final certificates = InstanceCertificates.instance;
            final origin = server == null || certificates.origins.isEmpty
                ? null
                : InstanceCertificates.originFor(server.url);
            final trust =
                origin == null ? null : certificates.fingerprintFor(origin);
            return BlocProvider(
              key: ValueKey(Object.hash(
                  owner, musicArtwork, Object.hashAll(urls), trust)),
              create: (context) => ThumbnailCubit(ThumbnailState(urls: urls)),
              child: BlocBuilder<ThumbnailCubit, ThumbnailState>(
                  builder: (context, state) {
                if (state.selected == null) {
                  return artworkFallback ??
                      _ErrorWidget(
                          decoration: decoration,
                          width: width,
                          height: height,
                          fallback: fallback);
                } else {
                  final cubit = context.read<ThumbnailCubit>();

                  final url = resolveUrl(state.selected!)!;
                  final imageKey = server == null
                      ? url
                      : invidiousImageCacheKey(url, server);
                  // Instance keys already contain their account and profile.
                  // Public URLs need a profile namespace in Flutter's image cache.
                  final cacheKey = !musicArtwork
                      ? imageKey
                      : imageKey == url
                          ? 'music-artwork:${owner!.profileId}:$imageKey'
                          : 'music-artwork:$imageKey';
                  final source = images
                      ?.where((image) => image.url == state.selected)
                      .firstOrNull;
                  int? decodeWidth;
                  int? decodeHeight;
                  if (source != null &&
                      source.width > 0 &&
                      source.height > 0 &&
                      physicalWidth.isFinite &&
                      physicalHeight.isFinite &&
                      physicalWidth > 0 &&
                      physicalHeight > 0) {
                    // Specify one axis so decoding preserves the source
                    // aspect ratio while retaining enough pixels for cover.
                    if (physicalWidth / source.width >=
                        physicalHeight / source.height) {
                      decodeWidth =
                          math.min(source.width, physicalWidth).ceil();
                    } else {
                      decodeHeight =
                          math.min(source.height, physicalHeight).ceil();
                    }
                  }

                  return CachedNetworkImage(
                    key: ValueKey(cacheKey),
                    cacheKey: cacheKey,
                    cacheManager: musicArtwork
                        ? (context.read<MusicArtworkCache?>() ??
                                musicArtworkCache)
                            .catalogManager(owner!.profileId)
                        : null,
                    httpHeaders: server == null
                        ? null
                        : invidiousImageHeaders(url, server),
                    memCacheWidth: decodeWidth,
                    memCacheHeight: decodeHeight,
                    imageBuilder: (context, imageProvider) {
                      final provider = ResizeImage.resizeIfNeeded(
                          decodeWidth, decodeHeight, imageProvider);
                      final image = AnimatedContainer(
                        height: height,
                        width: width,
                        decoration: decoration.copyWith(
                            image: DecorationImage(
                                image: provider, fit: BoxFit.cover)),
                        duration:
                            AppMotion.duration(context, animationDuration ~/ 2),
                        curve: Curves.easeInOutQuad,
                        child: child,
                      );
                      return artworkImageBuilder?.call(
                              context, provider, image) ??
                          image;
                    },
                    imageUrl: url,
                    placeholderFadeInDuration: AppMotion.fadeDuration(context),
                    fadeInDuration: AppMotion.fadeDuration(context),
                    fadeOutDuration: AppMotion.fadeDuration(context),
                    errorWidget: (context, url, error) {
                      // Each mounted widget must advance, even when its
                      // failed image stream is shared with another widget.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!cubit.isClosed &&
                            cubit.state.selected == state.selected) {
                          cubit.onThumbnailFailed();
                        }
                      });
                      return artworkFallback ??
                          _ErrorWidget(
                            decoration: decoration,
                            width: width,
                            height: height,
                            fallback: fallback,
                          );
                    },
                    progressIndicatorBuilder: (context, url, progress) =>
                        loadingPlaceholder ??
                        artworkFallback ??
                        Container(
                          height: height,
                          width: width,
                          alignment: Alignment.center,
                          decoration: decoration.copyWith(
                              color: colors.secondaryContainer),
                          // duration: animationDuration,
                          child: fallback ??
                              const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: MotionLoadingIndicator(
                                      child: CircularProgressIndicator(
                                    strokeWidth: 1,
                                  ))),
                        ),
                  );
                }
              }),
            );
          });
  }
}

class _ErrorWidget extends StatelessWidget {
  final double? height;
  final double? width;
  final BoxDecoration decoration;
  final Widget? fallback;

  const _ErrorWidget(
      {this.height, this.width, required this.decoration, this.fallback});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: height,
      width: width,
      alignment: Alignment.center,
      decoration: decoration.copyWith(color: colors.secondaryContainer),
      // duration: animationDuration,
      child: fallback ??
          SizedBox(
              height: 20,
              width: 20,
              child: Icon(
                Icons.error_outline,
                color: colors.onSecondaryContainer.withValues(alpha: 0.5),
              )),
    );
  }
}
