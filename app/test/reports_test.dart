import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_sky/reports.dart';
import 'package:night_sky/screens/settings_screen.dart';
import 'package:night_sky/settings.dart';
import 'package:night_sky/widgets/feedback_invitation.dart';

import 'fake_backend.dart';

ProviderContainer _app(MemorySettingsStore store, FakeBackend backend) {
  final c = ProviderContainer(
    overrides: [
      settingsStoreProvider.overrideWithValue(store),
      reportClientProvider.overrideWithValue(ReportClient(fakeDio(backend))),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

const route = 'POST /api/reports';

void main() {
  test(
    'first use, launch, snooze and permanent dismissal survive restarts',
    () async {
      final backend = FakeBackend();
      final store = MemorySettingsStore('{"fontSize":"large"}');
      final first = DateTime.utc(2026, 1, 1);
      final due = first.add(const Duration(hours: 72));
      final a = _app(store, backend);
      final reminder = a.read(feedbackReminderProvider.notifier);
      await reminder.onForeground(first);
      expect(a.read(settingsProvider).fontSize, FontSize.large);
      expect(a.read(feedbackReminderProvider), isFalse);
      await reminder.onForeground(due.subtract(const Duration(seconds: 1)));
      expect(a.read(feedbackReminderProvider), isFalse);

      final b = _app(store, backend);
      final next = b.read(feedbackReminderProvider.notifier);
      await next.onForeground(due);
      expect(b.read(feedbackReminderProvider), isTrue);
      next.markShown();
      next.snooze(due);
      expect(b.read(feedbackReminderProvider), isFalse);
      final c = _app(store, backend);
      final later = c.read(feedbackReminderProvider.notifier);
      await later.onForeground(due.add(const Duration(days: 6)));
      expect(c.read(feedbackReminderProvider), isFalse);
      await later.onForeground(due.add(const Duration(days: 7)));
      expect(c.read(feedbackReminderProvider), isTrue);
      later.dismiss();
      c.read(settingsProvider.notifier).reset();
      final d = _app(store, backend);
      await d
          .read(feedbackReminderProvider.notifier)
          .onForeground(DateTime.utc(2030));
      expect(d.read(feedbackReminderProvider), isFalse);
      expect(backend.requests, isEmpty);
    },
  );

  test('UTF-16 and rating limits, redirects, and offline responses', () async {
    final backend = FakeBackend();
    final client = ReportClient(fakeDio(backend));
    expect(await client.send(ReportKind.bug, '  '), ReportResult.invalid);
    expect(
      await client.send(ReportKind.bug, 'msg', rating: 4),
      ReportResult.invalid,
    );
    expect(
      await client.send(ReportKind.feedback, 'x', rating: 6),
      ReportResult.invalid,
    );
    expect(
      await client.send(ReportKind.feedback, '🌙' * 2001),
      ReportResult.invalid,
    );
    expect(backend.requests, isEmpty);
    backend.json(route, {}, status: 201);
    expect(
      await client.send(ReportKind.feedback, '🌙' * 2000),
      ReportResult.sent,
    );
    expect(backend.requests.single.uri.toString(), reportsUrl);
    expect(backend.requests.single.followRedirects, isFalse);
    backend.json(route, {}, status: 307);
    expect(await client.send(ReportKind.bug, 'msg'), ReportResult.unavailable);
    backend.fail(route, DioExceptionType.connectionError);
    expect(await client.send(ReportKind.bug, 'msg'), ReportResult.unavailable);
  });

  testWidgets('inline invitation is offered only once unless snoozed', (
    tester,
  ) async {
    final store = MemorySettingsStore(
      '{"feedbackAfter":"2020-01-01T00:00:00Z"}',
    );
    final app = _app(store, FakeBackend());
    await app
        .read(feedbackReminderProvider.notifier)
        .onForeground(DateTime.now());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: app,
        child: const MaterialApp(home: Scaffold(body: FeedbackInvitation())),
      ),
    );
    await tester.pump();
    expect(find.text('Give feedback'), findsOneWidget);
    final relaunched = _app(store, FakeBackend());
    await relaunched
        .read(feedbackReminderProvider.notifier)
        .onForeground(DateTime.now());
    expect(relaunched.read(feedbackReminderProvider), isFalse);
    await tester.tap(find.text('In a week'));
    await tester.pump();
    expect(find.text('Give feedback'), findsNothing);
    expect(app.read(settingsProvider).feedbackDismissed, isFalse);
  });

  testWidgets(
    'feedback keeps drafts after errors and sends only explicit fields',
    (tester) async {
      tester.view.physicalSize = const Size(320, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeBackend()..json(route, {}, status: 429);
      final store = MemorySettingsStore(
        '{"feedbackAfter":"2020-01-01T00:00:00Z"}',
      );
      final app = _app(store, backend);
      await app
          .read(feedbackReminderProvider.notifier)
          .onForeground(DateTime.now());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            builder: (context, child) => MediaQuery.withClampedTextScaling(
              minScaleFactor: 1.8,
              child: child!,
            ),
            home: const Scaffold(
              body: SingleChildScrollView(child: FeedbackInvitation()),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Give feedback'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byTooltip('4 out of 5'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byTooltip('4 out of 5'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.byType(TextField),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(find.byType(TextField), '  Loved Sky View!  ');
      await tester.pumpAndSettle();
      final send = find.text('Send feedback');
      await tester.scrollUntilVisible(
        send,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.textContaining('Too many reports'), findsOneWidget);
      expect(backend.requests.single.data, {
        'kind': 'feedback',
        'message': 'Loved Sky View!',
        'rating': 4,
      });
      backend.json(route, {}, status: 201);
      tester.view.physicalSize = const Size(640, 280);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        send,
        110,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Thank you for your feedback!'), findsOneWidget);
      expect(app.read(feedbackReminderProvider), isFalse);
      expect(backend.requests, hasLength(2));
    },
  );

  testWidgets('Settings offers bug reporting independently of the survey', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = FakeBackend()..json(route, {}, status: 201);
    final app = _app(
      MemorySettingsStore('{"serverUrl":"https://custom.test"}'),
      backend,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: app,
        child: MaterialApp(
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: 1.8,
            child: child!,
          ),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Send feedback'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Report a bug'),
      130,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Report a bug'));
    await tester.pumpAndSettle();
    expect(find.text('Rating (optional)'), findsNothing);
    await tester.enterText(find.byType(TextField), '  Capture screen froze  ');
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Send report'),
      130,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(backend.requests.single.uri.toString(), reportsUrl);
    expect(backend.requests.single.data, {
      'kind': 'bug',
      'message': 'Capture screen froze',
    });
    expect(app.read(settingsProvider).feedbackDismissed, isFalse);
    expect(find.text('Bug report sent. Thank you!'), findsOneWidget);
  });
}
