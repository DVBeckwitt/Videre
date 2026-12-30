import 'dart:io';

/// A raw client for proxy tests, the validated redirect-free LAN remote, or a
/// credential-free publisher client that explicitly reapplies NetworkProxy.
/// Ordinary application clients must use the global routing policy.
HttpClient createDirectHttpClient({SecurityContext? context}) =>
    _DirectOverrides().createHttpClient(context);

class _DirectOverrides extends HttpOverrides {}
