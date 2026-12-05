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
  LibraryApi({this.scanServices});

  final FutureOr<Map<String, dynamic>> Function(int offset)? scanServices;
  final requests = <Map<String, String>>[];
  int titleLookups = 0;
  Completer<Map<String, dynamic>>? slowSearch;

  @override
  Future<Map<String, dynamic>> settings() async => {
    ...await super.settings(),
    'services': [
      {'providerId': 8, 'providerName': 'Netflix'},
    ],
  };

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
    if (parameters['providers'] == '8') return scanServices!(offset);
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

Map<String, dynamic> scanBatch({int? next, Iterable<int> ids = const []}) => {
  'items': [
    for (final id in ids)
      {'id': id, 'title': 'Service title $id', 'mediaType': 'movie'},
  ],
  'total': 96,
  'hasMore': next != null,
  'nextCursor': next?.toString(),
};

Future<void> showLibrary(
  WidgetTester tester,
  LibraryApi api, {
  required bool watched,
}) async {
  final container = ProviderContainer(
    overrides: [nexApiClientProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);
  await container.read(appControllerProvider.notifier).restoreSession();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: LibraryScreen(watched: watched)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> applyServiceFilter(WidgetTester tester) async {
  await tester.tap(find.text('Filters'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('On my streaming services'));
  await tester.tap(find.text('On my streaming services'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Show titles'));
  await tester.tap(find.text('Show titles'));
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
      '${watched ? 'Seen' : 'Want'} automatically scans sparse service matches and pauses when the grid is filled',
      (tester) async {
        final nextBatch = Completer<Map<String, dynamic>>();
        final api = LibraryApi(
          scanServices: (offset) => switch (offset) {
            5 => scanBatch(next: 6, ids: [1]),
            6 => nextBatch.future,
            7 => scanBatch(ids: [22]),
            _ => scanBatch(next: offset + 1),
          },
        );
        await showLibrary(tester, api, watched: watched);
        await applyServiceFilter(tester);
        await tester.pump(const Duration(milliseconds: 400));
        for (var frame = 0; frame < 10; frame++) {
          await tester.pump();
        }
        final requests = api.requests.where((r) => r['providers'] == '8');
        expect(requests.map((r) => r['cursor']), [
          null,
          '1',
          '2',
          '3',
          '4',
          '5',
          '6',
        ]);
        expect(requests.map((r) => r['shelf']).toSet(), {
          watched ? 'seen' : 'watchlist',
        });
        expect(find.text('Service title 1'), findsOneWidget);
        expect(
          find.byType(CircularProgressIndicator, skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('Continue checking saved titles'), findsNothing);
        expect(find.text('No matching titles in your library.'), findsNothing);
        nextBatch.complete(
          scanBatch(next: 7, ids: List.generate(20, (i) => i + 2)),
        );
        await tester.pumpAndSettle();
        expect(requests.length, 7);
        await tester.scrollUntilVisible(
          find.widgetWithText(ContentCard, 'Service title 22'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(requests.last['cursor'], '7');
        expect(requests.length, 8);
      },
    );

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

  testWidgets('service scans show no matches only after reaching the end', (
    tester,
  ) async {
    final api = LibraryApi(
      scanServices: (offset) => scanBatch(next: offset < 9 ? offset + 1 : null),
    );
    await showLibrary(tester, api, watched: false);
    await applyServiceFilter(tester);
    await tester.pumpAndSettle();
    expect(api.requests.where((r) => r['providers'] == '8').length, 10);
    expect(find.text('No matching titles in your library.'), findsOneWidget);
    expect(find.text('Clear filters'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets(
    'service scans pause on an error and retry from the same cursor',
    (tester) async {
      var failedOnce = false;
      final api = LibraryApi(
        scanServices: (offset) {
          if (offset == 4 && !failedOnce) {
            failedOnce = true;
            throw StateError('Temporary error');
          }
          return switch (offset) {
            3 => scanBatch(next: 4, ids: [1]),
            5 => scanBatch(ids: [2]),
            _ => scanBatch(next: offset + 1),
          };
        },
      );
      await showLibrary(tester, api, watched: true);
      await applyServiceFilter(tester);
      await tester.pumpAndSettle();
      expect(api.requests.last['cursor'], '4');
      expect(find.text('Service title 1'), findsOneWidget);
      expect(
        find.text('Could not load your library.', skipOffstage: false),
        findsOneWidget,
      );
      final retry = find.text('Try again', skipOffstage: false);
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.requests.map((r) => r['cursor']).toList().reversed.take(3), [
        '5',
        '4',
        '4',
      ]);
      expect(find.text('Service title 1'), findsOneWidget);
      expect(find.text('Service title 2'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    },
  );

  testWidgets('a repeated service cursor stops automatic scanning', (
    tester,
  ) async {
    final api = LibraryApi(
      scanServices: (offset) => scanBatch(next: offset == 1 ? 2 : 1),
    );
    await showLibrary(tester, api, watched: false);
    await applyServiceFilter(tester);
    await tester.pumpAndSettle();
    expect(
      api.requests.where((r) => r['providers'] == '8').map((r) => r['cursor']),
      [null, '1', '2'],
    );
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets(
    'a stale service scan cannot show results or resume after clearing the filter',
    (tester) async {
      final delayed = Completer<Map<String, dynamic>>();
      final api = LibraryApi(
        scanServices: (offset) =>
            offset == 4 ? delayed.future : scanBatch(next: offset + 1),
      );
      await showLibrary(tester, api, watched: false);
      await applyServiceFilter(tester);
      await tester.pump(const Duration(milliseconds: 400));
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump();
      }
      expect(api.requests.last['cursor'], '4');
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(api.requests.last['providers'], isNull);
      expect(find.text('Saved title 1'), findsOneWidget);
      final count = api.requests.length;
      delayed.complete(scanBatch(next: 5, ids: [1]));
      await tester.pumpAndSettle();
      expect(api.requests.length, count);
      expect(find.text('Service title 1'), findsNothing);
      expect(find.text('Saved title 1'), findsOneWidget);
    },
  );
}
