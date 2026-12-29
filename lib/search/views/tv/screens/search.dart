import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/community_browse.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/views/components/playlist_in_list.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_item_list.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_paginated_list.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/utils/views/tv/components/tv_text_field.dart';

import '../../../../channels/models/channel.dart';
import '../../../../globals.dart';
import '../../../../settings/states/settings.dart';
import '../../../states/search.dart';
import '../../../states/tv_search.dart';
import '../../components/pasted_link_dialog.dart';
import '../../components/voice_search_field.dart';
import '../../screens/search.dart';

@RoutePage()
class TvSearchScreen extends StatelessWidget {
  final String? query;
  final bool? searchNow;

  const TvSearchScreen({super.key, this.query, this.searchNow});

  Widget _buildSuggestions(BuildContext context, SearchState state) =>
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: state.queryController,
        builder: (context, value, _) =>
            _suggestionsFor(context, state, value.text),
      );

  Widget _suggestionsFor(
      BuildContext context, SearchState state, String query) {
    final history = query.trim().isEmpty;
    final entries = history ? state.searchHistory : state.suggestions;
    final colors = Theme.of(context).colorScheme;
    final search = context.read<SearchCubit>();
    return ListView.builder(
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return TvButton(
          onPressed: (_) => search.setSearchQuery(entry),
          focusedColor: colors.secondaryContainer,
          unfocusedColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Row(children: [
              if (history) ...[
                const Icon(Icons.history),
                const SizedBox(width: 8),
              ],
              Expanded(
                child:
                    Text(entry, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;

    var colors = Theme.of(context).colorScheme;

    var settings = context.read<SettingsCubit>();
    return Scaffold(
      body: TvOverscan(
        child: DefaultTextStyle(
          style: textTheme.bodyLarge!,
          child: MultiBlocProvider(
            providers: [
              BlocProvider(
                create: (context) => TvSearchCubit(),
              ),
              BlocProvider(
                create: (context) => SearchCubit(
                    SearchState.init(query: query, searchNow: searchNow),
                    settings,
                    chooseOpen: () => choosePastedLinkAction(context),
                    isLinkSourceActive: () => isPastedLinkSourceActive(context),
                    showSuggestionsWithResults: true),
              )
            ],
            child: BlocBuilder<SearchCubit, SearchState>(
                builder: (context, search) {
              final searchCubit = context.read<SearchCubit>();
              final query = searchCubit.submittedQuery;
              final country =
                  context.select((SettingsCubit s) => s.state.country.code);
              final scope = searchCubit.resultScopeFor(country);
              return BlocBuilder<TvSearchCubit, TvSearchState>(
                builder: (context, _) {
                  final tvCubit = context.read<TvSearchCubit>();
                  final tv = tvCubit.resultsFor(scope);
                  PageBasedPaginatedList<T> section<T>(SearchType type,
                          List<T> Function(SearchResults) select) =>
                      PageBasedPaginatedList<T>.onDemand(
                        maxResults: searchPageSize,
                        getPage: (page) async {
                          final results = await service.search(query,
                              enrichResults: false, page: page, type: type);
                          final items = select(results);
                          // A full skipped page can precede the first match.
                          if ((page == 1 || items.isNotEmpty) &&
                              searchCubit.isShowingResultsFor(scope)) {
                            tvCubit.setHeading(scope, type, items.isNotEmpty);
                          }
                          return results.pageOf(items);
                        },
                      );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        locals.search,
                        style: textTheme.titleLarge,
                      ),
                      VoiceSearchInput(
                        controller: search.queryController,
                        focusNode: tvCubit.searchFocus,
                        mode: VoiceSearchMode.online,
                        onVoiceInput: searchCubit.fillVoiceDraft,
                        builder: (controller, microphone) => Row(children: [
                          Expanded(
                              child: TvTextField(
                            leading: Icon(
                              Icons.search,
                              color: colors.secondary,
                            ),
                            controller: controller,
                            autofocus: true,
                            autocorrect: true,
                            focusNode: tvCubit.searchFocus,
                            onSubmitted: (value) async {
                              // The full-screen TV keyboard calls this immediately
                              // before popping. Let its search route regain focus.
                              if (ModalRoute.of(context)?.isCurrent == false) {
                                await WidgetsBinding.instance.endOfFrame;
                                if (!context.mounted || searchCubit.isClosed) {
                                  return;
                                }
                              }
                              await searchCubit.search(value);
                              if (!searchCubit.isClosed) {
                                searchCubit.getSuggestions(hideResult: false);
                              }
                            },
                            textInputAction: TextInputAction.search,
                          )),
                          if (microphone != null) microphone,
                        ]),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 20),
                          child: FocusScope(
                            key: ValueKey(scope),
                            onKeyEvent: tvCubit.handleResultScopeKeyEvent,
                            child: !search.showResults
                                ? _buildSuggestions(context, search)
                                : Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      SizedBox(
                                        width: 200,
                                        child:
                                            _buildSuggestions(context, search),
                                      ),
                                      Expanded(
                                          child: SingleChildScrollView(
                                        controller: tvCubit.scrollController,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Visibility(
                                                visible: tv.hasVideos,
                                                child: Text(
                                                  locals.videos,
                                                  style: textTheme.titleLarge,
                                                )),
                                            Focus(
                                                focusNode: tvCubit.resultFocus,
                                                onFocusChange: (focused) {
                                                  if (focused) {
                                                    AppMotion.scrollTo(
                                                        context,
                                                        tvCubit
                                                            .scrollController,
                                                        0);
                                                  }
                                                },
                                                child: TvHorizontalVideoList(
                                                    publicRecordingSource: true,
                                                    paginatedVideoList:
                                                        section<Video>(
                                                            SearchType.video,
                                                            (results) => results
                                                                .videos))),
                                            Visibility(
                                                visible: tv.hasChannels,
                                                child: Text(
                                                  locals.channels,
                                                  style: textTheme.titleLarge,
                                                )),
                                            SizedBox(
                                              height: 60,
                                              child:
                                                  TvHorizontalPaginatedListView<
                                                      Channel>(
                                                communityMatch:
                                                    channelCommunityMatches,
                                                getPlaceHolder: () =>
                                                    const Padding(
                                                  padding: EdgeInsets.all(8.0),
                                                  child: TvChannelPlaceholder(),
                                                ),
                                                paginatedList: section<Channel>(
                                                    SearchType.channel,
                                                    (results) =>
                                                        results.channels),
                                                startItems: const [],
                                                itemBuilder: (e) => Padding(
                                                  padding:
                                                      const EdgeInsets.all(8.0),
                                                  child: TvButton(
                                                    onPressed: (context) =>
                                                        _openChannel(
                                                            context, e),
                                                    borderRadius: 20,
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.all(
                                                              8.0),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          Text(e.author),
                                                          VideoChannelCommunityLabels(
                                                            authorId:
                                                                e.authorId,
                                                            authorUrl:
                                                                e.authorUrl,
                                                            compact: true,
                                                            interactive: false,
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Visibility(
                                                visible: tv.hasPlaylists,
                                                child: Text(
                                                  locals.playlists,
                                                  style: textTheme.titleLarge,
                                                )),
                                            TvHorizontalItemList<Playlist>(
                                              getPlaceholder: () =>
                                                  const TvPlaylistPlaceHolder(),
                                              paginatedList: section<Playlist>(
                                                  SearchType.playlist,
                                                  (results) =>
                                                      results.playlists),
                                              buildItem: (context, index,
                                                      item) =>
                                                  Padding(
                                                      padding:
                                                          const EdgeInsets.all(
                                                              8.0),
                                                      child: PlaylistInList(
                                                        playlist: item,
                                                        canDeleteVideos: false,
                                                        isTv: true,
                                                        // cameFromSearch: true,
                                                      )),
                                            ),
                                          ],
                                        ),
                                      ))
                                    ],
                                  ),
                          ),
                        ),
                      )
                    ],
                  );
                },
              );
            }),
          ),
        ),
      ),
    );
  }

  void _openChannel(BuildContext context, Channel c) {
    AutoRouter.of(context).push(TvChannelRoute(channelId: c.authorId));
  }
}
