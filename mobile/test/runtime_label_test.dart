import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/runtime_label.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/models/tv_program.dart';
import 'package:nex/src/widgets/content_card.dart';

void main() {
  test('content runtimes use hours and minutes', () {
    final cases = <num?, String?>{
      null: null,
      0: null,
      -1: null,
      1: '1 m',
      59: '59 m',
      59.5: null,
      60: '1 h',
      61: '1 h 1 m',
      120: '2 h',
      140: '2 h 20 m',
      1441: '24 h 1 m',
    };
    for (final entry in cases.entries) {
      expect(runtimeLabel(entry.key), entry.value, reason: '${entry.key}');
    }
  });

  test('metadata omits unknown fields and preserves season counts', () {
    ContentItem item(Map<String, Object?> metadata) =>
        ContentItem.fromJson({'id': 1, 'title': 'Example', ...metadata});

    expect(item({'runtimeMinutes': 140}).metadata, '2 h 20 m');
    expect(item({'runtimeMinutes': 0}).metadata, '');
    expect(item({'year': 2026, 'rating': 8.5}).metadata, '2026  ·  8.5/10');
    expect(
      item({'mediaType': 'series', 'runtimeMinutes': 140, 'seasonCount': 3})
          .metadata,
      '3 seasons',
    );
  });

  test('broadcast duration uses elapsed time across a clock change', () {
    final program = TvProgram(
      id: '1',
      title: 'Example',
      channel: 'Channel',
      startsAt: DateTime.parse('2026-10-25T02:10:00+02:00'),
      endsAt: DateTime.parse('2026-10-25T03:30:00+01:00'),
    );
    expect(program.durationLabel, '2 h 20 m');
  });

  testWidgets('a compact card retains its full rating at large text sizes', (
    tester,
  ) async {
    final movie = ContentItem.fromJson({
      'id': 1,
      'title': 'Long movie title',
      'runtimeMinutes': 1441,
      'year': 2026,
      'rating': 8.5,
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.7)),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                height: 245,
                child: ContentCard(item: movie, width: 120),
              ),
            ),
          ),
        ),
      ),
    );
    for (final label in ['2026', '24 h 1 m', '★ 8.5']) {
      final metadata = find.text(label);
      expect(tester.getRect(metadata).right, lessThanOrEqualTo(120.01));
      expect(
        tester.renderObject<RenderParagraph>(metadata).didExceedMaxLines,
        isFalse,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
