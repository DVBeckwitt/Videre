import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../../player/states/player.dart';
import '../../recommendations/subscription_recommendations.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/media_companion.dart';
import '../../utils/interfaces/db.dart';
import '../models/db/server.dart';
import '../models/backend_selector.dart';
import '../models/errors/instance_connection_probe_failure.dart';
import '../services/backend_discovery.dart';

part 'server_settings.freezed.dart';

class ServerSettingsCubit extends Cubit<ServerSettingsState> {
  final AppCubit app;
  final IDbClient _profileDb;
  Future<void> _serverUpdates = Future.value();
  int _nerdVpnAccessGeneration = 0;

  ServerSettingsCubit(super.initialState, this.app)
      : _profileDb = db.forProfile(initialState.server.profileId) {
    canDelete();
  }

  Server refreshAccount() {
    final saved = _savedServer();
    if (!isClosed) emit(state.copyWith(server: saved));
    return saved;
  }

  Future<void> useServer(bool value) async {
    final server = await app.switchServer(state.server);
    if (!isClosed && server != null) emit(state.copyWith(server: server));
  }

  Future<Server> discoverBackends() async {
    final saved = _profileDb.getAccount(state.server.accountId);
    if (saved == null) throw StateError('Server no longer exists');
    final selector = await BackendDiscovery(service.httpClient).discover(saved);
    return _saveDiscoveredBackends(saved, selector);
  }

  Future<Server> discoverBrowserBackends(
      {required Uri pageUri, required String source}) async {
    final saved = _profileDb.getAccount(state.server.accountId);
    if (saved == null) throw StateError('Server no longer exists');
    final selector = await BackendDiscovery(service.httpClient)
        .discoverBrowserPage(saved, pageUri: pageUri, source: source);
    return _saveDiscoveredBackends(saved, selector);
  }

  Future<Server> _saveDiscoveredBackends(
      Server expected, BackendSelector selector) {
    // Discovery may finish after another settings edit. Preserve all current
    // credentials, routing cookies and the user's automatic-fallback setting.
    return _queueServerUpdate(() => _profileDb.updateBackendPreferences(
        expected,
        (latest) => latest.copyWith(
            backendSelector: selector.copyWith(
                automaticFallback:
                    latest.backendSelector?.automaticFallback ?? true))));
  }

  Future<void> setBackend(String? value, bool? automaticFallback,
      {bool selectionChanged = true}) async {
    final expected = state.server;
    await _queueServerUpdate(
        () => _profileDb.updateBackendPreferences(expected, (saved) {
              final selector = saved.backendSelector;
              if (selector == null) {
                throw StateError('Discover available backends first');
              }
              final updated =
                  selector.copyWith(automaticFallback: automaticFallback);
              return selectionChanged
                  ? updated.withSelection(saved, value)
                  : saved.copyWith(backendSelector: updated);
            }));
  }

  Server _savedServer() {
    final saved = _profileDb.getAccount(state.server.accountId);
    if (saved == null) throw StateError('Server no longer exists');
    return saved;
  }

  Future<Server> _updateServer(Server Function(Server) update) =>
      _queueServerUpdate(() async {
        final updated = update(_savedServer());
        await _profileDb.upsertServer(updated);
        return updated;
      });

  Future<Server> _queueServerUpdate(Future<Server> Function() save) {
    final result = _serverUpdates.then((_) async {
      final updated = await save();
      await _refreshServer(updated);
      return updated;
    });
    // Keep later edits usable after a failed save; callers still receive errors.
    _serverUpdates = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  bool _matchesAccount(Server expected) =>
      !isClosed &&
      isActiveProfile &&
      expected.profileId == state.server.profileId &&
      expected.accountId == state.server.accountId &&
      expected.url == state.server.url &&
      _profileDb.getAccount(expected.accountId)?.url == expected.url;

  Future<Set<String>> findMediaCompanions(Server expected,
      {required bool Function() isCurrent}) async {
    if (!_matchesAccount(expected)) {
      throw StateError('Server selection changed');
    }
    final saved = _savedServer();
    final activeAccount = app.state.server?.accountId;
    return service.findMediaCompanions(saved,
        isCurrent: () =>
            isCurrent() &&
            _matchesAccount(saved) &&
            app.state.server?.accountId == activeAccount);
  }

  Future<void> setMediaCompanionOrigin(Server expected, String origin,
          {required bool enabled}) =>
      setMediaCompanionOrigins(expected, {origin}, enabled: enabled);

  Future<void> setMediaCompanionOrigins(Server expected, Set<String> origins,
      {required bool enabled}) async {
    if (!_matchesAccount(expected)) {
      throw StateError('Server selection changed');
    }
    final saved = await _profileDb.setMediaCompanionOrigins(expected, origins,
        enabled: enabled);
    final selected = await _profileDb.getCurrentlySelectedServer();
    final sameInstance = mediaCompanionInstanceAddress(selected) ==
        mediaCompanionInstanceAddress(saved);
    try {
      await _refreshServer(saved);
      if (sameInstance &&
          selected.accountId != saved.accountId &&
          _isActive(selected)) {
        final latest = _profileDb.getAccount(selected.accountId);
        if (latest != null && !app.isClosed && latest.inUse) {
          app.setServer(latest);
        }
      }
    } finally {
      if (!enabled && sameInstance) {
        await PlayerCubit.stopForAccountChange(selected);
      }
    }
  }

  Future<void> _refreshServer(Server updated) async {
    // Editing an inactive server must not switch background jobs to it.
    if (db.profileId == updated.profileId) {
      final selected = await db.getCurrentlySelectedServer();
      if (selected.accountId == updated.accountId &&
          selected.profileId == updated.profileId) {
        await fileDb.refreshAccount(selected);
      }
    }
    // Another edit or revocation may finish while the file mirror is written.
    final latest = _profileDb.getAccount(updated.accountId);
    if (latest == null) return;
    if (!app.isClosed && latest.inUse && _isActive(latest)) {
      app.setServer(latest);
    }
    if (!isClosed) emit(state.copyWith(server: latest));
  }

  Future<void> addHeader(String key, String value) async {
    if (NerdVpnAccess.supports(state.server) &&
        NerdVpnAccess.isKeyHeader(key)) {
      await setApiKey(value);
      return;
    }
    await PlayerCubit.stopForAccountChange(_savedServer());
    await SubscriptionRecommendationSource.duringAccountChange(
        _profileDb,
        () => _updateServer((saved) => saved.copyWith(customHeaders: {
              ...saved.customHeaders,
              key: value,
            })));
  }

  bool Function() _nerdVpnAccessGuard(Server server) {
    final generation = ++_nerdVpnAccessGeneration;
    Server connection(Server account) => account.copyWith(
        name: '',
        inUse: false,
        mediaCompanionOrigins: const [],
        customHeaders: Map<String, String>.from(account.customHeaders)
          ..removeWhere((name, _) => NerdVpnAccess.isKeyHeader(name)));
    final expected = connection(server);
    return () {
      if (generation != _nerdVpnAccessGeneration || !_matchesAccount(server)) {
        return false;
      }
      return connection(_savedServer()) == expected;
    };
  }

  Future<void> setApiKey(String value) => _authenticate(() async {
        final server = _savedServer();
        final current = _nerdVpnAccessGuard(server);
        await service.replaceNerdVpnKey(server, value,
            isCurrent: current,
            withAccountChange: (commit) =>
                SubscriptionRecommendationSource.duringAccountChange(_profileDb,
                    () async {
                  if (!current()) {
                    throw const InstanceConnectionProbeCancelled();
                  }
                  await PlayerCubit.stopForAccountChange(server);
                  await commit();
                  if (server.customHeaders.keys
                      .any(NerdVpnAccess.isKeyHeader)) {
                    await _updateServer((saved) {
                      if (!current()) {
                        throw const InstanceConnectionProbeCancelled();
                      }
                      return saved.copyWith(
                          customHeaders:
                              Map<String, String>.from(saved.customHeaders)
                                ..removeWhere((name, value) =>
                                    NerdVpnAccess.isKeyHeader(name) &&
                                    server.customHeaders[name] == value));
                    });
                  }
                  if (current()) service.clearSessionCaches();
                }));
      });

  Future<bool> checkApiAccess() async {
    var verified = false;
    await _authenticate(() async {
      final server = _savedServer();
      final current = _nerdVpnAccessGuard(server);
      final result =
          await service.checkNerdVpnAccess(server, isCurrent: current);
      if (!current()) return;
      final access = result.status;
      if (access.state == 'rateLimited') {
        throw NerdVpnAccessRequired(access.state, retryAt: access.retryAt);
      }
      final saved = _savedServer();
      emit(state.copyWith(server: saved));
      if (!app.isClosed && _isActive(saved)) app.setServer(saved);
      verified = result.verified;
    });
    return verified;
  }

  Future<void> removeHeader(String key) async {
    await PlayerCubit.stopForAccountChange(_savedServer());
    await SubscriptionRecommendationSource.duringAccountChange(
        _profileDb,
        () => _updateServer((saved) => saved.copyWith(
            customHeaders: Map<String, String>.from(saved.customHeaders)
              ..remove(key))));
  }

  Future<void> logOut() async {
    // Logout must also invalidate an in-progress sign-in. Do not use the
    // authentication guard, which would ignore logout while that flow is busy.
    if (isClosed) return;
    _nerdVpnAccessGeneration++;
    emit(state.copyWith(authenticating: true));
    try {
      await PlayerCubit.stopForAccountChange(_savedServer());
      await SubscriptionRecommendationSource.duringAccountChange(
          _profileDb, () => service.logOutProtected(_savedServer()));
      final latest = _savedServer();
      if (!isClosed) emit(state.copyWith(server: latest));
      if (!app.isClosed && _isActive(latest)) app.setServer(latest);
    } finally {
      // A manual-key-only logout leaves the server record equal; this state
      // transition still refreshes the separately stored API-access status.
      if (!isClosed) emit(state.copyWith(authenticating: false));
    }
  }

  Future<void> _authenticate(Future<void> Function() action,
      {bool changeAccount = false}) async {
    if (isClosed || state.authenticating) return;
    emit(state.copyWith(authenticating: true));
    try {
      if (changeAccount) {
        await SubscriptionRecommendationSource.duringAccountChange(
            _profileDb, action);
      } else {
        await action();
      }
    } finally {
      if (!isClosed) emit(state.copyWith(authenticating: false));
    }
  }

  Future<void> logInWithToken() => _authenticate(() async {
        final serverAtStart = _savedServer();
        await service.logIn(serverAtStart.accountId,
            profileId: serverAtStart.profileId);
        final server = _savedServer();
        if (!isClosed) emit(state.copyWith(server: server));
        // Only refresh the app if it is still on the authenticated server.
        if (!app.isClosed && _isActive(server)) {
          app.setServer(server);
        }
      }, changeAccount: true);

  Future<void> logInWithCookie(String username, String password) =>
      _authenticate(() async {
        final saved = _savedServer();
        await service.logInAccountWithCookie(saved, username, password);
        final latest = _savedServer();
        if (!isClosed) emit(state.copyWith(server: latest));
        if (!app.isClosed && _isActive(latest)) app.setServer(latest);
      }, changeAccount: true);

  Future<void> logInProtected() => _authenticate(() async {
        await service.logInProtected(_savedServer());
        final saved = _savedServer();
        if (!isClosed) emit(state.copyWith(server: saved));
        if (!app.isClosed && _isActive(saved)) app.setServer(saved);
      }, changeAccount: true);

  Future<void> renameAccount(String name) async {
    final clean = name.trim();
    if (clean.isEmpty || clean.length > 80) {
      throw const FormatException(
          'Account name must contain 1 to 80 characters');
    }
    await _updateServer((saved) => saved.copyWith(name: clean));
  }

  bool _isActive(Server server) =>
      db.profileId == server.profileId &&
      app.state.server?.profileId == server.profileId &&
      app.state.server?.accountId == server.accountId;

  bool get isActiveProfile => db.profileId == state.server.profileId;

  Future<void> _deleteGatewaySession(Server server) async {
    await service.logOutProtected(server);
  }

  Future<void> deleteServer() async {
    if ((await _profileDb.getServers()).length < 2) return;
    _nerdVpnAccessGeneration++;
    await _deleteGatewaySession(_savedServer());
    await _profileDb.deleteServer(state.server);

    if (!isActiveProfile) return;
    final currentServer = await _profileDb.getCurrentlySelectedServer();
    if (!app.isClosed) await app.switchServer(currentServer);
  }

  Future<void> canDelete() async {
    bool canDelete = (await _profileDb.getServers()).length > 1;
    if (!isClosed) emit(state.copyWith(canDelete: canDelete));
  }
}

@freezed
sealed class ServerSettingsState with _$ServerSettingsState {
  const factory ServerSettingsState(
      {required Server server,
      @Default(false) bool authenticating,
      @Default(false) bool canDelete}) = _ServerSettingsState;

  const ServerSettingsState._();

  bool get hasBasicAuth => server.customHeaders.keys
      .any((name) => name.toLowerCase() == 'authorization');

  bool get usesNerdVpnAccountSignIn =>
      NerdVpnAccess.supports(server) &&
      !isNerdVpnOnionUrl(server.url) &&
      !server.gatewayEnabled &&
      !hasBasicAuth;
}
