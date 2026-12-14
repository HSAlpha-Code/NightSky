import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_sky/api_client.dart';
import 'package:night_sky/models.dart';
import 'package:night_sky/screens/landmark_detail_screen.dart';
import 'package:night_sky/sky_view/astro_math.dart';
import 'package:night_sky/sky_view/ephemeris.dart';
import 'package:night_sky/sky_view/sky_overlay_painter.dart';
import 'package:night_sky/sky_view/sky_sheets.dart';
import 'package:night_sky/state.dart';
import 'package:night_sky/settings.dart';
import 'package:night_sky/systems/catalog.dart';
import 'package:night_sky/systems/orbit_painter.dart';
import 'package:night_sky/systems/scene.dart';
import 'package:night_sky/systems/system_panel.dart';

import 'fake_backend.dart';

void main() {
  late SystemCatalog archive;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    archive = await container.read(systemsProvider.future);
  });
  Host host(String id) => archive.hosts[id]!;
  SystemScene kepler36() {
    final h = host('EXO-Kepler-36');
    return SystemScene.create(h.id, h.name, host: h);
  }

  test('Kepler-36 preserves axes, periods and sizes in both views', () {
    final scene = kepler36();
    final view = OrbitView(scene);
    final [star, b, c] = scene.bodies;
    expect(Surface.forPlanet(b.planet!), Surface.rocky);
    expect(Surface.forPlanet(c.planet!), Surface.neptune);
    expect(c.orbit / b.orbit, closeTo(.12692 / .11419, 1e-10));
    expect(c.period! / b.period!, closeTo(16.21865 / 13.86825, 1e-10));
    expect(b.period! * scene.daysPerSecond!, closeTo(13.86825, 1e-10));
    expect((c.position(c.period!) - c.position(0)).length, lessThan(1e-10));
    expect((b.position(b.period! / 2) + b.position(0)).length, lessThan(1e-10));
    const size = Size(360, 340);
    for (final scientific in [false, true]) {
      view.setScientific(scientific);
      final p = view.projection(size);
      expect(
        view.radius(c, p) / view.radius(b, p),
        closeTo(3.679 / 1.498, 1e-10),
      );
      if (scientific) {
        final inner = (p.point(view.position(b)) - p.center).distance;
        final outer = (p.point(view.position(c)) - p.center).distance;
        expect((outer - inner) / inner, closeTo(.11148, .0001));
        expect(
          view.radius(b, p) / inner,
          closeTo(1.498 * earthRadiusAu / .11419, 1e-10),
        );
        expect(
          view.radius(star, p) / inner,
          closeTo(1.634 * solarRadiusAu / .11419, 1e-10),
        );
        expect(view.hit(p.point(view.position(b)), size), b);
        view.focus(b);
        expect(view.radius(b, view.projection(size)), greaterThan(30));
      }
    }
  });

  test('uncertainties remain distinct from measurements', () {
    final h = Host('example', [
      'Example',
      0,
      0,
      null,
      null,
      null,
      null,
      1,
      1,
      [],
      [
        ['b', 365.25, null, null, .95, 0, 'catalogue'],
        ['c', null, 4, 2, null, 0, 'catalogue', null, true, false],
        ['d', null, null, null, null, 0, 'catalogue'],
        ['e', null, 10, 1, null, 0, 'catalogue', null, false, true],
      ],
    ]);
    final scene = SystemScene.create(h.id, h.name, host: h);
    final [_, d, b, c, e] = scene.bodies;
    expect(b.au, closeTo(1, 1e-10));
    expect(b.planet!.au, isNull);
    expect(b.physicalSize, isNull);
    expect(Surface.forPlanet(b.planet!), Surface.unknown);
    expect(c.days, closeTo(8 * 365.25, 1e-10));
    expect(c.planet!.days, isNull);
    expect(c.planet!.modelRadius, isTrue);
    expect(b.estimated && c.estimated, isTrue);
    expect(scene.visible(d, false), isFalse);
    expect(scene.visible(e, true), isFalse);
    expect(e.period, isNull);
    expect(b.ecc, .95);
    final time = (2 * math.pi - b.phase + .001) * b.period! / (2 * math.pi);
    final anomaly = b.anomalyAt(time);
    expect(anomaly - .95 * math.sin(anomaly), closeTo(.001, 1e-10));
    final candidate = archive.other.firstWhere(
      (h) => h.evidence == Evidence.candidate,
    );
    final relative = SystemScene.create(
      candidate.id,
      candidate.name,
      host: candidate,
    );
    expect(relative.scientificAvailable, isFalse);
    expect(relative.unitsPerAu, isNull);
    expect(relative.bodies.last.au, isNull);
    expect(relative.bodies.last.period, isPositive);
  });

  testWidgets(
    'scientific scale resets face-on and keeps playback and provenance',
    (tester) async {
      final view = OrbitView(kepler36())
        ..paused = true
        ..controls = true
        ..seconds = 42
        ..speed = 5;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 350,
              child: SystemViewer(view: view, snapshot: archive.date),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Scientific scale'),
      );
      await tester.pumpAndSettle();
      expect(view.scientific, isTrue);
      expect(view.camera.elevation, math.pi / 2);
      expect(view.seconds, 42);
      expect(view.speed, 5);
      await tester.tap(find.byIcon(Icons.info_outline));
      await tester.pumpAndSettle();
      expect(find.textContaining('NASA Exoplanet Archive'), findsOneWidget);
      expect(find.textContaining('NASA Science'), findsOneWidget);
      expect(find.textContaining('11.15%'), findsOneWidget);
      await tester.ensureVisible(find.text('Use illustrative view'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use illustrative view'));
      await tester.pumpAndSettle();
      expect(view.scientific, isFalse);
      expect(view.seconds, 42);
    },
  );
  test(
    'orbital shader preserves black shadows and subtle dotted paths',
    () async {
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/orbital_body.frag',
      );
      final h = host('HIP71639');
      final scene = SystemScene.create(h.id, h.name, host: h);
      final body = scene.bodies.last;
      final view = OrbitView(scene);
      view.camera.elevation = 1.5707963;
      final v = body.position(0);
      view.camera.yaw = -Offset(v.x, v.y).direction;
      const size = Size(512, 512);
      final center = view.projection(size).point(v);
      final shaders = [for (final _ in scene.bodies) program.fragmentShader()];
      final repaint = ValueNotifier<int>(0);
      final painter = OrbitPainter(view, repaint, shaders);
      addTearDown(() {
        for (final shader in shaders) {
          shader.dispose();
        }
        repaint.dispose();
      });
      Future<List<int>> capture() async {
        final recorder = ui.PictureRecorder();
        painter.paint(Canvas(recorder), size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(512, 512);
        final pixels = await image.toByteData();
        picture.dispose();
        image.dispose();
        return pixels!.buffer.asUint8List();
      }

      final dotted = await capture();
      view.trails = Trails.off;
      final plain = await capture();
      int red(int x, int y) => plain[4 * (512 * y + x)];
      expect(red(0, 0), 0);
      expect(red(256, 256), greaterThan(180));
      expect(red(300, 256), greaterThan(10));
      expect(red(center.dx.round() - 6, center.dy.round()), greaterThan(20));
      expect(red(center.dx.round() + 6, center.dy.round()), 0);
      final changes = [
        for (var i = 0; i < plain.length; i += 4)
          if (dotted[i] != plain[i]) i,
      ];
      expect(changes.length, inInclusiveRange(90, 1500));
      expect(changes.every((i) => dotted[i] - plain[i] <= 66), isTrue);
    },
  );
  test(
    'every bundled entry has a usable orbit and stays in its evidence group',
    () {
      expect(archive.recorded.length, greaterThan(4700));
      expect(archive.other.length, greaterThan(4000));
      expect(host('HIP96016').planets.length, 3);
      expect(host('HIP86796').search, contains('cervantes'));
      expect(host('STAR-Absolutno').name, 'XO-5');
      expect(host('STAR-Pipoltr').name, 'TrES-3');
      expect(host('EXO-KOI-351').search, contains('kepler90b'));
      expect(host('HIP71639').evidence, Evidence.reported);
      expect(
        archive.recorded.every(
          (h) => h.planets.any((p) => p.evidence == Evidence.catalogue),
        ),
        isTrue,
      );
      for (final h in archive.hosts.values) {
        final s = SystemScene.create(h.id, h.name, host: h);
        expect(s.generated, isFalse);
        expect(s.bodies.length, h.planets.length + h.stars);
        for (final b in s.bodies.skip(h.stars)) {
          final planet = b.planet!;
          if (planet.au case final au?) {
            expect(b.orbit / s.unitsPerAu!, closeTo(au, 1e-9), reason: b.name);
          }
          if (planet.days case final days?) {
            expect(
              b.period! * s.daysPerSecond! / days,
              closeTo(1, 1e-10),
              reason: b.name,
            );
          }
          if (s.visible(b, true)) {
            expect(b.au, isPositive);
            expect(b.projected, isFalse);
            expect(b.position(16, scientific: true).length.isFinite, isTrue);
          }
        }
        expect(
          s.bodies.every((b) => b.position(16).length.isFinite && !b.rings),
          isTrue,
          reason: h.name,
        );
        if (s.zone case final z?) {
          expect(z.$1 > 0 && z.$2 > z.$1, isTrue, reason: h.name);
        }
      }
    },
  );
  test('map layer makes faint hosts tappable and excludes candidates', () {
    final utc = DateTime.utc(2026, 12, 14);
    final h = host('EXO-TRAPPIST-1');
    final hor = raDecToAltAz(
      raDeg: h.ra,
      decDeg: h.dec,
      latitudeDeg: 0,
      longitudeDeg: 0,
      when: utc,
    );
    for (final enabled in [false, true]) {
      final renderer = SkySceneRenderer(
        camera: SkyCamera.fromAltAz(
          altitudeDeg: hor.altitudeDeg,
          azimuthDeg: hor.azimuthDeg,
          latitudeDeg: 0,
          longitudeDeg: 0,
          when: utc,
          fovDeg: 20,
        ),
        layers: SkyLayerVisibility(systems: enabled),
        quality: SkyQuality.balanced,
        systems: archive,
        nightVision: false,
      );
      expect(
        renderer.hitTest(const Offset(200, 200), const Size(400, 400))?.id,
        enabled ? h.id : null,
      );
    }
    expect(
      archive.recorded.any((h) => h.evidence == Evidence.candidate),
      isFalse,
    );
  });
  test('a pair and a single component have different orbit centres', () {
    final pair = SystemScene.create(
      'HIP71865',
      'b Centauri',
      host: host('HIP71865'),
    );
    expect(pair.bodies.length, 3);
    expect(pair.bodies.last.parent, isNull);
    expect(
      pair.bodies.first.position(0).dot(pair.bodies[1].position(0)),
      lessThan(0),
    );
    final single = SystemScene.create(
      'HIP43587',
      '55 Cnc',
      host: host('HIP43587'),
    );
    expect(single.bodies.last.parent, single.bodies.first);
    expect(single.zone, isNull);
  });
  test(
    'fictional worlds, rings, moons, belt and hit testing repeat by star',
    () {
      final scene = SystemScene.create('HIP123', 'Example');
      final view = OrbitView(scene);
      final again = SystemScene.create('HIP123', 'Example');
      expect(scene.tag, 'Hypothetical');
      expect(scene.disc, isNotNull);
      expect(scene.bodies.any((b) => b.rings), isTrue);
      expect(
        scene.bodies.any(
          (b) => b.kind == BodyKind.moon && b.parent!.kind == BodyKind.planet,
        ),
        isTrue,
      );
      expect(
        scene.bodies.map((b) => b.position(30).x),
        again.bodies.map((b) => b.position(30).x),
      );
      const size = Size(400, 320);
      final b = scene.bodies[1];
      view.focus(b);
      expect(view.hit(size.center(Offset.zero), size), b);
      view.seconds = 24;
      expect(
        view.projection(size).point(b.position(24)),
        size.center(Offset.zero),
      );
    },
  );
  test('faint hosts request a DSS2 field at the actual coordinates', () async {
    final backend = FakeBackend()
      ..image('POST /api/sky-image', [1, 2, 3], {'X-Credit': 'DSS2 via CDS'});
    final container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(
          ApiClient('http://test', dio: fakeDio(backend)),
        ),
        settingsStoreProvider.overrideWithValue(MemorySettingsStore()),
      ],
    );
    addTearDown(container.dispose);
    final h = host('EXO-TRAPPIST-1');
    final provider = landmarkDetailProvider((
      h.id,
      const DetailView('survey', 'dss2_color', 'DSS2'),
      (h.ra, h.dec),
    ));
    final subscription = container.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    final result = await container.read(provider.future);
    final request = backend.requests.single.data as Map;
    expect(request['provider'], 'dss2_color');
    expect(request['ra'], h.ra);
    expect(request['dec'], h.dec);
    expect(result.credit, 'DSS2 via CDS');
  });
  testWidgets('catalogue search finds planet and host aliases', (tester) async {
    final when = DateTime.utc(2026);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [systemsProvider.overrideWith((_) async => archive)],
        child: MaterialApp(
          home: Scaffold(
            body: SkySearchSheet(
              catalog: null,
              curatedIds: const {},
              solarSystem: computeSolarSystem(
                when: when,
                latitudeDeg: 0,
                longitudeDeg: 0,
              ),
              latitudeDeg: 0,
              longitudeDeg: 0,
              when: when,
              onSelect: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Planetary systems'));
    await tester.pump();
    expect(find.text('TRAPPIST-1'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Kepler-90 b');
    await tester.pump();
    expect(find.text('KOI-351'), findsOneWidget);
  });
  testWidgets('unmatched stars require opt-in and a persistent tag', (
    tester,
  ) async {
    const lm = Landmark(
      id: 'HIP999999',
      name: 'Demo',
      kind: 'star',
      typeLabel: 'Star',
      x: 0,
      y: 0,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [systemsProvider.overrideWith((_) async => archive)],
        child: MaterialApp(
          home: Scaffold(
            body: ListView(children: const [SystemPanel(landmark: lm)]),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SystemViewer), findsNothing);
    await tester.tap(find.text('Explore a hypothetical system'));
    await tester.pump();
    expect(find.text('Hypothetical'), findsOneWidget);
    await tester.tapAt(
      tester.getTopLeft(find.byKey(const Key('orbit-stage'))) +
          const Offset(45, 90),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byTooltip('Close simulation'));
    await tester.pump();
    expect(find.byType(SystemViewer), findsNothing);
  });
  testWidgets(
    'pause, drag, pinch, controls and fullscreen preserve the simulation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final view = OrbitView(SystemScene.create('HIP123', 'Demo'));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: ListView(
              children: [
                SystemViewer(view: view, snapshot: archive.date),
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(view.seconds, greaterThan(0));
      expect(view.trails, Trails.dotted);
      expect(view.labels, isFalse);
      expect(view.controls, isFalse);
      await tester.tapAt(const Offset(38, 80));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 250));
      expect(view.controls, isTrue);
      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      final stopped = view.seconds;
      await tester.tap(find.text('5×'));
      await tester.pumpAndSettle();
      final stage = find.byKey(const Key('orbit-stage'));
      final p = tester.getCenter(stage);
      final finger = await tester.startGesture(p);
      await tester.pump(const Duration(milliseconds: 650));
      await finger.moveBy(const Offset(50, -100));
      await finger.up();
      await tester.pumpAndSettle();
      expect(view.camera.yaw, greaterThan(0));
      expect(view.camera.elevation, lessThan(0));
      final left = await tester.startGesture(
        p - const Offset(30, 0),
        pointer: 4,
      );
      final right = await tester.startGesture(
        p + const Offset(30, 0),
        pointer: 5,
      );
      for (var i = 0; i < 5; i++) {
        await left.moveBy(const Offset(-9, 0));
        await right.moveBy(const Offset(9, 0));
        await tester.pump();
      }
      await left.up();
      await right.up();
      expect(view.camera.zoom, greaterThan(1));
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Full orbits'),
      );
      await tester.pumpAndSettle();
      expect(view.trails, Trails.full);
      await tester.tap(find.byTooltip('Fullscreen'));
      await tester.pumpAndSettle();
      expect(find.text('Hypothetical'), findsOneWidget);
      expect(view.speed, 5);
      expect(view.seconds, stopped);
      await tester.binding.setSurfaceSize(const Size(740, 320));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Reset view'));
      await tester.pumpAndSettle();
      expect(view.camera.zoom, 1);
      await tester.tap(find.byTooltip('Exit fullscreen'));
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(360, 740));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Play'));
      await tester.pump();
      await tester.drag(find.byType(ListView).first, const Offset(0, -800));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      final offscreen = view.seconds;
      await tester.pump(const Duration(seconds: 1));
      expect(view.seconds, offscreen);
    },
  );
}
