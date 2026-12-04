import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/widgets/content_row.dart';
import 'package:nex/src/widgets/skeleton.dart';

ContentRow shelf(String name, {int start = 0}) => ContentRow(name, null, [
  for (var i = 0; i < 20; i++)
    ContentItem.fromJson({
      'id': start + i,
      'mediaType': 'movie',
      'title': '$name $i',
    }),
]);

void main() {
  testWidgets('Home shelf loading and loaded cards align with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final theme in [NexTheme.light, NexTheme.dark]) {
      Future<void> show(Widget child) => tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.7)),
              child: child!,
            ),
            home: Scaffold(body: SingleChildScrollView(child: child)),
          ),
        ),
      );

      await show(const HomeSkeleton(showHero: false));
      final loadingTop = tester.getTopLeft(find.byType(ListView).first);
      await show(ContentShelf(row: shelf('For you')));
      final loadedTop = tester.getTopLeft(find.byType(ListView));
      expect(loadedTop.dx, loadingTop.dx);
      expect(loadedTop.dy, closeTo(loadingTop.dy, 1));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'new loaded rows start at the first card and returning rows retain only their own offset',
    (tester) async {
      final bucket = PageStorageBucket();
      Future<void> show(Widget child) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: PageStorage(
                  bucket: bucket,
                  child: KeyedSubtree(
                    key: const PageStorageKey('streaming-feed'),
                    child: SingleChildScrollView(child: child),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      ScrollPosition position() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ContentShelf),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;

      await show(ContentShelf(row: shelf('First')));
      await tester.drag(find.byType(ListView), const Offset(-1700, 0));
      await tester.pumpAndSettle();
      final firstOffset = position().pixels;
      expect(firstOffset, greaterThan(500));

      await show(const HomeSkeleton(showHero: false));
      await show(ContentShelf(row: shelf('New batch', start: 100)));
      expect(position().pixels, 0);

      await show(ContentShelf(row: shelf('First')));
      expect(position().pixels, closeTo(firstOffset, .1));

      await show(ContentShelf(row: shelf('First', start: 200)));
      expect(
        position().pixels,
        0,
        reason: 'Refreshed contents must not inherit the old set’s position',
      );
    },
  );
}
