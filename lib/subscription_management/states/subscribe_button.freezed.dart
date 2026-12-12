// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'subscribe_button.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$SubscribeButtonState {
  String get channelId;
  String? get channelName;
  bool get isOfflineSubscribed;
  bool get isAccountSubscribed;
  bool get isLoggedIn;
  SubscriptionStatus get localStatus;
  SubscriptionStatus get accountStatus;
  bool get localBusy;
  bool get accountBusy;

  /// Create a copy of SubscribeButtonState
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $SubscribeButtonStateCopyWith<SubscribeButtonState> get copyWith =>
      _$SubscribeButtonStateCopyWithImpl<SubscribeButtonState>(
          this as SubscribeButtonState, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is SubscribeButtonState &&
            (identical(other.channelId, channelId) ||
                other.channelId == channelId) &&
            (identical(other.channelName, channelName) ||
                other.channelName == channelName) &&
            (identical(other.isOfflineSubscribed, isOfflineSubscribed) ||
                other.isOfflineSubscribed == isOfflineSubscribed) &&
            (identical(other.isAccountSubscribed, isAccountSubscribed) ||
                other.isAccountSubscribed == isAccountSubscribed) &&
            (identical(other.isLoggedIn, isLoggedIn) ||
                other.isLoggedIn == isLoggedIn) &&
            (identical(other.localStatus, localStatus) ||
                other.localStatus == localStatus) &&
            (identical(other.accountStatus, accountStatus) ||
                other.accountStatus == accountStatus) &&
            (identical(other.localBusy, localBusy) ||
                other.localBusy == localBusy) &&
            (identical(other.accountBusy, accountBusy) ||
                other.accountBusy == accountBusy));
  }

  @override
  int get hashCode => Object.hash(
      runtimeType,
      channelId,
      channelName,
      isOfflineSubscribed,
      isAccountSubscribed,
      isLoggedIn,
      localStatus,
      accountStatus,
      localBusy,
      accountBusy);

  @override
  String toString() {
    return 'SubscribeButtonState(channelId: $channelId, channelName: $channelName, isOfflineSubscribed: $isOfflineSubscribed, isAccountSubscribed: $isAccountSubscribed, isLoggedIn: $isLoggedIn, localStatus: $localStatus, accountStatus: $accountStatus, localBusy: $localBusy, accountBusy: $accountBusy)';
  }
}

/// @nodoc
abstract mixin class $SubscribeButtonStateCopyWith<$Res> {
  factory $SubscribeButtonStateCopyWith(SubscribeButtonState value,
          $Res Function(SubscribeButtonState) _then) =
      _$SubscribeButtonStateCopyWithImpl;
  @useResult
  $Res call(
      {String channelId,
      String? channelName,
      bool isOfflineSubscribed,
      bool isAccountSubscribed,
      bool isLoggedIn,
      SubscriptionStatus localStatus,
      SubscriptionStatus accountStatus,
      bool localBusy,
      bool accountBusy});
}

/// @nodoc
class _$SubscribeButtonStateCopyWithImpl<$Res>
    implements $SubscribeButtonStateCopyWith<$Res> {
  _$SubscribeButtonStateCopyWithImpl(this._self, this._then);

  final SubscribeButtonState _self;
  final $Res Function(SubscribeButtonState) _then;

  /// Create a copy of SubscribeButtonState
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({
    Object? channelId = null,
    Object? channelName = freezed,
    Object? isOfflineSubscribed = null,
    Object? isAccountSubscribed = null,
    Object? isLoggedIn = null,
    Object? localStatus = null,
    Object? accountStatus = null,
    Object? localBusy = null,
    Object? accountBusy = null,
  }) {
    return _then(_self.copyWith(
      channelId: null == channelId
          ? _self.channelId
          : channelId // ignore: cast_nullable_to_non_nullable
              as String,
      channelName: freezed == channelName
          ? _self.channelName
          : channelName // ignore: cast_nullable_to_non_nullable
              as String?,
      isOfflineSubscribed: null == isOfflineSubscribed
          ? _self.isOfflineSubscribed
          : isOfflineSubscribed // ignore: cast_nullable_to_non_nullable
              as bool,
      isAccountSubscribed: null == isAccountSubscribed
          ? _self.isAccountSubscribed
          : isAccountSubscribed // ignore: cast_nullable_to_non_nullable
              as bool,
      isLoggedIn: null == isLoggedIn
          ? _self.isLoggedIn
          : isLoggedIn // ignore: cast_nullable_to_non_nullable
              as bool,
      localStatus: null == localStatus
          ? _self.localStatus
          : localStatus // ignore: cast_nullable_to_non_nullable
              as SubscriptionStatus,
      accountStatus: null == accountStatus
          ? _self.accountStatus
          : accountStatus // ignore: cast_nullable_to_non_nullable
              as SubscriptionStatus,
      localBusy: null == localBusy
          ? _self.localBusy
          : localBusy // ignore: cast_nullable_to_non_nullable
              as bool,
      accountBusy: null == accountBusy
          ? _self.accountBusy
          : accountBusy // ignore: cast_nullable_to_non_nullable
              as bool,
    ));
  }
}

/// @nodoc

class _SubscribeButtonState extends SubscribeButtonState {
  const _SubscribeButtonState(
      {required this.channelId,
      this.channelName,
      this.isOfflineSubscribed = false,
      this.isAccountSubscribed = false,
      this.isLoggedIn = false,
      this.localStatus = SubscriptionStatus.checking,
      this.accountStatus = SubscriptionStatus.checking,
      this.localBusy = false,
      this.accountBusy = false})
      : super._();

  @override
  final String channelId;
  @override
  final String? channelName;
  @override
  @JsonKey()
  final bool isOfflineSubscribed;
  @override
  @JsonKey()
  final bool isAccountSubscribed;
  @override
  @JsonKey()
  final bool isLoggedIn;
  @override
  @JsonKey()
  final SubscriptionStatus localStatus;
  @override
  @JsonKey()
  final SubscriptionStatus accountStatus;
  @override
  @JsonKey()
  final bool localBusy;
  @override
  @JsonKey()
  final bool accountBusy;

  /// Create a copy of SubscribeButtonState
  /// with the given fields replaced by the non-null parameter values.
  @override
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  _$SubscribeButtonStateCopyWith<_SubscribeButtonState> get copyWith =>
      __$SubscribeButtonStateCopyWithImpl<_SubscribeButtonState>(
          this, _$identity);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _SubscribeButtonState &&
            (identical(other.channelId, channelId) ||
                other.channelId == channelId) &&
            (identical(other.channelName, channelName) ||
                other.channelName == channelName) &&
            (identical(other.isOfflineSubscribed, isOfflineSubscribed) ||
                other.isOfflineSubscribed == isOfflineSubscribed) &&
            (identical(other.isAccountSubscribed, isAccountSubscribed) ||
                other.isAccountSubscribed == isAccountSubscribed) &&
            (identical(other.isLoggedIn, isLoggedIn) ||
                other.isLoggedIn == isLoggedIn) &&
            (identical(other.localStatus, localStatus) ||
                other.localStatus == localStatus) &&
            (identical(other.accountStatus, accountStatus) ||
                other.accountStatus == accountStatus) &&
            (identical(other.localBusy, localBusy) ||
                other.localBusy == localBusy) &&
            (identical(other.accountBusy, accountBusy) ||
                other.accountBusy == accountBusy));
  }

  @override
  int get hashCode => Object.hash(
      runtimeType,
      channelId,
      channelName,
      isOfflineSubscribed,
      isAccountSubscribed,
      isLoggedIn,
      localStatus,
      accountStatus,
      localBusy,
      accountBusy);

  @override
  String toString() {
    return 'SubscribeButtonState(channelId: $channelId, channelName: $channelName, isOfflineSubscribed: $isOfflineSubscribed, isAccountSubscribed: $isAccountSubscribed, isLoggedIn: $isLoggedIn, localStatus: $localStatus, accountStatus: $accountStatus, localBusy: $localBusy, accountBusy: $accountBusy)';
  }
}

/// @nodoc
abstract mixin class _$SubscribeButtonStateCopyWith<$Res>
    implements $SubscribeButtonStateCopyWith<$Res> {
  factory _$SubscribeButtonStateCopyWith(_SubscribeButtonState value,
          $Res Function(_SubscribeButtonState) _then) =
      __$SubscribeButtonStateCopyWithImpl;
  @override
  @useResult
  $Res call(
      {String channelId,
      String? channelName,
      bool isOfflineSubscribed,
      bool isAccountSubscribed,
      bool isLoggedIn,
      SubscriptionStatus localStatus,
      SubscriptionStatus accountStatus,
      bool localBusy,
      bool accountBusy});
}

/// @nodoc
class __$SubscribeButtonStateCopyWithImpl<$Res>
    implements _$SubscribeButtonStateCopyWith<$Res> {
  __$SubscribeButtonStateCopyWithImpl(this._self, this._then);

  final _SubscribeButtonState _self;
  final $Res Function(_SubscribeButtonState) _then;

  /// Create a copy of SubscribeButtonState
  /// with the given fields replaced by the non-null parameter values.
  @override
  @pragma('vm:prefer-inline')
  $Res call({
    Object? channelId = null,
    Object? channelName = freezed,
    Object? isOfflineSubscribed = null,
    Object? isAccountSubscribed = null,
    Object? isLoggedIn = null,
    Object? localStatus = null,
    Object? accountStatus = null,
    Object? localBusy = null,
    Object? accountBusy = null,
  }) {
    return _then(_SubscribeButtonState(
      channelId: null == channelId
          ? _self.channelId
          : channelId // ignore: cast_nullable_to_non_nullable
              as String,
      channelName: freezed == channelName
          ? _self.channelName
          : channelName // ignore: cast_nullable_to_non_nullable
              as String?,
      isOfflineSubscribed: null == isOfflineSubscribed
          ? _self.isOfflineSubscribed
          : isOfflineSubscribed // ignore: cast_nullable_to_non_nullable
              as bool,
      isAccountSubscribed: null == isAccountSubscribed
          ? _self.isAccountSubscribed
          : isAccountSubscribed // ignore: cast_nullable_to_non_nullable
              as bool,
      isLoggedIn: null == isLoggedIn
          ? _self.isLoggedIn
          : isLoggedIn // ignore: cast_nullable_to_non_nullable
              as bool,
      localStatus: null == localStatus
          ? _self.localStatus
          : localStatus // ignore: cast_nullable_to_non_nullable
              as SubscriptionStatus,
      accountStatus: null == accountStatus
          ? _self.accountStatus
          : accountStatus // ignore: cast_nullable_to_non_nullable
              as SubscriptionStatus,
      localBusy: null == localBusy
          ? _self.localBusy
          : localBusy // ignore: cast_nullable_to_non_nullable
              as bool,
      accountBusy: null == accountBusy
          ? _self.accountBusy
          : accountBusy // ignore: cast_nullable_to_non_nullable
              as bool,
    ));
  }
}

// dart format on
