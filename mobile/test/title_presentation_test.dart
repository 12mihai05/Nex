import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nex/src/core/router.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:nex/src/widgets/artwork.dart';
import 'package:nex/src/widgets/content_card.dart';

import 'release_features_test.dart' show ReleaseApi, viewer;

const earlyExplanation = 'Its premise touches on found family.';
const lateExplanation = 'Its catalog details suggest a cerebral tone.';
const updatedExplanation = 'It matches your preference for a quiet drama.';
const longService = 'International Film Library and Streaming Collection';
const presentationSurface = ValueKey('presentation-surface');

Map<String, dynamic> recommendation(int id, {String? explanation}) => {
  'item': {
    'id': id,
    'mediaType': 'movie',
    'title': 'Movie $id',
    'overview': 'Movie premise.',
    'metadataOnly': true,
  },
  'reason': 'Generic fallback.',
  'explanation': explanation,
};

class RecommendationApi extends ReleaseApi {
  String early = earlyExplanation, late = lateExplanation;

  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    if (path == '/api/discovery?batch=0') {
      return [
        {
          'id': 'first',
          'title': 'First picks',
          'items': [recommendation(42, explanation: early)],
        },
      ];
    }
    if (path == '/api/discovery?batch=1') {
      return [
        {
          'id': 'later',
          'title': 'Later picks',
          'items': [recommendation(43, explanation: late)],
        },
      ];
    }
    return super.list(path);
  }

  @override
  Future<ContentItem> title(String type, int id) async => ContentItem.fromJson({
    'id': id,
    'mediaType': type,
    'title': 'Movie $id',
    'overview': 'Fresh title metadata.',
  });

  @override
  Future<Map<String, dynamic>> object(String path) async =>
      path.endsWith('/extras') ? <String, dynamic>{} : super.object(path);

  @override
  Future<Map<String, dynamic>> surprise({
    int? maxMinutes,
    int? minMinutes,
    String mediaType = 'any',
    String? genre,
    String? mood,
    Set<int> excluded = const {},
    Set<int>? providers,
    String watchStatus = 'new',
  }) async => recommendation(
    41,
    explanation: 'Its premise resembles a title you liked.',
  );
}

ContentItem poster(String access, int id, {bool owned = false}) =>
    ContentItem.fromJson({
      'id': id,
      'title': 'Title $id',
      'year': 2017,
      'runtimeMinutes': 127,
      'rating': 8.6,
      'availability': [
        if (access.isNotEmpty)
          {
            'providerId': 8,
            'providerName': longService,
            'access': access,
            'owned': owned,
          },
      ],
    });

void main({
  bool native = false,
  Future<void> Function(WidgetTester, String)? capture,
}) {
  testWidgets(
    'the selected recommendation keeps its explanation and ordinary title opens omit it',
    (tester) async {
      if (!native) {
        await tester.binding.setSurfaceSize(const Size(410, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
      }
      final api = RecommendationApi();
      final container = await viewer(api);
      addTearDown(container.dispose);
      final controller = container.read(appControllerProvider.notifier);
      expect(
        controller.browseHero?.recommendationExplanation,
        earlyExplanation,
      );
      await controller.loadMoreHome();
      final late = controller.browseRows.last.items.single;
      expect(late.recommendationExplanation, lateExplanation);
      expect(
        (await controller.pickLive()).recommendationExplanation,
        contains('title you liked'),
      );

      router.go('/title/movie/43', extra: TitleRecommendation(late));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: RepaintBoundary(
            key: presentationSurface,
            child: MaterialApp.router(
              routerConfig: router,
              theme: NexTheme.dark,
              debugShowCheckedModeBanner: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fresh title metadata.'), findsOneWidget);
      expect(find.text(lateExplanation), findsOneWidget);
      expect(find.text('Generic fallback.'), findsNothing);
      if (capture != null) {
        await Scrollable.ensureVisible(
          find.text('Why this was picked').evaluate().single,
          alignment: .26,
        );
        await tester.pumpAndSettle();
        await capture(tester, 'title-why-picked');
      }

      api.late = updatedExplanation;
      await controller.refreshLive();
      await controller.loadMoreHome();
      await tester.pumpAndSettle();
      expect(
        controller.browseRows.last.items.single.recommendationExplanation,
        updatedExplanation,
      );
      expect(find.text(lateExplanation), findsOneWidget);
      expect(find.text(updatedExplanation), findsNothing);

      router.go('/title/movie/43', extra: late);
      await tester.pumpAndSettle();
      expect(find.text('Why this was picked'), findsNothing);
      expect(find.text(lateExplanation), findsNothing);
      final current = controller.browseRows.last.items.single;
      router.go('/title/movie/43', extra: TitleRecommendation(current));
      await tester.pumpAndSettle();
      expect(find.text(updatedExplanation), findsOneWidget);

      router.go('/title/movie/42');
      await tester.pumpAndSettle();
      expect(find.text(earlyExplanation), findsNothing);
    },
  );

  for (final (label, theme) in [
    ('dark', NexTheme.dark),
    ('light', NexTheme.light),
  ]) {
    testWidgets(
      'offer captions sit below posters at 200% text in $label mode',
      (tester) async {
        if (!native) {
          await tester.binding.setSurfaceSize(const Size(320, 680));
          addTearDown(() => tester.binding.setSurfaceSize(null));
        }
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final controller = container.read(appControllerProvider.notifier)
          ..enterDemo();
        final first = poster('rent', 1, owned: true);
        await controller.toggleWatchlist(first);
        await controller.markWatched(first);
        final offers = [
          first,
          poster('buy', 2),
          poster('ads', 3),
          poster('', 4),
        ];
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: RepaintBoundary(
              key: presentationSurface,
              child: MaterialApp(
                theme: theme,
                debugShowCheckedModeBanner: false,
                home: Scaffold(
                  body: MediaQuery(
                    data: MediaQueryData(textScaler: TextScaler.linear(2)),
                    child: Builder(
                      builder: (context) => SizedBox(
                        height: ContentCard.shelfHeight(context),
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: offers.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, index) => ContentCard(
                            key: ValueKey(offers[index].id),
                            item: offers[index],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byKey(const ValueKey(1));
        final artwork = find.descendant(
          of: card,
          matching: find.byType(Artwork),
        );
        final caption = find.text('Rent · $longService');
        expect(
          find.descendant(of: card, matching: find.text('Seen')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.byTooltip('Want to see')),
          findsOneWidget,
        );
        expect(
          tester.getTopLeft(caption).dy,
          greaterThan(tester.getBottomLeft(artwork).dy),
        );
        expect(
          tester.getTopLeft(caption).dy,
          greaterThan(tester.getTopLeft(find.textContaining('★ 8.6').first).dy),
        );
        expect(
          find.byTooltip('Rent · $longService. Your service'),
          findsOneWidget,
        );
        expect(find.text('Buy · $longService'), findsOneWidget);
        expect(tester.getSize(artwork).aspectRatio, closeTo(2 / 3, .01));
        await capture?.call(tester, 'poster-captions-$label');

        await tester.drag(find.byType(ListView), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(find.text('Free with ads · $longService'), findsOneWidget);
        expect(find.byKey(const ValueKey(4)), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
