import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/search/models/search_date.dart';
import 'package:clipious/search/models/search_duration.dart';
import 'package:clipious/search/models/search_sort_by.dart';

import '../../states/search_filter.dart';

class SearchFiltersButton extends StatelessWidget {
  final SearchFiltersState initialFilters;
  final ValueChanged<SearchFiltersState> onChanged;

  const SearchFiltersButton({
    super.key,
    required this.initialFilters,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final activeFilters = [
      initialFilters.date != SearchDate.any,
      initialFilters.duration != SearchDuration.any,
      initialFilters.sortBy != SearchSortBy.relevance,
    ].where((active) => active).length;
    return IconButton(
      tooltip: locals.searchFilterOptions,
      onPressed: () {
        showDialog(
          animationStyle: AppMotion.dialogStyle(context),
          context: context,
          barrierDismissible: false,
          useRootNavigator: false,
          builder: (BuildContext context) {
            return BlocProvider(
              create: (context) => SearchFiltersCubit(initialFilters),
              child: BlocBuilder<SearchFiltersCubit, SearchFiltersState>(
                builder: (context, state) {
                  final cubit = context.read<SearchFiltersCubit>();
                  return AlertDialog(
                    content: SingleChildScrollView(
                      child: ListBody(children: <Widget>[
                        _filterGroup<SearchDate>(
                          title: locals.searchUploadDate,
                          options: SearchDate.values,
                          selected: state.date,
                          label: (option) => option.getLabel(locals),
                          onChanged: cubit.setDate,
                        ),
                        _filterGroup<SearchDuration>(
                          title: locals.searchDuration,
                          options: SearchDuration.values,
                          selected: state.duration,
                          label: (option) => option.getLabel(locals),
                          onChanged: cubit.setDuration,
                        ),
                        _filterGroup<SearchSortBy>(
                          title: locals.searchSortBy,
                          options: SearchSortBy.values,
                          selected: state.sortBy,
                          label: (option) => option.getLabel(locals),
                          onChanged: cubit.setSortBy,
                        ),
                      ]),
                    ),
                    actions: <Widget>[
                      TextButton(
                        child: Text(locals.cancel),
                        onPressed: () {
                          Navigator.of(context).pop();
                        },
                      ),
                      TextButton(
                        child: Text(locals.ok),
                        onPressed: () {
                          onChanged(state);
                          Navigator.of(context).pop();
                        },
                      ),
                    ],
                  );
                },
              ),
            );
          },
        );
      },
      icon: Badge.count(
        count: activeFilters,
        isLabelVisible: activeFilters != 0,
        child: const Icon(Icons.filter_list_alt),
      ),
    );
  }
}

Widget _filterGroup<T>({
  required String title,
  required Iterable<T> options,
  required T selected,
  required String Function(T) label,
  required ValueChanged<T?> onChanged,
}) =>
    RadioGroup<T>(
      groupValue: selected,
      onChanged: onChanged,
      child: ListBody(children: [
        Text(title),
        for (final option in options)
          RadioListTile<T>(
            value: option,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(label(option)),
          ),
      ]),
    );
