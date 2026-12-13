import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_sky/settings.dart';
import 'package:night_sky/upload_consent.dart';

void main() {
  test('upload consent and revocation survive app restarts', () async {
    final store = MemorySettingsStore('{"fontSize":"large"}');
    Future<ProviderContainer> launch() async {
      final container = ProviderContainer(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
      );
      await container.read(settingsRestoredProvider.future);
      return container;
    }

    var app = await launch();
    expect(app.read(settingsProvider).photoUploadServer, isNull);
    app.read(settingsProvider.notifier).setPhotoUploadConsent(defaultServerUrl);
    app.dispose();

    app = await launch();
    expect(app.read(settingsProvider).photoUploadServer, defaultServerUrl);
    expect(app.read(settingsProvider).fontSize, FontSize.large);
    app.read(settingsProvider.notifier).setPhotoUploadConsent(null);
    app.dispose();

    app = await launch();
    addTearDown(app.dispose);
    expect(app.read(settingsProvider).photoUploadServer, isNull);
  });

  test('changing the server clears approval, including when switching back', () async {
    const otherServer = 'https://other.example';
    final app = ProviderContainer(
      overrides: [settingsStoreProvider.overrideWithValue(MemorySettingsStore())],
    );
    addTearDown(app.dispose);
    await app.read(settingsRestoredProvider.future);
    final settings = app.read(settingsProvider.notifier);

    settings.setPhotoUploadConsent(defaultServerUrl);
    settings.setServerUrl(defaultServerUrl);
    expect(app.read(settingsProvider).photoUploadServer, defaultServerUrl);

    settings.setServerUrl(otherServer);
    expect(app.read(settingsProvider).photoUploadServer, isNull);
    settings.setPhotoUploadConsent(otherServer);
    settings.setServerUrl(defaultServerUrl);
    expect(app.read(settingsProvider).photoUploadServer, isNull);
  });

  testWidgets('disclosure names recipient and optional GPS; cancel does not consent', (
    tester,
  ) async {
    bool? accepted;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  accepted = await requestUploadConsent(context, 'https://receiver.example');
                },
                child: const Text('Capture'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Capture'));
    await tester.pumpAndSettle();
    expect(find.textContaining('https://receiver.example'), findsOneWidget);
    expect(find.textContaining('latitude, longitude and altitude'), findsOneWidget);
    expect(find.textContaining('auto-capture'), findsOneWidget);
    expect(accepted, isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(accepted, isFalse);
  });

  testWidgets('affirmative upload consent is returned only by Agree', (tester) async {
    bool? accepted;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  accepted = await requestUploadConsent(context, 'https://receiver.example');
                },
                child: const Text('Capture'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Capture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Agree and continue'));
    await tester.pumpAndSettle();
    expect(accepted, isTrue);
  });
}
