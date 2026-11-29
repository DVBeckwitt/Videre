import 'dart:io';

/// The selected instance tried to move a protected request off its origin.
class InstanceRedirectRefused extends HttpException {
  const InstanceRedirectRefused()
      : super('Redirects must stay on the selected Invidious instance.');
}
