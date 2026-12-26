import 'dart:async';

import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/utils/states/select_list.dart';
import 'package:clipious/utils/views/components/select_list_dialog.dart';
import 'package:clipious/utils/views/tv/components/searchable_dynamic_select_from_list.dart';
import 'package:clipious/utils/views/tv/components/select_from_list.dart';
import 'package:clipious/utils/views/tv/components/tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final current in [0, 220, 248, -1]) {
    testWidgets(
        'TV choices focus the saved option and select a neighbor ($current)',
        (tester) async {
      String? chosen;
      final options = List.generate(249, (i) => 'Country $i');
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TvSelectFromListScreen(
                    title: 'Markets',
                    options: options,
                    selected: 'Country $current',
                    onSelect: (value) => chosen = value,
                  ),
                )),
            child: const Text('Open'),
          ),
        ),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final active = current < 0 ? 0 : current;
      final tile = find.widgetWithText(ListTile, options[active]);
      expect(tile.hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(tile).selected, isTrue);
      expect(
          find.byIcon(Icons.done), current < 0 ? findsNothing : findsOneWidget);
      expect(
          tester
              .widget<IndexedSemantics>(find.ancestor(
                  of: tile, matching: find.byType(IndexedSemantics)))
              .index,
          active);
      final up = active > 0;
      await tester.sendKeyEvent(
          up ? LogicalKeyboardKey.arrowUp : LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(chosen, options[up ? active - 1 : 1]);
      expect(find.text('Open'), findsOneWidget);
    });
  }

  test('older search results cannot replace the latest query', () async {
    final cubit = SelectListCubit<String>(const SelectListState());
    addTearDown(cubit.close);
    final old = Completer<List<String>>();
    final current = Completer<List<String>>();
    final first = cubit.filterItems((_) => old.future, null, null, 'a');
    final second = cubit.filterItems((_) => current.future, null, null, 'ab');
    current.complete(['current']);
    await second;
    old.complete(['old']);
    await first;
    expect(cubit.state.filteredItems, ['current']);
    expect(cubit.state.loading, isFalse);
  });

  test('stale failures cannot stop a newer search', () async {
    final cubit = SelectListCubit<String>(const SelectListState());
    addTearDown(cubit.close);
    final old = Completer<List<String>>();
    final current = Completer<List<String>>();
    final first = cubit.filterItems((_) => old.future, null, null, 'a');
    final second = cubit.filterItems((_) => current.future, null, null, 'ab');
    old.completeError(StateError('offline'));
    await first;
    expect(cubit.state.loading, isTrue);
    expect(cubit.state.hasError, isFalse);
    current.complete(['current']);
    await second;
    expect(cubit.state.filteredItems, ['current']);
  });

  test('a failed query clears loading and a later query recovers', () async {
    final cubit = SelectListCubit<String>(
        const SelectListState(filteredItems: ['previous']));
    addTearDown(cubit.close);
    await cubit.filterItems(
        (_) async => throw StateError('offline'), null, null, 'first');
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.hasError, isTrue);
    expect(cubit.state.filteredItems, ['previous']);
    await cubit.filterItems((_) async => ['new'], null, null, 'next');
    expect(cubit.state.hasError, isFalse);
    expect(cubit.state.filteredItems, ['new']);
  });

  for (final fails in [false, true]) {
    test('closing ignores pending ${fails ? 'failures' : 'results'}', () async {
      final cubit = SelectListCubit<String>(const SelectListState());
      final response = Completer<List<String>>();
      final search = cubit.filterItems((_) => response.future, null, null, 'a');
      await cubit.close();
      if (fails) {
        response.completeError(StateError('offline'));
      } else {
        response.complete(['result']);
      }
      await search;
      await cubit.filterItems(
          (_) => throw StateError('must not run'), null, null, 'closed');
    });
  }

  test('local filtering supersedes an outstanding remote query', () async {
    final cubit = SelectListCubit<String>(const SelectListState());
    addTearDown(cubit.close);
    final response = Completer<List<String>>();
    final pending = cubit.filterItems((_) => response.future, null, null, 'a');
    await cubit.filterItems(null, (query, value) => value.contains(query),
        ['first', 'second'], 'sec');
    response.complete(['old']);
    await pending;
    expect(cubit.state.filteredItems, ['second']);
  });

  for (final isTv in [false, true]) {
    testWidgets('${isTv ? 'TV' : 'phone'} selector shows recoverable failures',
        (tester) async {
      var fail = true;
      Future<List<String>> search(String query) async {
        if (fail) throw StateError('offline');
        return [query];
      }

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: isTv
            ? SearchableSelectFromListScreen<String>(
                title: 'Channel',
                fetchItems: search,
                onSelect: (_) {},
                titleBuilder: (item) => item,
                descriptionBuilder: (_) => null,
              )
            : SelectList<String>(
                title: 'Channel',
                values: null,
                asyncSearch: search,
                itemBuilder: (item, _) => Text(item),
                onSelect: (_) {},
              ),
      ));
      Future<void> submit(String query) async {
        if (isTv) {
          tester
              .widget<TvTextField>(find.byType(TvTextField))
              .onSubmitted!(query);
        } else {
          await tester.enterText(find.byType(TextField), query);
        }
        await tester.pumpAndSettle();
      }

      await submit('first');
      expect(find.text('Error'), findsOneWidget);
      fail = false;
      await submit('second');
      expect(find.text('Error'), findsNothing);
      expect(find.text('second'), findsWidgets);
      final controller = isTv
          ? tester.widget<TvTextField>(find.byType(TvTextField)).controller
          : null;
      await tester.pumpWidget(const SizedBox.shrink());
      if (controller != null) {
        expect(() => controller.addListener(() {}), throwsFlutterError);
      }
    });
  }
}
