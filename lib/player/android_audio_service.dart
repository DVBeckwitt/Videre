import 'dart:async';

import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:audio_service_platform_interface/method_channel_audio_service.dart';

/// audio_service 0.18.18 can stay bound after Stop. Its Android metadata
/// worker posts a notification update even for an empty item, then replies
/// on the main thread. Cancel that update if the session is still stopped.
class AndroidAudioService extends MethodChannelAudioService {
  bool _stopped = false;
  Future<void> _metadataTail = Future.value();

  // audio_service caches the platform on first use.
  static void install() =>
      AudioServicePlatform.instance = AndroidAudioService();

  @override
  Future<void> stopService(StopServiceRequest request) {
    _stopped = true;
    return super.stopService(request);
  }

  @override
  Future<void> setState(SetStateRequest request) {
    if (request.state.processingState != AudioProcessingStateMessage.idle) {
      _stopped = false;
    }
    return super.setState(request);
  }

  @override
  Future<void> setMediaItem(SetMediaItemRequest request) async {
    // Android gives each update its own worker. Keep the old artwork, the
    // empty item and a restarted track in order without delaying Stop.
    final previous = _metadataTail;
    final done = Completer<void>();
    _metadataTail = done.future;
    await previous;
    try {
      await super.setMediaItem(request);
      if (_stopped) await super.stopService(const StopServiceRequest());
    } finally {
      done.complete();
    }
  }
}
