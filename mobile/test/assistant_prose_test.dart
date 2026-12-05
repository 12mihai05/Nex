import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/widgets/assistant_prose.dart';

void main() {
  const intro = 'Câteva filme pentru seara asta.';
  const body =
      '$intro\n\n- **The Way Way Back** este o comedie caldă despre vară.\n'
      '  Cu o poveste care începe încet.\n'
      '- Spider-Man: Across the Spider-Verse\n\n'
      'Aș alege primul.';

  testWidgets('assistant prose keeps one Copy selection across wrapped lists', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: NexTheme.dark.copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: AssistantProse(
              body,
              style: const TextStyle(fontSize: 16, height: 1.5),
            ),
          ),
        ),
      ),
    );
    final first = find.text('$intro\n\n');
    final marker = find.text('• ').first;
    final item = find.text(
      'The Way Way Back este o comedie caldă despre vară.\n  Cu o poveste care începe încet.\n',
    );
    expect(
      tester.getTopLeft(item).dx,
      greaterThan(tester.getTopLeft(marker).dx),
    );
    await tester.longPressAt(tester.getTopLeft(first) + const Offset(10, 10));
    await tester.pumpAndSettle();
    final region = tester
        .state<SelectionAreaState>(find.byType(SelectionArea))
        .selectableRegion;
    region.selectAll(SelectionChangedCause.toolbar);
    await tester.pumpAndSettle();
    region.contextMenuButtonItems
        .singleWhere((item) => item.type == ContextMenuButtonType.copy)
        .onPressed!();
    await tester.pumpAndSettle();
    expect(copied, body.replaceAll('**', '').replaceAll('\n- ', '\n• '));
  });

  testWidgets(
    'partial markup stays visible and resolves when streaming finishes',
    (tester) async {
      Future<void> render(String text) => tester.pumpWidget(
        MaterialApp(
          home: AssistantProse(text, style: const TextStyle(fontSize: 16)),
        ),
      );
      await render('- **The Way');
      expect(find.text('**The Way'), findsOneWidget);
      await render('- **The Way Way Back**\n- ');
      expect(find.text('The Way Way Back\n'), findsOneWidget);
      expect(find.text('• '), findsOneWidget);
      expect(find.text('- '), findsOneWidget);
    },
  );

  testWidgets('headings and emphasized text have distinct typography', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AssistantProse(
          '## Tonight\n\n- **Arrival** is *quiet*.\n- Watch **Moon** next.',
          style: TextStyle(fontSize: 16),
        ),
      ),
    );
    final heading = tester.widget<Text>(find.text('Tonight\n'));
    expect((heading.textSpan! as TextSpan).children!.first.style!.fontSize, 21);
    final item = tester.widget<Text>(find.text('Arrival is quiet.\n'));
    final spans =
        ((item.textSpan! as TextSpan).children!.first as TextSpan).children!;
    expect(spans[1].style!.fontWeight, FontWeight.w700);
    expect(spans[3].style!.fontStyle, FontStyle.italic);
    expect(find.text('• '), findsNWidgets(2));
  });

  testWidgets(
    'selection colors stay legible on neutral fields and accent bubbles',
    (tester) async {
      double contrast(Color first, Color second) {
        final a = first.computeLuminance() + .05;
        final b = second.computeLuminance() + .05;
        return a > b ? a / b : b / a;
      }

      for (final theme in [NexTheme.light, NexTheme.dark]) {
        final scheme = theme.colorScheme;
        expect(
          contrast(scheme.onSurface, theme.textSelectionTheme.selectionColor!),
          greaterThan(4.5),
        );
        expect(
          contrast(
            scheme.surface,
            theme.textSelectionTheme.selectionHandleColor!,
          ),
          greaterThan(3),
        );
        for (final (background, foreground) in [
          (scheme.primary, scheme.onPrimary),
          (scheme.primaryContainer, scheme.onPrimaryContainer),
        ]) {
          final selection = NexTheme.accentSelection(
            background: background,
            foreground: foreground,
            child: const SelectableText('I’m looking for something warm.'),
          ) as TextSelectionTheme;
          expect(
            contrast(foreground, selection.data.selectionColor!),
            greaterThan(4.5),
          );
          expect(
            contrast(background, selection.data.selectionColor!),
            greaterThan(1.6),
          );
          expect(
            contrast(background, selection.data.selectionHandleColor!),
            greaterThan(3),
          );
        }
      }
    },
  );
}
