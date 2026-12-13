/// Cancellation has been requested, but the current operation still owns
/// its files. A caller can retry the transition after the operation settles.
class DownloadStopPending implements Exception {
  const DownloadStopPending();

  static const deadline = Duration(seconds: 3);

  static Future<T> wait<T>(Future<T> work, {void Function()? onTimeout}) =>
      work.timeout(deadline, onTimeout: () {
        onTimeout?.call();
        throw const DownloadStopPending();
      });
}
