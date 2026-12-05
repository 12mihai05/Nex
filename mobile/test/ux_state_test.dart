import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/data/api_client.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/screens/search_screen.dart';

import 'library_restore_test.dart';

class DelayedApi extends OfflineCatalogApi {
  final countries = <String, Completer<List<Map<String, dynamic>>>>{};
  final searches = <String, Completer<List<ContentItem>>>{};
  final paginatedQueries = <String>{};
  int saves = 0;
  @override
  Future<void> saveSettings(Map<String, dynamic> data) async {
    saves++;
  }

  @override
  Future<List<Map<String, dynamic>>> list(String path) {
    if (path.startsWith('/api/providers?')) {
      return (countries[path.split('=').last] ??= Completer()).future;
    }
    return super.list(path);
  }

  @override
  Future<TitleSearchPage> searchPage(String query, int page) async => (
    items: await (searches[page == 1 ? query : '$query:$page'] ??= Completer())
        .future,
    hasMore: page == 1 && paginatedQueries.contains(query),
  );
}

void main() {
  testWidgets('Home search offers the next page after an empty first page', (
    tester,
  ) async {
    final api = DelayedApi()..paginatedQueries.add('Line of Fire');
    final c = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(c.dispose);
    await c.read(appControllerProvider.notifier).restoreSession();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: SearchScreen()),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Line of Fire');
    await tester.pump(const Duration(milliseconds: 350));
    api.searches['Line of Fire']!.complete([]);
    await tester.pump();
    expect(find.text('No titles on this page.'), findsOneWidget);

    await tester.tap(find.text('Load more'));
    await tester.pump();
    expect(find.text('Loading more…'), findsOneWidget);
    api.searches['Line of Fire:2']!.complete([
      ContentItem.fromJson({
        'id': 395991,
        'mediaType': 'movie',
        'title': 'Only the Brave',
        'matchedTitle': 'Line of Fire',
      }),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Only the Brave'), findsOneWidget);
    expect(find.text('Also called Line of Fire'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
  });

  test('country selection is immediate, avoids writes, ignores obsolete provider replies', () async {
    final api = DelayedApi();
    final c = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(c.dispose);
    final controller = c.read(appControllerProvider.notifier);
    await controller.restoreSession();
    final first = controller.updateOnboardingCountry('FR');
    expect(c.read(appControllerProvider).country, 'FR');
    final second = controller.updateOnboardingCountry('GB');
    expect(c.read(appControllerProvider).country, 'GB');
    expect(api.saves, 0);
    api.countries['GB']!.complete([
      {'id': 8, 'name': 'British service'},
    ]);
    await second;
    api.countries['FR']!.complete([
      {'id': 9, 'name': 'French service'},
    ]);
    await first;
    expect(c.read(appControllerProvider).country, 'GB');
    expect(controller.availableServices, {8: 'British service'});
    await controller.updateOnboardingCountry('FR');
    expect(controller.availableServices, {9: 'French service'});
  });
  test(
    'old search replies cannot overwrite the latest query or cleared results',
    () async {
      final api = DelayedApi();
      final c = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(c.dispose);
      final controller = c.read(appControllerProvider.notifier);
      await controller.restoreSession();
      final first = controller.search('old');
      final second = controller.search('new');
      api.searches['new']!.complete([
        ContentItem.fromJson({'id': 2, 'mediaType': 'movie', 'title': 'New'}),
      ]);
      await second;
      api.searches['old']!.complete([
        ContentItem.fromJson({'id': 1, 'mediaType': 'movie', 'title': 'Old'}),
      ]);
      await first;
      expect(c.read(appControllerProvider).searchResults.single.title, 'New');
      final third = controller.search('pending');
      await controller.search('');
      api.searches['pending']!.complete([]);
      await third;
      expect(c.read(appControllerProvider).searchResults, isEmpty);
    },
  );

  test('search pagination ignores stale pages and preserves distinct title identities', () async {
    final api = DelayedApi()..paginatedQueries.addAll(['old', 'new']);
    final c = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(c.dispose);
    final controller = c.read(appControllerProvider.notifier);
    await controller.restoreSession();
    ContentItem title(int id, String type) => ContentItem.fromJson({
      'id': id,
      'mediaType': type,
      'title': 'Same name',
    });

    final first = controller.search('old');
    api.searches['old']!.complete([title(1, 'movie')]);
    await first;
    final oldMore = controller.loadMoreSearch();
    expect(c.read(appControllerProvider).searchLoadingMore, isTrue);

    final next = controller.search('new');
    api.searches['new']!.complete([title(2, 'movie')]);
    await next;
    expect(c.read(appControllerProvider).searchLoadingMore, isFalse);
    final newMore = controller.loadMoreSearch();
    await controller.loadMoreSearch();

    api.searches['old:2']!.complete([title(3, 'movie')]);
    await oldMore;
    expect(c.read(appControllerProvider).searchLoadingMore, isTrue);
    expect(
      c.read(appControllerProvider).searchResults.map((item) => item.key),
      ['movie:2'],
    );

    final series = title(2, 'series');
    api.searches['new:2']!.complete([title(2, 'movie'), series, series]);
    await newMore;
    final result = c.read(appControllerProvider);
    expect(result.searchResults.map((item) => item.key), [
      'movie:2',
      'series:2',
    ]);
    expect(result.searchHasMore, isFalse);
    expect(result.searchLoadingMore, isFalse);
  });
}
