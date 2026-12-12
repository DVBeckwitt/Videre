import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:logging/logging.dart';

import '../../globals.dart';
import '../../offline_subscriptions/models/offline_subscription.dart';
import '../../recommendations/subscription_revision.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../services/subscription_account.dart';

part 'subscribe_button.freezed.dart';

enum SubscriptionStatus { checking, ready, unavailable, signedOut }

class SubscribeButtonCubit extends Cubit<SubscribeButtonState> {
  SubscribeButtonCubit(super.initialState) {
    recommendationSubscriptionRevision.addListener(_localSubscriptionsChanged);
    SubscriptionAccount.revision.addListener(_accountChanged);
    SubscriptionAccount.membershipChanged
        .addListener(_accountMembershipChanged);
    unawaited(onReady());
  }

  final _database = db;
  final _profile = db.profileId;
  var _accountService = service;
  var _accountSelection = SubscriptionAccount.currentSelection;
  final _log = Logger('SubscribeButton');
  int _localGeneration = 0;
  int _accountGeneration = 0;

  bool get _profileCurrent =>
      !isClosed && identical(db, _database) && _database.profileId == _profile;

  bool get _accountCurrent =>
      _profileCurrent &&
      identical(service, _accountService) &&
      SubscriptionAccount.currentSelection == _accountSelection;

  void _localSubscriptionsChanged() => unawaited(retryLocalStatus());

  void _accountChanged() => unawaited(_readAccount(reset: true));

  void _accountMembershipChanged() {
    final change = SubscriptionAccount.membershipChanged.value;
    final selection = SubscriptionAccount.currentSelection;
    if (change != null &&
        change.channelId == state.channelId &&
        change.profile == selection.profile &&
        change.session == selection.session &&
        change.revision == selection.revision &&
        change.preference == selection.preference) {
      unawaited(retryAccountStatus());
    }
  }

  @override
  Future<void> close() {
    recommendationSubscriptionRevision
        .removeListener(_localSubscriptionsChanged);
    SubscriptionAccount.revision.removeListener(_accountChanged);
    SubscriptionAccount.membershipChanged
        .removeListener(_accountMembershipChanged);
    return super.close();
  }

  Future<void> onReady() async {
    await Future.wait([retryLocalStatus(), retryAccountStatus()]);
  }

  Future<void> retryLocalStatus() async {
    if (!_profileCurrent || state.localBusy) return;
    final generation = ++_localGeneration;
    final channelId = state.channelId;
    bool current() => _profileCurrent && generation == _localGeneration;
    if (state.localStatus != SubscriptionStatus.ready) {
      emit(state.copyWith(localStatus: SubscriptionStatus.checking));
    }
    try {
      final subscribed =
          await _database.forProfile(_profile).isOfflineSubscribed(channelId);
      if (current()) {
        emit(state.copyWith(
            localStatus: SubscriptionStatus.ready,
            isOfflineSubscribed: subscribed));
      }
    } catch (error, stackTrace) {
      if (current()) {
        _log.warning(
            'Could not read on-device subscription', error, stackTrace);
        emit(state.copyWith(localStatus: SubscriptionStatus.unavailable));
      }
    }
  }

  Future<void> retryAccountStatus() => _readAccount();

  Future<void> _readAccount({bool reset = false}) async {
    if (!_profileCurrent || (state.accountBusy && !reset)) return;
    final generation = ++_accountGeneration;
    final channelId = state.channelId;
    final api = _accountService = service;
    _accountSelection = SubscriptionAccount.currentSelection;
    emit(state.copyWith(
        accountStatus: SubscriptionStatus.checking,
        isAccountSubscribed: false,
        isLoggedIn: false,
        accountBusy: false));
    try {
      final signedIn = await api.hasSubscriptionAccount();
      if (!_acceptAccountResult(generation)) return;
      if (!signedIn) {
        emit(state.copyWith(accountStatus: SubscriptionStatus.signedOut));
        return;
      }

      emit(state.copyWith(isLoggedIn: true));
      final subscribed = await api.isSubscribedToChannel(channelId);
      if (_acceptAccountResult(generation)) {
        emit(state.copyWith(
            accountStatus: SubscriptionStatus.ready,
            isAccountSubscribed: subscribed));
      }
    } catch (error, stackTrace) {
      if (_acceptAccountResult(generation)) {
        _log.warning('Could not read account subscription', error, stackTrace);
        emit(state.copyWith(accountStatus: SubscriptionStatus.unavailable));
      }
    }
  }

  bool _acceptAccountResult(int generation) {
    if (!_profileCurrent || generation != _accountGeneration) return false;
    if (_accountCurrent) return true;
    // Playback instance changes can retire the service session without changing
    // the saved subscription preference.
    unawaited(_readAccount(reset: true));
    return false;
  }

  Future<void> setAccountSubscription(bool subscribed) async {
    if (!_profileCurrent || !state.canChangeAccount) return;
    if (!_accountCurrent) {
      await _readAccount(reset: true);
      return;
    }
    if (state.isAccountSubscribed == subscribed) return;

    final generation = ++_accountGeneration;
    final channelId = state.channelId;
    final api = _accountService;
    emit(state.copyWith(accountBusy: true));
    try {
      final changed = subscribed
          ? await api.subscribe(channelId)
          : await api.unSubscribe(channelId);
      if (!_acceptAccountResult(generation)) return;
      final actual =
          changed ? await api.isSubscribedToChannel(channelId) : null;
      if (!_acceptAccountResult(generation)) return;
      if (actual != subscribed) {
        throw InvidiousServiceError('The subscription state was not updated');
      }

      emit(state.copyWith(accountBusy: false, isAccountSubscribed: subscribed));
    } catch (_) {
      if (_acceptAccountResult(generation)) {
        emit(state.copyWith(
            accountBusy: false,
            accountStatus: SubscriptionStatus.unavailable,
            isAccountSubscribed: false));
        rethrow;
      }
    }
  }

  Future<void> setOfflineSubscription(bool subscribed,
      {String? channelName}) async {
    if (!_profileCurrent ||
        !state.canChangeOffline ||
        state.isOfflineSubscribed == subscribed) {
      return;
    }
    final channelId = state.channelId;
    final name = (channelName ?? state.channelName)?.trim();
    ++_localGeneration;
    emit(state.copyWith(localBusy: true));
    try {
      final owner = _database.forProfile(_profile);
      if (subscribed) {
        await owner.addOfflineSubscription(OfflineSubscription(
            channelId: channelId,
            channelName: name == null || name.isEmpty ? channelId : name));
      } else {
        await owner.deleteOfflineSubscription(channelId);
      }
      if (_profileCurrent) {
        emit(state.copyWith(localBusy: false, isOfflineSubscribed: subscribed));
      }
    } catch (_) {
      if (_profileCurrent) {
        emit(state.copyWith(localBusy: false));
        rethrow;
      }
    }
  }

  Future<void> unsubscribe() async {
    await Future.wait([
      setOfflineSubscription(false),
      setAccountSubscription(false),
    ]);
  }
}

@freezed
sealed class SubscribeButtonState with _$SubscribeButtonState {
  const factory SubscribeButtonState({
    required String channelId,
    String? channelName,
    @Default(false) bool isOfflineSubscribed,
    @Default(false) bool isAccountSubscribed,
    @Default(false) bool isLoggedIn,
    @Default(SubscriptionStatus.checking) SubscriptionStatus localStatus,
    @Default(SubscriptionStatus.checking) SubscriptionStatus accountStatus,
    @Default(false) bool localBusy,
    @Default(false) bool accountBusy,
  }) = _SubscribeButtonState;

  const SubscribeButtonState._();

  bool get isSubscribed =>
      (localStatus == SubscriptionStatus.ready && isOfflineSubscribed) ||
      (accountStatus == SubscriptionStatus.ready && isAccountSubscribed);

  bool get canChangeOffline =>
      localStatus == SubscriptionStatus.ready && !localBusy;

  bool get canChangeAccount =>
      accountStatus == SubscriptionStatus.ready && !accountBusy;

  bool get loading =>
      localStatus == SubscriptionStatus.checking ||
      accountStatus == SubscriptionStatus.checking ||
      localBusy ||
      accountBusy;

  static SubscribeButtonState init(String channelId, {String? channelName}) =>
      SubscribeButtonState(channelId: channelId, channelName: channelName);
}
