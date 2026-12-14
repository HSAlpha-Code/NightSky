import 'dart:math' as math;
import 'dart:ui';

import '../sky_view/astro_math.dart';
import 'catalog.dart';

enum BodyKind { star, planet, moon }

enum Trails { dotted, fading, full, off }

// IAU nominal equatorial Earth and solar radii, converted from km.
const earthRadiusAu = 6378.1 / 149597870.7;
const solarRadiusAu = 695700 / 149597870.7;

// NASA Science classes guide the artist's palette. A size class alone does
// not establish composition. Unclassified planets get a neutral surface.
enum Surface {
  rocky(1, 0xffce9c7b),
  giant(2, 0xffd7b898),
  neptune(4, 0xff79acdb),
  superEarth(5, 0xffccbca8),
  unknown(6, 0xffacb6bf);

  const Surface(this.shader, this.tint);
  final double shader;
  final int tint;

  static Surface forPlanet(Planet p) {
    if (p.evidence == Evidence.generated) {
      return p.earthRadii! > 4 ? giant : rocky;
    }
    // NASA composition studies take precedence over broad size categories.
    // See the reviewed sources in assets/legal/credits.txt.
    if (p.name == 'Kepler-36 b' || _trapRocky.hasMatch(p.name)) return rocky;
    return switch (p.classification) {
      'Terrestrial' => rocky,
      'Gas Giant' => giant,
      'Neptune-like' => neptune,
      'Super Earth' => superEarth,
      _ => unknown,
    };
  }

  static final _trapRocky = RegExp(r'^TRAPPIST-1 [b-h]$');
}

/// Focus-relative ellipse in scene units. Period is in playback seconds at
/// 1×. Without a defensible period a marker stays still.
class Body {
  Body(
    this.name,
    this.kind,
    this.color,
    this.size, {
    this.parent,
    this.orbit = 0,
    this.period,
    this.days,
    this.au,
    this.physicalSize,
    this.phase = 0,
    this.ecc = 0,
    this.tilt = 0,
    this.rings = false,
    this.planet,
  });
  final String name;
  final BodyKind kind;
  final Color color;
  final double size, orbit, phase, ecc, tilt;
  final double? period, days, au, physicalSize;
  final Body? parent;
  final bool rings;
  final Planet? planet;
  bool get projected => planet?.possiblyProjected == true && au != null;
  bool get unplaced => planet != null && orbit == 0;
  bool get estimated =>
      planet != null &&
      ((planet!.days == null && days != null) ||
          (planet!.au == null && au != null));

  double anomalyAt(double seconds) {
    const tau = 2 * math.pi;
    final mean =
        (phase + (period == null ? 0 : seconds % period! / period! * tau)) %
        tau;
    if (ecc == 0) return mean;
    // Starting near pi avoids Newton overshoot at high eccentricity.
    var anomaly = ecc < .8 ? mean : math.pi;
    for (var i = 0; i < 16; i++) {
      final step =
          (anomaly - ecc * math.sin(anomaly) - mean) /
          (1 - ecc * math.cos(anomaly));
      anomaly -= step;
      if (step.abs() < 1e-12) break;
    }
    return anomaly;
  }

  Vec3 atAnomaly(double anomaly) {
    final y = orbit * math.sqrt(1 - ecc * ecc) * math.sin(anomaly);
    return Vec3(
      orbit * (math.cos(anomaly) - ecc),
      y * math.cos(tilt),
      y * math.sin(tilt),
    );
  }

  Vec3 relative(double seconds) =>
      orbit == 0 ? Vec3.zero : atAnomaly(anomalyAt(seconds));

  Vec3 position(double seconds, {bool scientific = false}) {
    if (scientific && kind == BodyKind.star) return Vec3.zero;
    return (parent?.position(seconds, scientific: scientific) ?? Vec3.zero) +
        relative(seconds);
  }
}

int _seed(String id) =>
    id.codeUnits.fold(17, (n, c) => (n * 31 + c) & 0x7fffffff);

/// Kepler's third law, neglecting planet mass. Never substitute a solar
/// mass for an unknown host or use one component's mass for a binary.
({double? au, double? days}) _elements(Planet p, Host host) {
  final mass = p.circumbinary ? null : host.solarMass;
  var au = p.au;
  var days = p.days;
  if (mass != null) {
    if (au == null && days != null) {
      au = math.pow(mass * math.pow(days / 365.25, 2), 1 / 3).toDouble();
    } else if (days == null && au != null && !p.possiblyProjected) {
      days = 365.25 * math.sqrt(au * au * au / mass);
    }
  }
  return (au: au, days: days);
}

class SystemScene {
  SystemScene._(
    this.title,
    this.host,
    this.bodies,
    this.zone,
    this.disc,
    this.anchor,
    this.unitsPerAu,
    this.daysPerSecond,
  );
  final String title;
  final Host? host;
  final List<Body> bodies;
  final (double, double)? zone;
  final double? disc;
  final Body? anchor;
  final double? unitsPerAu, daysPerSecond;
  late final innermost = bodies
      .where((b) => b.planet != null && !b.unplaced)
      .map((b) => b.orbit * (1 - b.ecc))
      .fold(1.0, math.min);
  late final enlargement = bodies
      .where((b) => b.planet != null && !b.unplaced)
      .map((b) => .30 * b.orbit * (1 - b.ecc) / b.size)
      .fold(1.0, math.min)
      .clamp(.18, 1.0);
  bool get generated => host == null;
  Evidence get evidence => host?.evidence ?? Evidence.generated;
  bool get mixed => host?.mixed ?? false;
  String get tag => host?.tag ?? evidence.label;
  late final scientificAvailable = bodies.any(
    (b) => b.au != null && !b.projected,
  );
  late final hasOrbits = bodies.any((b) => b.planet != null && b.orbit > 0);

  /// Compare adjacent catalogue axes about the same focus. This ratio
  /// doesn't describe how far apart the moving planets are at any instant.
  String? get closestOrbits {
    Body? inner, outer, previous;
    var gap = double.infinity;
    for (final body in bodies) {
      if (body.planet?.au == null || body.projected) continue;
      if (previous != null && previous.parent == body.parent) {
        final fraction = body.au! / previous.au! - 1;
        if (fraction < gap) {
          gap = fraction;
          inner = previous;
          outer = body;
        }
      }
      previous = body;
    }
    if (inner == null || outer == null) return null;
    return '${inner.name} and ${outer.name} have semi-major axes of ${inner.au} and ${outer.au} AU, '
        'a ${(100 * gap).toStringAsFixed(2)}% difference relative to the inner orbit. '
        'The distance between the planets changes as they orbit.';
  }

  late final hasEstimates = bodies.any(
    (b) => b.estimated || b.planet?.modelRadius == true,
  );
  late final hasMissing = bodies.any(
    (b) =>
        b.unplaced ||
        b.projected ||
        (b.planet != null &&
            (b.days == null || b.au == null || b.planet!.earthRadii == null)),
  );
  bool visible(Body b, bool scientific) {
    if (b.unplaced) return false;
    if (!scientific) return true;
    if (b.kind == BodyKind.star) return b == bodies.first;
    return b.au != null && !b.projected;
  }

  String get explanation {
    if (generated) {
      return 'Only the target star is real. NightSky generated these worlds, moons and orbits for exploration.';
    }
    return [
      'Data from ${host!.source}.',
      if (evidence == Evidence.candidate)
        'These transit signals are unconfirmed.'
      else if (evidence == Evidence.reported)
        'Reported independently of NASA confirmations.'
      else if (evidence == Evidence.disputed)
        'These detections are disputed.'
      else if (mixed)
        'Some detections are disputed. Select a world to check its status.',
      if (host!.planets.any((p) => p.classification != null))
        'Planet types from the NASA Science Exoplanet Catalog.',
      'Colours, textures and rotation are artistic. The orbits share a plane and start at illustrative phases. Missing eccentricities are drawn circular. Positions are not predictions.',
      if (host!.stars > 1)
        'Companion orbits are schematic. Scientific mode centres on the host or the pair’s centre of mass and omits companion motion.',
      if (unitsPerAu == null && daysPerSecond != null)
        'Only relative spacing is available, inferred from periods assuming a common host.',
      if (bodies.any((b) => b.estimated))
        'Estimated orbits use Kepler’s third law with the host mass and neglect planet mass.',
      if (bodies.any((b) => b.planet?.modelRadius == true))
        'Some radii are NASA archive estimates from mass.',
      if (bodies.any((b) => b.projected))
        'Imaging or microlensing separations may be projected. Scientific mode omits those planets.',
      if (hasMissing)
        'Unknown sizes use illustrative symbols. Missing periods without an estimate stay still. Worlds without orbital spacing remain in Choose a body.',
    ].join(' ');
  }

  factory SystemScene.create(
    String id,
    String title, {
    Host? host,
    Color? starColor,
  }) {
    final rng = math.Random(_seed(id));
    final color = host?.color ?? starColor ?? const Color(0xffffd18c);
    final warmth = (color.r - color.b).clamp(-.4, .6);
    final scale = 1 - warmth;
    final planets =
        host?.planets ??
        [
          for (var i = 0, n = 3 + rng.nextInt(5); i < n; i++)
            Planet(
              'World ${i + 1}',
              null,
              scale * .15 * math.pow(2.1, i),
              i == n - 2 ? 9.0 : .7 + rng.nextDouble() * (i < 2 ? 1.3 : 5),
              rng.nextDouble() * .15,
              false,
              Evidence.generated,
            ),
        ];
    final elements = {
      if (host != null)
        for (final p in planets) p: _elements(p, host),
    };
    final hasAu = elements.values.any((e) => e.au != null);
    // With periods alone, a common unknown mass cancels in axis ratios.
    double axis(Planet p) {
      if (host == null) return p.au!;
      final e = elements[p]!;
      if (e.au != null) return e.au!;
      if (!hasAu && e.days != null) return math.pow(e.days!, 2 / 3).toDouble();
      return 0;
    }

    final sorted = [...planets]..sort((a, b) => axis(a).compareTo(axis(b)));
    final bodies = <Body>[];
    final count = host?.stars ?? 1;
    final pair = sorted.any((p) => p.circumbinary);
    final extent = sorted
        .map((p) => axis(p) * (1 + (p.eccentricity ?? 0)))
        .reduce(math.max);
    final outer = count == 1
        ? .84
        : pair
        ? .76
        : .61;
    final factor = extent > 0 ? outer / extent : 0.0;
    final units = hasAu ? factor : null;
    final periods = elements.values.map((e) => e.days).whereType<double>();
    // A single accelerated clock for all planets, preserving period ratios.
    final rate = periods.isEmpty ? null : periods.reduce(math.min) / 90;
    final largest = sorted.map((p) => p.earthRadii ?? 0.0).reduce(math.max);
    final starRadius = host?.solarRadii;
    final primary = Body(
      title,
      BodyKind.star,
      color,
      count == 1 ? .127 : .083,
      physicalSize: units == null || starRadius == null || pair
          ? null
          : starRadius * solarRadiusAu * units,
      orbit: count == 1
          ? 0
          : pair
          ? 0.10
          : .067,
      period: pair ? 69 : 290,
    );
    bodies.add(primary);
    // Circumbinary planets orbit the common origin, other planets move with
    // the host. A distant secondary may itself be a close pair.
    if (count > 1) {
      final companion = Body(
        'Companion',
        BodyKind.star,
        const Color(0xffffbd78),
        .048,
        orbit: pair ? 0.135 : .81,
        period: primary.period,
        phase: math.pi,
      );
      bodies.add(companion);
      for (var j = 2; j < count; j++) {
        bodies.add(
          Body(
            'Companion $j',
            BodyKind.star,
            const Color(0xffffe6bd),
            .032,
            parent: pair ? null : companion,
            orbit: pair ? 0.91 : .13,
            period: pair ? 360 : 84,
            phase: j * math.pi,
          ),
        );
      }
    }
    final anchor = pair ? null : primary;
    final luminosity = host == null
        ? 2 * math.log(scale) / math.ln10
        : host.logLuminosity;
    final unit = math.pow(10, (luminosity ?? 0) / 2).toDouble();
    // Only fictional systems use a decorative, evenly spread layout.
    double generatedRadius(double au) =>
        .275 +
        .535 *
            math.log(au / sorted.first.au!) /
            math.log(sorted.last.au! / sorted.first.au!);
    final zone =
        luminosity == null || count != 1 || (host != null && units == null)
        ? null
        : host == null
        ? (generatedRadius(.95 * unit), generatedRadius(1.67 * unit))
        : (.95 * unit * factor, 1.67 * unit * factor);
    const swatches = [
      0xff9ebacb,
      0xffc4916f,
      0xffd9c6ab,
      0xff859bb5,
      0xffbda090,
      0xffacb9b2,
    ];
    final closePair =
        host != null &&
        sorted.length == 2 &&
        axis(sorted.first) > .8 * axis(sorted.last);
    for (var i = 0; i < sorted.length; i++) {
      final p = sorted[i];
      final radius = p.earthRadii;
      final giant = (radius ?? 0) > 5;
      final days = elements[p]?.days;
      final body = Body(
        p.name,
        BodyKind.planet,
        Color(
          host == null
              ? swatches[(i + _seed(id)) % swatches.length]
              : Surface.forPlanet(p).tint,
        ),
        host == null
            ? .046 + .008 * math.sqrt(radius!)
            : radius == null
            ? .051
            : .076 * radius / largest,
        physicalSize: units == null || radius == null
            ? null
            : radius * earthRadiusAu * units,
        planet: p,
        parent: p.circumbinary ? null : primary,
        orbit: host == null ? generatedRadius(axis(p)) : axis(p) * factor,
        au: elements[p]?.au,
        days: days,
        period: host == null
            ? 72 + 33 * math.log(1 + 73 * math.pow(axis(p), 1.5))
            : days == null
            ? null
            : days / rate!,
        // A close pair starts near conjunction so its spacing is easy to see.
        phase: closePair
            ? -.65 + i * .42
            : i * 2.4 + .3 + rng.nextDouble() * .34,
        ecc: p.eccentricity ?? 0,
        tilt: host == null ? (rng.nextDouble() - .5) * .14 : 0,
        rings: host == null && i == sorted.length - 2,
      );
      bodies.add(body);
      if (host == null && (giant || rng.nextBool())) {
        for (var m = 0; m < (giant ? 2 : 1); m++) {
          bodies.add(
            Body(
              'Moon ${m + 1} · ${body.name}',
              BodyKind.moon,
              const Color(0xffd6dce1),
              .012,
              parent: body,
              orbit: .153 + m * .035,
              period: 25 + m * 12.7,
              phase: rng.nextDouble() * 6,
              tilt: .25,
            ),
          );
        }
      }
    }
    // No fictional moons, rings or dust are added to reported systems.
    return SystemScene._(
      title,
      host,
      bodies,
      zone,
      host == null ? 0.94 : null,
      anchor,
      units,
      rate,
    );
  }
}

class Viewpoint {
  double yaw = 0, elevation = .67, zoom = 1;
  Body? focus;
  void reset({bool scientific = false}) {
    yaw = 0;
    elevation = scientific ? math.pi / 2 : .67;
    zoom = 1;
    focus = null;
  }
}

class Projection {
  Projection(
    SystemScene scene,
    Viewpoint camera,
    Size size,
    double time,
    bool zone, {
    bool scientific = false,
  }) : center = size.center(Offset.zero),
       origin =
           camera.focus?.position(time, scientific: scientific) ?? Vec3.zero,
       unit =
           math.min(
             size.width,
             size.height / math.max(.7, math.sin(camera.elevation).abs()),
           ) *
           .47 *
           camera.zoom /
           (zone ? math.max(1, scene.zone?.$2 ?? 1) : 1),
       x = Vec3(math.cos(camera.yaw), -math.sin(camera.yaw), 0),
       z = Vec3(
         math.sin(camera.yaw) * math.cos(camera.elevation),
         math.cos(camera.yaw) * math.cos(camera.elevation),
         math.sin(camera.elevation),
       );
  final Offset center;
  final double unit;
  final Vec3 origin, x, z;
  late final y = z.cross(x);
  Offset point(Vec3 p) {
    final v = p - origin;
    return center + Offset(v.dot(x), v.dot(y)) * unit;
  }

  double depth(Vec3 p) => p.dot(z);
}
