import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/router.dart';
import 'package:nex/src/data/api_client.dart';
import 'package:nex/src/models/cast_credit.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/models/people.dart';

import 'release_features_test.dart' show ReleaseApi, viewer;

const qaSurface = ValueKey('actor-qa-surface');

const anna = PersonSummary(id: 1, name: 'Anna Test', knownFor: ['First film']);
const anotherAnna = PersonSummary(
  id: 3,
  name: 'Anna Test',
  knownFor: ['Other film'],
);
const alex = PersonSummary(id: 2, name: 'Alex Test');
const max = PersonSummary(id: 4, name: 'Max Test');

ContentItem movie(int id, String title, {List<CastCredit>? cast}) =>
    ContentItem(
      id: id,
      mediaType: MediaType.movie,
      title: title,
      overview: 'A test premise.',
      genres: const [],
      moods: const [],
      availability: const [],
      castCredits: cast,
    );

typedef FilmographyRequest = ({
  int id,
  String mediaType,
  int? genre,
  List<int> coStars,
  String? query,
  String? after,
});

class ActorApi extends ReleaseApi {
  final people = <String, Completer<PeopleSearchPage>>{};
  final requests = <FilmographyRequest>[];
  bool failNextFilmography = false;

  @override
  Future<TitleSearchPage> searchPage(String query, int page) async =>
      (items: [movie(100, 'Title result')], hasMore: false);

  @override
  Future<PeopleSearchPage> searchPeople(String query, {int page = 1}) =>
      (people[page == 1 ? query : '$query/$page'] =
              Completer<PeopleSearchPage>())
          .future;

  @override
  Future<FilmographyPage> filmography(
    int id, {
    String mediaType = 'any',
    int? genre,
    int? coStar,
    Iterable<int> coStars = const [],
    String? query,
    String? after,
  }) async {
    requests.add((
      id: id,
      mediaType: mediaType,
      genre: genre,
      coStars: coStars.toList(),
      query: query,
      after: after,
    ));
    if (failNextFilmography) {
      failNextFilmography = false;
      throw StateError('Catalogue unavailable');
    }
    return FilmographyPage(
      person: id == 3 ? anotherAnna : anna,
      genres: const [FilmographyGenre(id: 18, name: 'Drama')],
      next: after == null && coStars.isEmpty && (query?.isEmpty ?? true)
          ? '2021-01-02/movie:42'
          : null,
      credits: [
        if (query == 'Later page' || after != null)
          FilmographyCredit(
            item: movie(43, 'Later page'),
            characters: const ['Driver'],
          )
        else if (coStars.isNotEmpty)
          FilmographyCredit(
            item: mediaType == 'series'
                ? ContentItem.fromJson({
                    'id': 42,
                    'mediaType': 'series',
                    'title': 'Shared series',
                  })
                : movie(42, 'Shared film'),
            characters: [mediaType == 'series' ? 'Self' : 'Scout'],
          )
        else
          FilmographyCredit(
            item: movie(42, 'First film'),
            characters: const ['Scout'],
          ),
      ],
    );
  }

  @override
  Future<ContentItem> title(String type, int id) async => movie(
    id,
    'Title detail',
    cast: const [
      CastCredit(
        id: 1,
        name: 'Anna Test',
        order: 0,
        character: 'Driver (voice)',
      ),
      CastCredit(id: 3, name: 'Anna Test', order: 1, character: 'Pilot'),
    ],
  );

  @override
  Future<Map<String, dynamic>> object(String path) async =>
      path.endsWith('/extras') ? <String, dynamic>{} : super.object(path);
}

Future<void> mount(
  WidgetTester tester,
  ActorApi api,
  String location, {
  required bool native,
  ThemeData? theme,
}) async {
  if (!native) {
    await tester.binding.setSurfaceSize(const Size(335, 744));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.view.physicalSize = const Size(335, 744);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  final container = await viewer(api);
  addTearDown(container.dispose);
  router.go(location);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: qaSurface,
        child: MaterialApp.router(
          routerConfig: router,
          debugShowCheckedModeBanner: false,
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.5)),
            child: child!,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main({
  bool native = false,
  ThemeData? theme,
  Future<void> Function(WidgetTester tester, String name)? capture,
}) {
  testWidgets(
    'People results ignore stale queries and preserve the search on Back',
    (tester) async {
      final api = ActorApi();
      await mount(tester, api, '/search', native: native, theme: theme);
      expect(find.text('Search movies and series by title'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Title result');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(GridView, 'Title result'), findsOneWidget);
      await capture?.call(tester, 'actor-01-title-search');
      await tester.tap(find.text('People'));
      await tester.pumpAndSettle();
      final query = find.byType(TextField);
      await tester.enterText(query, 'Anna');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(query, 'Anna Test');
      await tester.pump(const Duration(milliseconds: 350));
      api.people['Anna Test']!.complete((people: [anna], hasMore: true));
      await tester.pumpAndSettle();
      api.people['Anna']!.complete((people: [alex], hasMore: false));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Load more people'));
      await tester.pump();
      api.people['Anna Test/2']!.complete((
        people: [anna, anotherAnna],
        hasMore: false,
      ));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Anna Test'), findsNWidgets(2));
      expect(find.text('Alex Test'), findsNothing);
      await capture?.call(tester, 'actor-02-people-search');
      await tester.tap(find.text('First film'));
      await tester.pumpAndSettle();
      expect(api.requests.first.id, 1);
      expect(find.text('Filmography'), findsOneWidget);
      expect(find.text('Anna Test'), findsOneWidget);

      expect(api.requests.last.after, '2021-01-02/movie:42');
      expect(find.text('Load more'), findsNothing);
      expect(find.text('Later page'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Later page');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(api.requests.last.query, 'Later page');
      expect(api.requests.last.after, isNull);
      expect(find.text('First film'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Anna Test'), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cast portraits use IDs and filmography combines filters, retries and restores Back',
    (tester) async {
      final api = ActorApi()..failNextFilmography = true;
      final semantics = tester.ensureSemantics();
      await mount(tester, api, '/title/movie/42', native: native, theme: theme);
      final pilot = find.bySemanticsLabel('Anna Test as Pilot');
      await tester.ensureVisible(find.text('Cast & crew'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(pilot);
      await tester.pumpAndSettle();
      await capture?.call(tester, 'actor-03-cast-portraits');
      await tester.tap(pilot);
      semantics.dispose();
      await tester.pumpAndSettle();
      expect(api.requests.single.id, 3);
      expect(find.text('Filmography could not be loaded.'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(ChoiceChip, 'Movies'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ActionChip, 'Genre'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Drama'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ActionChip, 'Co-star'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search people by name').last,
        'Alex Test',
      );
      await tester.pump(const Duration(milliseconds: 350));
      api.people['Alex Test']!.complete((people: [alex], hasMore: false));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Alex Test'));
      await tester.pumpAndSettle();
      expect(api.requests.last.mediaType, 'movie');
      expect(api.requests.last.genre, 18);
      expect(api.requests.last.coStars, [2]);
      expect(api.requests.last.after, isNull);

      await capture?.call(tester, 'actor-04-shared-movie');
      await tester.tap(find.widgetWithText(ActionChip, 'Add co-star'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search people by name').last,
        'Test',
      );
      await tester.pump(const Duration(milliseconds: 350));
      api.people['Test']!.complete((people: [alex, max], hasMore: false));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Alex Test'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Max Test'));
      await tester.pumpAndSettle();
      expect(api.requests.last.coStars, [2, 4]);
      final chip = find.widgetWithText(InputChip, 'Max Test');
      tester.widget<InputChip>(chip).onDeleted!();
      await tester.pumpAndSettle();
      expect(api.requests.last.coStars, [2]);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Series'));
      await tester.pumpAndSettle();
      expect(find.text('Shared series'), findsOneWidget);
      expect(
        find.text('Shared series credits apply to the series as a whole.'),
        findsOneWidget,
      );
      expect(find.text('Series · Self'), findsOneWidget);
      await capture?.call(tester, 'actor-05-shared-series');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Movies'));
      await tester.pumpAndSettle();

      final shared = find.text('Shared film');
      await tester.ensureVisible(shared);
      await tester.tap(shared);
      await tester.pumpAndSettle();
      expect(find.text('Title detail'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(InputChip, 'Drama'), findsOneWidget);
      expect(find.widgetWithText(InputChip, 'Alex Test'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Movies'))
            .selected,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
