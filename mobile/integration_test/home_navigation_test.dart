import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nex/src/app.dart';
import 'package:nex/src/core/router.dart';
import 'package:nex/src/screens/chat_screen.dart';
import 'package:nex/src/screens/detail_screen.dart';
import 'package:nex/src/screens/tv_guide_screen.dart';
import 'package:nex/src/screens/upcoming_movies.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:nex/src/widgets/content_card.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native Home, TV, Chat and nested titles share one session',
    verifyHomeNavigation,
  );
}

Future<void> verifyHomeNavigation(WidgetTester tester) async {
  final provider = ProviderContainer();
  addTearDown(provider.dispose);
  final controller = provider.read(appControllerProvider.notifier);
  controller.enterDemo();
  await controller.sendChat('Something thoughtful');
  router.go('/home');
  await tester.pumpWidget(
    UncontrolledProviderScope(container: provider, child: const NexApp()),
  );
  await tester.pumpAndSettle();
  expect(find.byTooltip('Notifications'), findsOneWidget);
  expect(find.byTooltip('Profile'), findsOneWidget);
  expect(find.byTooltip('Search'), findsOneWidget);
  expect(find.widgetWithText(AppBar, 'Nex'), findsOneWidget);
  expect(find.byType(NavigationBar), findsNothing);
  expect(find.byType(SegmentedButton<bool>), findsNothing);
  await tester.tap(find.text('Coming to cinemas').hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(UpcomingMovies), findsOneWidget);
  expect(find.widgetWithText(AppBar, 'Coming to cinemas'), findsOneWidget);
  expect(find.text('Romania'), findsOneWidget);
  await tester.tap(find.byTooltip('Back to Home'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(AppBar, 'Nex'), findsOneWidget);

  await tester.tap(find.text('TV Guide').hitTestable());
  await tester.pumpAndSettle();
  final guide = find.byType(TvGuideScreen);
  expect(tester.widget<TvGuideScreen>(guide).active, isTrue);
  expect(find.widgetWithText(AppBar, 'TV Guide'), findsOneWidget);
  await tester.tap(find.byTooltip('Open Chat'));
  await tester.pumpAndSettle();
  expect(tester.widget<TvGuideScreen>(guide).active, isFalse);
  final sheet = find.byType(ChatScreen);
  final composer = find.descendant(of: sheet, matching: find.byType(TextField));
  await tester.enterText(composer, 'Draft survives nested details');
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Expand Chat'));
  await tester.pumpAndSettle();
  expect(find.byTooltip('Collapse Chat'), findsOneWidget);

  final card = find
      .descendant(of: sheet, matching: find.byType(ContentCard))
      .first;
  await tester.ensureVisible(card);
  await tester.tap(card);
  await tester.pumpAndSettle();
  expect(find.byType(DetailScreen), findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(
    tester.widget<TextField>(composer).controller!.text,
    'Draft survives nested details',
  );
  await tester.tap(find.byTooltip('Close Chat'));
  await tester.pumpAndSettle();
  expect(tester.widget<TvGuideScreen>(guide).active, isTrue);
  await tester.tap(find.byTooltip('Open Chat'));
  await tester.pumpAndSettle();
  expect(
    tester.widget<TextField>(composer).controller!.text,
    'Draft survives nested details',
  );
  expect(provider.read(appControllerProvider).chatMessages, hasLength(2));
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(sheet, findsNothing);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.widgetWithText(AppBar, 'Nex'), findsOneWidget);

  router.go('/chat');
  await tester.pumpAndSettle();
  expect(sheet, findsOneWidget);
  await tester.tap(find.byTooltip('Close Chat'));
  await tester.pumpAndSettle();
  expect(router.routeInformationProvider.value.uri.toString(), '/home');
  router.go('/cinemas');
  await tester.pumpAndSettle();
  expect(find.byType(UpcomingMovies), findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(router.routeInformationProvider.value.uri.toString(), '/home');
  router.go('/channels');
  await tester.pumpAndSettle();
  expect(tester.widget<TvGuideScreen>(guide).active, isTrue);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(router.routeInformationProvider.value.uri.toString(), '/home');
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox());
}
