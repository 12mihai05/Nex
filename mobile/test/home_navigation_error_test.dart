import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/app.dart';
import 'package:nex/src/core/router.dart';
import 'package:nex/src/screens/home_shell.dart';
import 'package:nex/src/screens/browse_screen.dart';
import 'package:nex/src/screens/chat_screen.dart';
import 'package:nex/src/screens/tv_guide_screen.dart';
import 'package:nex/src/services/notification_service.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_actions_test.dart' show ChatActionsApi, command;
import 'library_restore_test.dart' show OfflineCatalogApi;
import '../integration_test/home_navigation_test.dart'
    show verifyHomeNavigation;

class FailedHomeApi extends OfflineCatalogApi {
  int fallbackCalls = 0;
  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    if (path.startsWith('/api/discovery')) throw StateError('Unavailable');
    return super.list(path);
  }

  @override
  Future<List<Map<String, dynamic>>> recommend() async {
    fallbackCalls++;
    return [];
  }
}

class NavigationApi extends ChatActionsApi {
  final pending = Completer<void>();
  int guideCalls = 0;
  bool signedIn = true;

  @override
  Future<bool> hasStoredSession() async => signedIn;

  @override
  Future<void> signOut() async => signedIn = false;

  @override
  Future<Map<String, dynamic>> object(String path) async {
    if (path.startsWith('/api/me/notifications')) {
      return {'items': [], 'hasMore': false};
    }
    if (path.startsWith('/api/tv/guide')) {
      guideCalls++;
      return {
        'channels': <Map<String, dynamic>>[],
        'preparation': {'state': 'preparing'},
      };
    }
    return super.object(path);
  }

  @override
  Future<Map<String, dynamic>> chat(
    String message, {
    String? sessionId,
    void Function(String)? onProgress,
  }) async {
    if (message != command) await pending.future;
    return super.chat(message, sessionId: sessionId, onProgress: onProgress);
  }
}

void main() {
  testWidgets(
    'Android receives Back ownership only while a secondary view is open',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final claims = <bool>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
          claims.add(call.arguments as bool);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(appControllerProvider.notifier).enterDemo();
      router.go('/home');
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const NexApp()),
      );
      await tester.pumpAndSettle();
      expect(claims.lastOrNull, isFalse);

      for (final destination in ['Cinema', 'TV']) {
        claims.clear();
        await tester.tap(find.text(destination).hitTestable());
        await tester.pumpAndSettle();
        expect(
          claims.lastOrNull,
          isTrue,
          reason: 'Android must delegate Back from $destination',
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AppBar, 'Nex'), findsOneWidget);
        expect(
          claims.lastOrNull,
          isFalse,
          reason: 'Android may exit from Home',
        );
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'router retains Chat below a title and resolves entry links',
    verifyHomeNavigation,
  );
  testWidgets(
    'closing the panel preserves pending Chat and suspends the guide',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'initialize' ? true : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final api = NavigationApi();
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      final controller = container.read(appControllerProvider.notifier);
      await controller.restoreSession();
      router.go('/home');
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const NexApp()),
      );
      await tester.pump(const Duration(milliseconds: 400));
      final tapNotification = NotificationService.instance.onReleaseTap;
      expect(tapNotification, isNotNull);
      await tester.tap(find.text('TV'));
      await tester.pump();
      expect(api.guideCalls, 1);
      await tester.tap(find.byTooltip('Open Chat'));
      await tester.pump(const Duration(milliseconds: 400));
      final composer = find.descendant(
        of: find.byType(ChatScreen),
        matching: find.byType(TextField),
      );
      await tester.enterText(composer, 'Still writing');
      final response = controller.sendChat('Add two titles to Want to see');
      await tester.pump();
      await tester.pump(const Duration(seconds: 12));
      expect(api.guideCalls, 1);
      expect(container.read(appControllerProvider).busy, isTrue);
      expect(NotificationService.instance.onReleaseTap, same(tapNotification));

      await tester.tap(find.byTooltip('Close Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byType(ChatScreen), findsNothing);
      await tester.tap(find.byTooltip('Open Chat'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'Still writing',
      );
      api.pending.complete();
      await response;
      await tester.pumpAndSettle();
      final confirm = find.widgetWithText(OutlinedButton, 'Confirm changes');
      await tester.ensureVisible(confirm);
      expect(confirm, findsOneWidget);

      tapNotification!('/notifications');
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(confirm, findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(api.messages.last, command);
      expect(api.sessions.last, 'test-session');

      await tester.tap(find.byTooltip('Close Chat'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Back to Home'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Settings'));
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Sign out'), 300);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(NotificationService.instance.onReleaseTap, isNull);
      expect(router.routeInformationProvider.value.uri.path, '/');

      controller.enterDemo();
      router.go('/home');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open Chat'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      expect(container.read(appControllerProvider).chatMessages, isEmpty);
      // Replacing Home while the sheet is mounted can leave the pageless route
      // animating briefly. The composer must outlive the Home widget.
      await tester.enterText(composer, 'Discard this draft');
      router.go('/onboarding');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Chat grows from the launcher and expands to the entire viewport',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(appControllerProvider.notifier).enterDemo();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: HomeShell()),
        ),
      );
      await tester.pumpAndSettle();
      final launcher = find.byType(FloatingActionButton);
      final start = tester.getRect(launcher);
      final chat = find.byType(ChatScreen);
      await tester.tap(launcher);
      await tester.pump();
      expect(tester.getRect(chat), start);
      await tester.pump(const Duration(milliseconds: 160));
      final halfway = tester.getRect(chat);
      expect(halfway.width, greaterThan(start.width));
      expect(halfway.width, lessThan(352));
      await tester.pumpAndSettle();
      final island = tester.getRect(chat);
      expect(island.center, const Offset(200, 400));
      expect(island.width, closeTo(352, .01));
      expect(island.height, closeTo(704, .01));
      await tester.tap(find.byTooltip('Expand Chat'));
      await tester.pumpAndSettle();
      expect(tester.getRect(chat), const Rect.fromLTWH(0, 0, 400, 800));
      await tester.tap(find.byTooltip('Close Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final returning = tester.getRect(chat);
      expect(returning.right, inExclusiveRange(start.right, 400));
      expect(returning.bottom, inExclusiveRange(start.bottom, 800));
      await tester.pumpAndSettle();
      expect(chat, findsNothing);
      expect(tester.getRect(launcher), start);
    },
  );
  testWidgets(
    'Back closes overlays then Chat then TV; reopening Chat restores the draft',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(appControllerProvider.notifier).enterDemo();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.4),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: const HomeShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      await tester.ensureVisible(find.text('Cinema'));
      expect(find.text('Cinema').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('TV'));
      await tester.tap(find.text('TV').hitTestable());
      await tester.pumpAndSettle();
      expect(
        tester.widget<TvGuideScreen>(find.byType(TvGuideScreen)).active,
        isTrue,
      );
      await tester.tap(find.byTooltip('Open Chat'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TvGuideScreen>(find.byType(TvGuideScreen)).active,
        isFalse,
      );
      final composer = find.descendant(
        of: find.byType(ChatScreen),
        matching: find.byType(TextField),
      );
      await tester.enterText(composer, 'My unfinished message');
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Collapse Chat'), findsOneWidget);
      expect(find.byTooltip('Close Chat').hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(composer, findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: composer,
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus,
        isFalse,
      );
      tester.view.resetViewInsets();
      showDialog<void>(
        context: tester.element(find.byType(ChatScreen)),
        builder: (_) => const AlertDialog(title: Text('Overlay')),
      );
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Overlay'), findsNothing);
      expect(composer, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      expect(
        tester.widget<TvGuideScreen>(find.byType(TvGuideScreen)).active,
        isTrue,
      );
      expect(find.widgetWithText(AppBar, 'TV Guide'), findsOneWidget);
      await tester.tap(find.byTooltip('Open Chat'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'My unfinished message',
      );
      await tester.tap(find.byTooltip('Close Chat'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back to Home'), findsNothing);
      expect(find.text('TV').hitTestable(), findsOneWidget);
      expect(find.byType(BrowseScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Home failure offers retry, not no-matches or another expensive request',
    (tester) async {
      final api = FailedHomeApi();
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: BrowseScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.fallbackCalls, 0);
      expect(
        find.text(
          'No matching picks. Try broader filters or more streaming services.',
        ),
        findsNothing,
      );
      expect(find.text('Retry'), findsWidgets);
      expect(container.read(appControllerProvider).error, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
