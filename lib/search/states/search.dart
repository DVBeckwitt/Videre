import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/search/models/db/search_history_item.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_sort_by.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/states/search_filter.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:logging/logging.dart';

import '../../settings/states/settings.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../network/content_link.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';

part 'search.freezed.dart';

const _compactResultsSetting = 'video-search-compact-results';

class SearchCubit<T extends SearchState> extends Cubit<SearchState> {
  final SettingsCubit settings;
  final bool showSuggestionsWithResults;
  final Future<bool?> Function()? chooseOpen;
  final bool Function()? isLinkSourceActive;
  final compactResults = ValueNotifier<bool>(
      db.getSettings(_compactResultsSetting)?.value == 'true');
  Timer? _suggestionTimer;
  HttpRequestCancellation? _suggestionTransport;
  late final StreamSubscription<SettingsState> _settingsChanges;
  late final StreamSubscription<Object?> _sessionChanges;
  late ({String text, bool composing}) _draft;
  String _submittedQuery = '';
  Object? _destination;
  Object? _appAccount;
  Future<Server?>? _pendingSelection;
  Server? _selected;
  ({Object key, Future<SearchResults> result})? _firstPage;
  Object _resultScope = Object();
  String? _resultCountry;
  int _queryRevision = 0;
  bool _voiceDraft = false;

  String get submittedQuery => _submittedQuery;
  Object get submittedScope => _resultScope;
  Object resultScopeFor(String country) {
    if (_resultCountry != country) {
      _resultCountry = country;
      _resultScope = Object();
    }
    return _resultScope;
  }

  bool isShowingResultsFor(Object scope) =>
      !isClosed &&
      state.showResults &&
      _resultScope == scope &&
      _resultCountry == settings.state.country.code;
  bool get canRestoreResults =>
      _submittedQuery.isNotEmpty && !state.showResults;

  SearchCubit(super.initialState, this.settings,
      {this.showSuggestionsWithResults = false,
      this.chooseOpen,
      this.isLinkSourceActive}) {
    onInit();
  }

  ({String text, bool composing}) get _input {
    final value = state.queryController.value;
    return (
      text: value.text,
      composing: value.isComposingRangeValid && !value.composing.isCollapsed,
    );
  }

  void onInit() {
    _draft = _input;
    if (state.showResults) {
      _submittedQuery = _draft.text.trim();
      if (!showSuggestionsWithResults) _captureDestination();
    }
    _sessionChanges =
        settings.appCubit.stream.listen((_) => _checkConnection());
    NetworkProxy.instance.changes.addListener(_checkConnection);
    state.queryController.addListener(getSuggestions);
    var historyEnabled = settings.state.useSearchHistory;
    _settingsChanges = settings.stream.listen((updated) {
      if (isClosed) return;
      if (historyEnabled != updated.useSearchHistory) {
        historyEnabled = updated.useSearchHistory;
        getHistory();
      }
      if (!updated.distractionFreeMode) return;
      _cancelSuggestions();
      if (state.suggestions.isNotEmpty) {
        emit(state.copyWith(suggestions: const []));
      }
    });
    getHistory();
    if (state.searchNow) {
      // A search route already specifies the action. Its query can contain a
      // URL, but only a new submission can ask to open that URL.
      unawaited(_submit(state.queryController.text, checkForLink: false));
    }
  }

  // Retire pending HTTP retries too. Distraction Free can cancel suggestions
  // without invalidating a pasted-link confirmation for the same query.
  void _cancelSuggestions() {
    _suggestionTimer?.cancel();
    _suggestionTimer = null;
    _suggestionTransport?.cancel();
    _suggestionTransport = null;
  }

  @override
  Future<void> close() {
    _cancelSuggestions();
    _firstPage = null;
    unawaited(_sessionChanges.cancel());
    NetworkProxy.instance.changes.removeListener(_checkConnection);
    unawaited(_settingsChanges.cancel());
    compactResults.dispose();
    state.queryController.dispose();
    return super.close();
  }

  Future<void> toggleResultLayout() async {
    final compact = !compactResults.value;
    compactResults.value = compact;
    await db
        .forProfile(db.profileId)
        .saveSetting(SettingsValue(_compactResultsSetting, '$compact'));
  }

  void onFiltersChanged(SearchFiltersState newValue) {
    emit(state.copyWith(filters: newValue));
  }

  void editQuery() {
    if (state.showResults) emit(state.copyWith(showResults: false));
  }

  void fillVoiceDraft(String query) {
    if (isClosed) return;
    _voiceDraft = true;
    _setQueryWithoutSuggestions(query);
    emit(state.copyWith(showResults: false, suggestions: const []));
  }

  // Flow SearchScreen.kt's BackHandler restores the submitted query and its
  // results when Back is pressed during an edit. No search is submitted here.
  bool restoreResults() {
    if (!canRestoreResults) return false;
    _voiceDraft = false;
    _setQueryWithoutSuggestions(_submittedQuery);
    emit(state.copyWith(showResults: true, suggestions: const []));
    return true;
  }

  void _setQueryWithoutSuggestions(String query) {
    _cancelSuggestions();
    _queryRevision++;
    _draft = (text: query, composing: false);
    if (state.queryController.text != query) {
      state.queryController.value = TextEditingValue(
          text: query,
          selection: TextSelection.collapsed(offset: query.length));
    }
  }

  bool searchCleared() {
    if (state.queryController.text.isEmpty) return true;
    state.queryController.clear();
    return false;
  }

  void getSuggestions({bool hideResult = true}) {
    final draft = _input;
    if (draft == _draft) return;
    final edited = draft.text != _draft.text;
    _draft = draft;
    if (edited) _queryRevision++;
    _cancelSuggestions();
    final showing = edited ? !hideResult : state.showResults;
    emit(state.copyWith(showResults: showing, suggestions: const []));
    final query = draft.text.trim();
    if (query.isEmpty) _voiceDraft = false;
    if (_voiceDraft ||
        draft.composing ||
        query.isEmpty ||
        (showing && !showSuggestionsWithResults) ||
        settings.state.distractionFreeMode ||
        ContentLink.completeWebAddress(query) != null) {
      return;
    }

    final transport = _suggestionTransport = HttpRequestCancellation();
    bool current() =>
        !isClosed &&
        !transport.isCancelled &&
        !settings.state.distractionFreeMode;
    _suggestionTimer = Timer(const Duration(milliseconds: 500), () async {
      if (!current()) return;
      try {
        final result =
            await transport.run(() => service.getSearchSuggestion(query));
        if (current()) {
          emit(state.copyWith(suggestions: result.suggestions));
        }
      } catch (_) {
        // Suggestions are optional; keep search usable if the instance fails.
      }
    });
  }

  void getHistory() {
    if (isClosed) return;
    emit(state.copyWith(
        searchHistory:
            settings.state.useSearchHistory ? db.getSearchHistory() : []));
  }

  Object get _connection {
    final app = settings.appCubit.state;
    return (
      db,
      db.profileId,
      app.profileId,
      app.sessionRevision,
      service,
      NetworkProxy.instance.revision,
    );
  }

  void _captureDestination() {
    _destination = _connection;
    final appServer = settings.appCubit.state.server;
    _appAccount = (appServer?.accountId, appServer?.url);
    final saved = appServer == null ? null : db.getAccount(appServer.accountId);
    _selected = saved?.inUse == true ? saved : null;
    _pendingSelection = null;
    if (_selected == null) {
      final scope = _resultScope;
      _pendingSelection = db.forProfile(db.profileId).getServers().then((rows) {
        final active = rows.where((server) => server.inUse).firstOrNull;
        if (scope == _resultScope) {
          _selected = active;
          _pendingSelection = null;
        }
        return active;
      });
      _pendingSelection!.ignore();
    }
  }

  bool get _sameAccount {
    final current = settings.appCubit.state.server;
    final account = (current?.accountId, current?.url);
    return account == _appAccount ||
        current != null && account == (_selected?.accountId, _selected?.url);
  }

  void _checkConnection() {
    if (_destination != null &&
        (_destination != _connection || !_sameAccount)) {
      _retireResults();
    }
  }

  void _retireResults() {
    if (isClosed) return;
    _destination = null;
    _pendingSelection = null;
    _selected = null;
    _firstPage = null;
    _submittedQuery = '';
    _resultScope = Object();
    _cancelSuggestions();
    emit(state.copyWith(showResults: false, suggestions: const []));
  }

  Object _pageKey(String query, SearchType type, SearchFiltersState filters) =>
      (
        query,
        type,
        filters,
        _resultScope,
        settings.state.country.code,
        service.sessionRevision
      );

  Future<SearchResults> loadPage(
      String query, SearchType type, SearchFiltersState filters, int page,
      {Object? scope}) async {
    final target = _destination;
    final submission = scope ?? _resultScope;
    if (target == null || submission != _resultScope) {
      throw const HttpRequestCancelled();
    }
    final key = _pageKey(query, type, filters);
    final pending = page == 1 ? _firstPage : null;
    if (pending != null) _firstPage = null;
    final selection = _pendingSelection;
    final selected = selection == null ? _selected : await selection;
    Server? check(bool newlyConfigured) {
      if (isClosed || submission != _resultScope || query != _submittedQuery) {
        throw const HttpRequestCancelled();
      }
      final saved = selected == null ? null : db.getAccount(selected.accountId);
      if (target != _connection ||
          !_sameAccount ||
          newlyConfigured ||
          (selected != null &&
              (saved?.inUse != true || saved?.url != selected.url))) {
        _retireResults();
        throw const HttpRequestCancelled();
      }
      if (key != _pageKey(query, type, filters) ||
          NetworkProxy.instance.isChanging ||
          settings.appCubit.state.globalLoading ||
          settings.appCubit.state.sessionRecoveryRequired) {
        throw const HttpRequestCancelled();
      }
      return saved;
    }

    final server =
        check(selected == null && (await db.getServers()).isNotEmpty);
    final result = await (pending != null && pending.key == key
        ? pending.result
        : service.search(query,
            type: type,
            page: page,
            sortBy: filters.sortBy,
            date: filters.date,
            duration: filters.duration,
            serverOverride: server,
            enrichResults: false));
    check(selected == null && (await db.getServers()).isNotEmpty);
    return result;
  }

  Future<void> search(String value, {SearchType? selectedTab}) =>
      _submit(value, checkForLink: true, selectedTab: selectedTab);

  Future<void> _submit(String value,
      {required bool checkForLink, SearchType? selectedTab}) async {
    final query = value.trim();
    if (query.isEmpty) return;
    var recordHistory = true;
    if (checkForLink && ContentLink.completeWebAddress(query) != null) {
      // Ignore a second IME submission while the choice dialog has focus.
      if (isLinkSourceActive?.call() == false) return;
      _setQueryWithoutSuggestions(query);
      final request = _queryRevision;
      bool current() =>
          !isClosed &&
          request == _queryRevision &&
          (isLinkSourceActive?.call() ?? true);
      if (state.suggestions.isNotEmpty) {
        emit(state.copyWith(suggestions: const []));
      }
      final action = await settings.appCubit.submitPastedAppLink(query,
          chooseOpen: chooseOpen, isCurrent: current);
      if (!current() || action == PastedLinkAction.handled) return;
      if (action == PastedLinkAction.searchAsText) recordHistory = false;
    }
    _checkConnection();
    final changed = query != _submittedQuery;
    if (changed || (!state.showResults && showSuggestionsWithResults)) {
      _resultScope = Object();
    }
    _submittedQuery = query;
    if (changed && !showSuggestionsWithResults) {
      _captureDestination();
      _firstPage = null;
      if (selectedTab != null) {
        final key = _pageKey(query, selectedTab, state.filters);
        final result = loadPage(query, selectedTab, state.filters, 1);
        // The route may close or be replaced before its list takes the future.
        result.ignore();
        _firstPage = (key: key, result: result);
      }
    }
    _voiceDraft = false;
    if (!showSuggestionsWithResults) {
      _setQueryWithoutSuggestions(query);
    } else if (state.queryController.text != query) {
      state.queryController.value = TextEditingValue(
          text: query,
          selection: TextSelection.collapsed(offset: query.length));
    }
    emit(state.copyWith(
      showResults: true,
      suggestions: showSuggestionsWithResults ? state.suggestions : const [],
    ));

    if (recordHistory && settings.state.useSearchHistory) {
      final recommendations =
          RecommendationService.forProfile(db, db.profileId);
      final generation = recommendations.generation(RecommendationDomain.video);
      await db.addToSearchHistory(SearchHistoryItem(
          query, (DateTime.now().millisecondsSinceEpoch / 1000).round()));
      try {
        await recommendations.recordSearch(query, RecommendationDomain.video,
            expectedGeneration: generation);
      } catch (_) {
        // Search remains usable if optional local learning cannot checkpoint.
        Logger('SearchCubit').fine('Local recommendation learning unavailable');
      }
    }
    getHistory();
  }

  void setSearchQuery(String e, {SearchType? selectedTab}) {
    unawaited(search(e, selectedTab: selectedTab));
  }

  Future<void> removeFromHistory(String e) async {
    await db.deleteFromSearchHistory(e);
    getHistory();
  }

  Future<void> clearHistory() async {
    final recommendations = RecommendationService.forCurrentProfile();
    await db.clearSearchHistory();
    await recommendations.clearMusicSearchEvidence();
    getHistory();
  }
}

@freezed
sealed class SearchState with _$SearchState {
  const factory SearchState(
          {required TextEditingController queryController,
          @Default(false) bool searchNow,
          @Default([]) List<String> suggestions,
          @Default(SearchSortBy.relevance) SearchSortBy sortBy,
          @Default(false) bool showResults,
          @Default(1) int videoPage,
          @Default(1) int channelPage,
          @Default(1) int playlistPage,
          @Default([]) List<String> searchHistory,
          @Default(SearchFiltersState()) SearchFiltersState filters}) =
      _SearchState;

  static SearchState init(
      {TextEditingController? queryController,
      bool? searchNow,
      List<String>? suggestions,
      SearchSortBy? sortBy,
      bool? showResults,
      int? videoPage,
      channelPage,
      playlistPage,
      String? query}) {
    return SearchState(
        queryController:
            queryController ?? TextEditingController(text: query ?? ''),
        searchNow: searchNow ?? false,
        suggestions: suggestions ?? [],
        sortBy: sortBy ?? SearchSortBy.relevance,
        showResults: showResults ?? false,
        videoPage: videoPage ?? 1,
        channelPage: channelPage ?? 1,
        playlistPage: playlistPage ?? 1);
  }
}
