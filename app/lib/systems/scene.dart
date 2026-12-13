import 'dart:math' as math;
import 'dart:ui';

import '../sky_view/astro_math.dart';
import 'catalog.dart';

enum BodyKind { star, planet, moon }

enum Trails { dotted, fading, full, off }

/// Focus-relative ellipse. Coordinates and angular speeds are for display only.
class Body {
  Body(
    this.name,
    this.kind,
    this.color,
    this.size, {
    this.parent,
    this.orbit = 0,
    this.period = 1,
    this.phase = 0,
    this.ecc = 0,
    this.tilt = 0,
    this.rings = false,
    this.planet,
  });
  final String name;
  final BodyKind kind;
  final Color color;
  final double size, orbit, period, phase, ecc, tilt;
  final Body? parent;
  final bool rings;
  final Planet? planet;

  Vec3 relative(double seconds) {
    if (orbit == 0) return Vec3.zero;
    final mean = phase + seconds * 2 * math.pi / period;
    var anomaly = mean;
    for (var i = 0; i < 4 && ecc > 0; i++) {
      anomaly -=
          (anomaly - ecc * math.sin(anomaly) - mean) /
          (1 - ecc * math.cos(anomaly));
    }
    final y = orbit * math.sqrt(1 - ecc * ecc) * math.sin(anomaly);
    return Vec3(
      orbit * (math.cos(anomaly) - ecc),
      y * math.cos(tilt),
      y * math.sin(tilt),
    );
  }

  Vec3 position(double seconds) =>
      (parent?.position(seconds) ?? Vec3.zero) + relative(seconds);
}

int _seed(String id) =>
    id.codeUnits.fold(17, (n, c) => (n * 31 + c) & 0x7fffffff);

/// Map AU to compressed orbit radii, interpolating the zone and debris belt on
/// the same axis as the planets. Keep close neighbours individually selectable.
class OrbitScale {
  OrbitScale(this.axes, this.outer, this.inner);
  final List<double> axes;
  final double outer, inner;
  double at(int i) => axes.length == 1
      ? outer * .72
      : inner + (outer - inner) * i / (axes.length - 1);
  double radius(double au) {
    for (var i = 1; i < axes.length; i++) {
      if (au <= axes[i] && au >= axes[i - 1] && axes[i] > axes[i - 1]) {
        return lerpDouble(
          at(i - 1),
          at(i),
          math.log(au / axes[i - 1]) / math.log(axes[i] / axes[i - 1]),
        )!;
      }
    }
    if (au < axes.first) return at(0) * math.pow(au / axes.first, .38);
    return at(axes.length - 1) + .18 * math.log(au / axes.last);
  }
}

class SystemScene {
  SystemScene._(
    this.title,
    this.host,
    this.bodies,
    this.zone,
    this.disc,
    this.anchor,
  );
  final String title;
  final Host? host;
  final List<Body> bodies;
  final (double, double)? zone;
  final double? disc;
  final Body? anchor;
  bool get generated => host == null;
  Evidence get evidence => host?.evidence ?? Evidence.generated;
  bool get mixed => host?.mixed ?? false;
  String get tag => host?.tag ?? evidence.label;
  String get explanation => generated
      ? 'Only the target star is real. NightSky generated these worlds, moons and orbits for exploration.'
      : 'Data from ${host!.source}. ${switch (evidence) {
          Evidence.candidate => "These transit signals may be planets. They are unconfirmed.",
          Evidence.reported => "Reported companion, shown separately from NASA confirmations.",
          Evidence.disputed => "These detections are disputed.",
          _ => mixed ? "Some detections are disputed. Select a world to check its status." : "",
        }} Orbit speeds, positions, sizes, colours and stellar layouts are illustrative. Missing parameters are approximated.';

  factory SystemScene.create(
    String id,
    String title, {
    Host? host,
    Color? starColor,
  }) {
    final rng = math.Random(_seed(id));
    final color = host?.color ?? starColor ?? const Color(0xffffd18c);
    // A repeatable fictional family. A cooler star gets a more compact layout.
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
    double axis(Planet p) {
      if ((p.au ?? 0) > 0) return p.au!;
      final mass = host?.solarMass ?? 1;
      return math
          .pow(
            math.pow((p.days ?? 365) / 365.25, 2) * (mass > 0 ? mass : 1),
            1 / 3,
          )
          .toDouble();
    }

    final sorted = [...planets]..sort((a, b) => axis(a).compareTo(axis(b)));
    final bodies = <Body>[];
    final count = host?.stars ?? 1;
    final pair = sorted.any((p) => p.circumbinary);
    final primary = Body(
      title,
      BodyKind.star,
      color,
      count == 1 ? .127 : .083,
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
    final radii = OrbitScale(
      sorted.map(axis).toList(),
      count == 1
          ? 0.81
          : pair
          ? 0.74
          : .57,
      pair ? 0.34 : .275,
    );
    final luminosity = host == null
        ? 2 * math.log(scale) / math.ln10
        : host.logLuminosity;
    final unit = math.pow(10, (luminosity ?? 0) / 2).toDouble();
    final zone = luminosity == null || count != 1
        ? null
        : (radii.radius(.95 * unit), radii.radius(1.67 * unit));
    const swatches = [
      0xff9ebacb,
      0xffc4916f,
      0xffd9c6ab,
      0xff859bb5,
      0xffbda090,
      0xffacb9b2,
    ];
    for (var i = 0; i < sorted.length; i++) {
      final p = sorted[i];
      final giant = (p.earthRadii ?? 0) > 5;
      final r = radii.at(i);
      final days = p.days ?? 365 * math.pow(axis(p), 1.5);
      final period = 72 + 33 * math.log(1 + days / 5);
      final body = Body(
        p.name,
        BodyKind.planet,
        Color(swatches[(i + _seed(id)) % swatches.length]),
        .046 + .008 * math.sqrt((p.earthRadii ?? 2).clamp(.1, 14)),
        planet: p,
        parent: p.circumbinary ? null : primary,
        orbit: r,
        period: period,
        phase: i * 2.4 + .3 + rng.nextDouble() * .34,
        ecc: (p.eccentricity ?? 0).clamp(0, .32),
        tilt: (rng.nextDouble() - .5) * .14,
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
    );
  }
}

class Viewpoint {
  double yaw = 0, elevation = .67, zoom = 1;
  Body? focus;
  void reset() {
    yaw = 0;
    elevation = .67;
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
    bool zone,
  ) : center = size.center(Offset.zero),
      origin = camera.focus?.position(time) ?? Vec3.zero,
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
