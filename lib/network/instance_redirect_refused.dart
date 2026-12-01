import 'dart:io';

/// An eligible download handoff requires a separate user decision.
class DownloadCompanionApprovalRequired implements Exception {
  final Uri origin;

  const DownloadCompanionApprovalRequired(this.origin);
}

/// The selected instance tried to move a protected request off its origin.
class InstanceRedirectRefused extends HttpException {
  const InstanceRedirectRefused()
      : super('Redirects must stay on the selected Invidious instance.');
}
