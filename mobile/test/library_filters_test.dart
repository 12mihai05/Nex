import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/screens/library_screen.dart';
import 'package:nex/src/widgets/catalog_filter_sheet.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:nex/src/widgets/content_card.dart';

import 'library_restore_test.dart' show OfflineCatalogApi;

ContentItem title(int id, {String mediaType = 'movie', int? runtime = 100}) =>
    ContentItem.fromJson({
      'id': id,
      'mediaType': mediaType,
      'title': 'Saved title $id',
      'genres': ['Drama'],
      'runtimeMinutes': runtime,
      'availability': [
        {'providerId': 8, 'providerName': 'Netflix', 'access': 'included'},
      ],
    });

class LibraryApi extends OfflineCatalogApi {
  final requests = <Map<String, String>>[];
  int titleLookups = 0;
  Completer<Map<String, dynamic>>? slowSearch;
  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    if (path == '/api/me/history' || path == '/api/me/watchlist') {
      return List.generate(
        96,
        (i) => {
          'tmdbId': i + 1,
          'mediaType': 'movie',
          'titleSnapshot': 'Saved title ${i + 1}',
        },
      );
    }
    return [];
  }

  @override
  Future<ContentItem> title(String type, int id) async {
    titleLookups++;
    return titleFixture(id);
  }

  static ContentItem titleFixture(int id) => ContentItem.fromJson({
    'id': id,
    'title': 'Saved title $id',
    'mediaType': 'movie',
    'genres': ['Drama'],
    'runtimeMinutes': id < 75 ? 80 : 110,
  });

  @override
  Future<Map<String, dynamic>> object(String path) async {
    final uri = Uri.parse(path);
    if (uri.path != '/api/me/library') return super.object(path);
    final parameters = uri.queryParameters;
    requests.add(parameters);
    if (parameters['q'] == 'previous') return slowSearch!.future;
    final offset = int.tryParse(parameters['cursor'] ?? '') ?? 0;
    final limit = int.parse(parameters['limit']!);
    final minimum = int.tryParse(parameters['min'] ?? '');
    final query = parameters['q'] ?? '';
    final ids = [
      for (var id = 1; id <= 96; id++)
        if (libraryMatches(titleFixture(id), query: query, minimum: minimum))
          id,
    ];
    if (parameters['cursor'] == null && minimum != null) {
      return {'items': [], 'total': 96, 'hasMore': true, 'nextCursor': '0'};
    }
    final page = ids.skip(offset).take(limit).toList();
    return {
      'items': [
        for (final id in page)
          {
            'id': id,
            'title': 'Saved title $id',
            'mediaType': 'movie',
            'genres': ['Drama'],
            'runtimeMinutes': id < 75 ? 80 : 110,
            'posterUrl': 'https://image.tmdb.org/t/p/w342/test-$id.jpg',
          },
      ],
      'total': 96,
      'hasMore': offset + page.length < ids.length,
      'nextCursor': '${offset + page.length}',
    };
  }
}

void main() {
  testWidgets('Seen renders paged artwork without per-title calls', (
    tester,
  ) async {
    final api = LibraryApi();
    final container = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    await container.read(appControllerProvider.notifier).restoreSession();
    Widget screen() => UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: LibraryScreen(watched: true)),
    );
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(api.titleLookups, 0);
    expect(
      tester
          .widgetList<ContentCard>(find.byType(ContentCard))
          .first
          .item
          .posterUrl,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(api.titleLookups, 0);
  });
  testWidgets('a late response cannot overwrite a newer search', (
    tester,
  ) async {
    final api = LibraryApi()..slowSearch = Completer();
    final c = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(c.dispose);
    await c.read(appControllerProvider.notifier).restoreSession();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: LibraryScreen(watched: true)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'previous');
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.requests.last['q'], 'previous');
    await tester.enterText(find.byType(TextField), 'Saved title 96');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ContentCard, 'Saved title 96'), findsOneWidget);
    api.slowSearch!.complete({
      'items': [
        {'id': 112, 'title': 'Stale result', 'mediaType': 'movie'},
      ],
      'hasMore': false,
    });
    await tester.pumpAndSettle();
    expect(find.text('Stale result'), findsNothing);
    expect(find.widgetWithText(ContentCard, 'Saved title 96'), findsOneWidget);
  });
  test('library filters combine type, genre, runtime, title and included services without guessing unknowns', () {
    final movie = title(1);
    expect(
      libraryMatches(
        movie,
        type: 'movie',
        genre: 'Drama',
        minimum: 90,
        maximum: 110,
        providers: {8},
        query: 'saved',
      ),
      isTrue,
    );
    expect(libraryMatches(movie, providers: {119}), isFalse);
    expect(libraryMatches(movie, genre: 'Horror'), isFalse);
    expect(libraryMatches(title(1, mediaType: 'series'), minimum: 90), isFalse);
    expect(libraryMatches(title(1, runtime: null), minimum: 90), isFalse);
    expect(libraryMatches(movie, type: 'series'), isFalse);
  });
  testWidgets(
    'library service filtering is explicit and omits Home viewing and Upcoming controls',
    (tester) async {
      CatalogFilters? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showModalBottomSheet<CatalogFilters>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => const CatalogFilterSheet(
                      type: 'movie',
                      libraryMode: true,
                      services: {8: 'Netflix', 119: 'Prime'},
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('New to me'), findsNothing);
      expect(find.text('Upcoming in cinemas'), findsNothing);
      await tester.ensureVisible(find.text('On my streaming services'));
      await tester.tap(find.text('On my streaming services'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show titles'));
      await tester.tap(find.text('Show titles'));
      await tester.pumpAndSettle();
      expect(result?.providers, {8, 119});
    },
  );
  for (final watched in [false, true]) {
    testWidgets(
      '${watched ? 'Seen' : 'Want to see'} fills a matching page past an empty scan and preserves flags',
      (tester) async {
        final api = LibraryApi();
        final c = ProviderContainer(
          overrides: [nexApiClientProvider.overrideWithValue(api)],
        );
        addTearDown(c.dispose);
        await c.read(appControllerProvider.notifier).restoreSession();
        api.requests.clear();
        final beforeSeen = Set.of(c.read(appControllerProvider).watched),
            beforeSaved = Set.of(c.read(appControllerProvider).watchlist);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(home: LibraryScreen(watched: watched)),
          ),
        );
        await tester.pumpAndSettle();
        expect(api.requests.length, 1);
        expect(
          tester
              .widgetList<ContentCard>(find.byType(ContentCard))
              .any((card) => card.item.posterUrl != null),
          isTrue,
        );
        expect(find.byTooltip('Find a title to add'), findsNothing);
        await tester.tap(find.text('Filters'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == 'Minimum',
          ),
          '90',
        );
        await tester.ensureVisible(find.text('Show titles'));
        await tester.tap(find.text('Show titles'));
        await tester.pumpAndSettle();
        expect(api.requests.length, 3);
        expect(api.requests[1]['min'], '90');
        expect(api.requests[2]['cursor'], '0');
        expect(api.requests[2]['limit'], '20');
        expect(find.text('Saved title 75'), findsOneWidget);
        expect(find.text('Saved title 1'), findsNothing);
        await tester.scrollUntilVisible(
          find.widgetWithText(ContentCard, 'Saved title 96'),
          300,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(api.requests.last['cursor'], '20');
        expect(find.text('Load more titles'), findsNothing);
        expect(api.titleLookups, 0);
        expect(c.read(appControllerProvider).watched, beforeSeen);
        expect(c.read(appControllerProvider).watchlist, beforeSaved);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
