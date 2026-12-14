import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../sky_view/astro_math.dart';
import 'catalog.dart';
import 'scene.dart';

class OrbitView {
  OrbitView(this.scene);
  final SystemScene scene;
  final camera = Viewpoint();
  double seconds = 0;
  int speed = 1;
  bool paused = false, labels = false, zone = false;
  Trails trails = Trails.dotted;
  bool controls = false;
  bool scientific = false;
  double get maxZoom => scientific
      ? 1e7
      : scene.generated
      ? 9
      : 10000;

  Vec3 position(Body b) => b.position(seconds, scientific: scientific);
  double radius(Body b, Projection p) {
    if (scientific) return (b.physicalSize ?? 0) * p.unit;
    if (scene.generated) {
      return math.max(b.kind == BodyKind.moon ? 1.7 : 3.5, b.size * p.unit);
    }
    // Keep the whole planet family on one enlargement factor. When
    // exploring a wide system, zoom past enlarged symbols to resolve orbits.
    final pixels = b.size * p.unit;
    if (b.kind == BodyKind.star && b != scene.bodies.first) {
      return pixels;
    }
    if (b.kind == BodyKind.star) {
      return math.min(
        55,
        math.min(pixels, math.max(3.5, scene.innermost * p.unit * .40)),
      );
    }
    final enlarged = pixels * scene.enlargement;
    return camera.focus?.kind == BodyKind.planet
        ? enlarged
        : math.min(enlarged, b.size * 380);
  }

  void setScientific(bool enabled) {
    if (enabled && !scene.scientificAvailable) return;
    scientific = enabled;
    camera.reset(scientific: enabled);
    if (selected != null && !scene.visible(selected!, enabled)) selected = null;
  }

  Body? selected;

  Projection projection(Size size) =>
      Projection(scene, camera, size, seconds, zone, scientific: scientific);
  Body? hit(Offset spot, Size size) {
    final p = projection(size);
    Body? nearest;
    var best = double.infinity;
    for (final b in scene.bodies) {
      if (!scene.visible(b, scientific)) continue;
      final v = position(b);
      final d = (spot - p.point(v)).distance;
      final score = d - p.depth(v) * .1;
      if (d <= math.max(20, radius(b, p)) && score < best) {
        nearest = b;
        best = score;
      }
    }
    return nearest;
  }

  void focus(Body? b) {
    selected = b;
    if (b == null) {
      camera.reset(scientific: scientific);
      return;
    }
    if (!scene.visible(b, scientific)) return;
    camera.focus = b;
    final r = scientific
        ? b.physicalSize
        : b.kind == BodyKind.planet
        ? b.size * scene.enlargement
        : b == scene.bodies.first
        ? math.min(b.size, scene.innermost * .6)
        : b.size;
    final zoom = scene.generated
        ? (b.kind == BodyKind.star ? 2.0 : 4.0)
        : r == null
        ? 3.0
        : .27 / r;
    camera.zoom = (zoom * (zone ? math.max(1, scene.zone?.$2 ?? 1) : 1)).clamp(
      1,
      maxZoom,
    );
  }
}

class OrbitPainter extends CustomPainter {
  final List<ui.FragmentShader> shaders;
  OrbitPainter(this.view, Listenable repaint, this.shaders)
    : super(repaint: repaint);
  final OrbitView view;
  static final _dust = _particles(210);
  static List<Vec3> _particles(int count) {
    final random = math.Random(33);
    return List.generate(
      count,
      (_) =>
          Vec3(random.nextDouble(), random.nextDouble(), random.nextDouble()),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scene = view.scene;
    final t = view.seconds;
    final scientific = view.scientific;
    final projection = view.projection(size);
    final frame = Offset.zero & size;
    final brush = Paint();
    canvas.save();
    canvas.clipRect(frame);
    canvas.drawColor(Colors.black, BlendMode.src);
    final center = projection.point(
      scene.anchor == null ? Vec3.zero : view.position(scene.anchor!),
    );
    Rect ring(double radius) => Rect.fromCenter(
      center: center,
      width: 2 * radius * projection.unit,
      height:
          2 * radius * projection.unit * math.sin(view.camera.elevation).abs(),
    );
    if (view.zone && scene.zone != null) {
      final (start, end) = scene.zone!;
      final path = Path()
        ..fillType = PathFillType.evenOdd
        ..addOval(ring(start))
        ..addOval(ring(end));
      canvas.drawPath(path, brush..color = const Color(0x3343d8ab));
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0x8060dab2),
      );
    }
    if (scene.disc case final double radius) {
      for (final star in _dust) {
        final a = star.x * 2 * math.pi + t * .02;
        final r = radius + .08 * (star.y - .5);
        final v = Vec3(r * math.cos(a), r * math.sin(a), .02 * (star.z - .5));
        canvas.drawCircle(
          projection.point(v),
          .17 + star.z * .54,
          brush..color = const Color(0x55837a6d),
        );
      }
    }
    final bodies =
        scene.bodies
            .where((b) => scene.visible(b, scientific))
            .map((b) => (b, view.position(b)))
            .toList()
          ..sort(
            (a, b) => projection.depth(a.$2).compareTo(projection.depth(b.$2)),
          );
    if (view.trails != Trails.off) {
      for (final (body, _) in bodies) {
        if (body.orbit == 0 ||
            (scientific && body.kind == BodyKind.star) ||
            body.projected) {
          continue;
        }
        final origin = body.parent == null
            ? Vec3.zero
            : view.position(body.parent!);
        if (body.orbit * projection.unit > 1800) {
          _closeOrbit(canvas, projection, body, origin, frame);
          continue;
        }
        if (view.trails == Trails.dotted) {
          _dottedOrbit(canvas, projection, body, origin);
          continue;
        }
        final fade = view.trails == Trails.fading && body.period != null;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = body == view.selected ? 1.55 : .9;
        final path = Path();
        final pieces = fade ? 14 : 1;
        final start = body.anomalyAt(t);
        final steps =
            (math.max(112, math.sqrt(body.orbit * projection.unit) * 5) /
                    pieces)
                .ceil();
        for (var i = 0; i < pieces; i++) {
          path.reset();
          for (var k = 0; k <= steps; k++) {
            final a = (i + k / steps) / pieces;
            final pos =
                origin +
                (fade
                    ? body.relative(t - body.period! * a * .46)
                    : body.atAnomaly(start - 2 * math.pi * a));
            final pt = projection.point(pos);
            if (k == 0) {
              path.moveTo(pt.dx, pt.dy);
            } else {
              path.lineTo(pt.dx, pt.dy);
            }
          }
          paint.color = body.color.withValues(
            alpha: fade ? .34 * (1 - i / pieces) : .24,
          );
          canvas.drawPath(path, paint);
        }
      }
    }

    final occupied = <Rect>[];
    // Paint the bloom behind all opaque surfaces. Only the stellar disc
    // occludes a planet passing behind the star, never its diffuse halo.
    final stars = <(double, Rect)>[];
    for (final (b, v) in bodies) {
      if (b.kind != BodyKind.star) continue;
      final pt = projection.point(v);
      final r = view.radius(b, projection);
      if (r < .5) continue;
      stars.add((projection.depth(v), Rect.fromCircle(center: pt, radius: r)));
      _sphere(canvas, pt, r, b, v, projection);
    }
    for (final (b, v) in bodies) {
      final pt = projection.point(v);
      final r = view.radius(b, projection);
      occupied.add(Rect.fromCircle(center: pt, radius: r + 2));
      if (r < 2.5 && !scene.generated) {
        // This finder ring is separate from the physical disc. A cross
        // indicates a missing radius or a circumbinary centre of mass.
        final marker = Paint()
          ..color = b.color.withValues(alpha: .85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        if (b.physicalSize == null && scientific) {
          canvas.drawLine(
            pt - const Offset(4, 0),
            pt + const Offset(4, 0),
            marker,
          );
          canvas.drawLine(
            pt - const Offset(0, 4),
            pt + const Offset(0, 4),
            marker,
          );
        } else {
          canvas.drawCircle(pt, 4, marker);
        }
      }
      if (b.kind != BodyKind.star && r >= .5) {
        final bounds = Rect.fromCircle(
          center: pt,
          radius: r * (b.rings ? 2.2 : 1) + 1,
        );
        canvas.save();
        for (final (depth, disc) in stars) {
          if (depth > projection.depth(v) && bounds.overlaps(disc)) {
            canvas.clipPath(
              Path()
                ..fillType = PathFillType.evenOdd
                ..addRect(bounds)
                ..addOval(disc),
            );
          }
        }
        _sphere(canvas, pt, r, b, v, projection);
        canvas.restore();
      }
      if (b == view.selected && view.controls && b != view.camera.focus) {
        canvas.drawCircle(
          pt,
          r + 5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = Colors.white,
        );
      }
    }
    if (view.labels) {
      for (final (b, v) in bodies.reversed) {
        if (b.kind != BodyKind.planet && b != view.selected) continue;
        final at = projection.point(v);
        final disputed = b.planet?.evidence == Evidence.disputed;
        final title =
            b.planet?.name.replaceFirst(
              scene.generated ? 'World ' : '${scene.host!.name} ',
              '',
            ) ??
            b.name;
        final text = TextPainter(
          text: TextSpan(
            text: disputed ? '$title ?' : title,
            style: TextStyle(
              fontFamily: 'Roboto',
              fontSize: 12,
              color: disputed ? Colors.amber : const Color(0xffe0ebff),
              shadows: const [Shadow(color: Colors.black, blurRadius: 3)],
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: 110);
        final gap = view.radius(b, projection) * (b.rings ? 2 : 1) + 7;
        for (final delta in [
          Offset(gap, -text.height / 2),
          Offset(-gap - text.width, -text.height / 2),
          Offset(-text.width / 2, gap),
          Offset(-text.width / 2, -gap - text.height),
        ]) {
          final box = (at + delta & text.size).inflate(2);
          if (!frame.contains(box.topLeft) ||
              !frame.contains(box.bottomRight) ||
              occupied.any(box.overlaps)) {
            continue;
          }
          occupied.add(box);
          text.paint(canvas, at + delta);
          break;
        }
        text.dispose();
      }
    }
    if (scientific) {
      _scaleBar(canvas, projection.unit * scene.unitsPerAu!, size);
    }
    canvas.restore();
  }

  void _scaleBar(Canvas canvas, double pixelsPerAu, Size size) {
    final target = math.min(86, size.width * .25) / pixelsPerAu;
    if (!target.isFinite || target <= 0) return;
    final base = math
        .pow(10, (math.log(target) / math.ln10).floor())
        .toDouble();
    final au =
        base *
        (target >= base * 5
            ? 5
            : target >= base * 2
            ? 2
            : 1);
    final label = TextPainter(
      text: TextSpan(
        text: '${double.parse(au.toStringAsPrecision(1))} AU',
        style: const TextStyle(
          fontFamily: 'Roboto',
          fontSize: 11,
          color: Colors.white70,
          shadows: [Shadow(blurRadius: 3, color: Colors.black)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final left = Offset(14, 48 + label.height);
    final right = left + Offset(au * pixelsPerAu, 0);
    label.paint(canvas, const Offset(14, 45));
    label.dispose();
    final pen = Paint()..color = Colors.white60;
    canvas.drawLine(left, right, pen);
    for (final point in [left, right]) {
      canvas.drawLine(
        point - const Offset(0, 2),
        point + const Offset(0, 2),
        pen,
      );
    }
  }

  // Only a change of camera or scale requires resampling. Moons reuse the
  // same points translated to the current position of their parent.
  final _dots = <Body, List<Offset>>{};
  (double, double, double)? _lastCamera;

  // A focused planet can have a billion-pixel orbit. Subdivide only arcs
  // reaching the viewport, in double precision before handing off to Skia.
  void _closeOrbit(
    Canvas canvas,
    Projection p,
    Body b,
    Vec3 origin,
    Rect frame,
  ) {
    final radius = b.orbit * p.unit;
    final dotted = view.trails == Trails.dotted;
    final fade = view.trails == Trails.fading && b.period != null;
    final start = b.anomalyAt(view.seconds);
    final dots = <Offset>[];
    final brush = Paint()
      ..strokeWidth = b == view.selected ? 1.55 : .9
      ..color = b.color.withValues(alpha: .24);
    double next = 0;
    Offset point(double a) => p.point(origin + b.atAnomaly(a));
    void arc(double a, double z, Offset left, Offset right) {
      // Linear interpolation error is bounded by max |f''| * span² / 8.
      final error = radius * (z - a) * (z - a) / 8;
      if (!frame
          .inflate(error + 2)
          .overlaps(Rect.fromPoints(left, right).inflate(.1))) {
        return;
      }
      final mid = (a + z) / 2;
      if (error > .20) {
        final m = point(mid);
        arc(a, mid, left, m);
        arc(mid, z, m, right);
        return;
      }
      if (dotted) {
        final length = (right - left).distance;
        if (length == 0) return;
        // Bound work even if the chord crosses a tiny part of the frame.
        next = math.max(
          next,
          (left - frame.center).distance - frame.longestSide,
        );
        for (; next < length; next += 6.5) {
          final dot = Offset.lerp(left, right, next / length)!;
          if (frame.inflate(2).contains(dot)) dots.add(dot);
          if ((dot - frame.center).distance > frame.longestSide) break;
        }
        next = (next - length) % 6.5;
      } else {
        if (fade) {
          final elapsed =
              (start - mid - b.ecc * (math.sin(start) - math.sin(mid))) /
              (2 * math.pi);
          if (elapsed > .46) return;
          brush.color = b.color.withValues(alpha: .34 * (1 - elapsed / .46));
        }
        canvas.drawLine(left, right, brush);
      }
    }

    final first = point(start);
    arc(start, start - 2 * math.pi, first, first);
    if (dots.isNotEmpty) {
      canvas.drawPoints(ui.PointMode.points, dots, _dotPaint);
    }
  }

  static final _dotPaint = Paint()
    ..color = const Color(0x6b999999)
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 1.05;

  void _dottedOrbit(Canvas canvas, Projection p, Body body, Vec3 origin) {
    final radius = body.orbit * p.unit;
    if (radius < 13 || (body.kind == BodyKind.moon && radius < 32)) return;
    final key = (view.camera.yaw, view.camera.elevation, p.unit);
    if (_lastCamera != key) {
      _lastCamera = key;
      _dots.clear();
    }
    final dots = _dots.putIfAbsent(body, () => _sampleOrbit(p, body, radius));
    final offset = p.point(origin);
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawPoints(ui.PointMode.points, dots, _dotPaint);
    canvas.restore();
  }

  // Screen-space arc length keeps dots evenly spaced on tilted ellipses.
  List<Offset> _sampleOrbit(Projection p, Body body, double radius) {
    final path = Path();
    final segments = (radius * .55).round().clamp(48, 240);
    for (var j = 0; j < segments; j++) {
      final v = body.atAnomaly(2 * math.pi * j / segments);
      final point = Offset(v.dot(p.x), v.dot(p.y)) * p.unit;
      if (j == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    final metric = path.computeMetrics().firstOrNull;
    if (metric == null) return const [];
    final count = (metric.length / 6.5).round().clamp(0, 4096);
    final dots = <Offset>[];
    for (var j = 0; j < count; j++) {
      final tangent = metric.getTangentForOffset(metric.length * j / count);
      if (tangent != null) dots.add(tangent.position);
    }
    return dots;
  }

  void _sphere(
    Canvas canvas,
    Offset center,
    double radius,
    Body b,
    Vec3 location,
    Projection p,
  ) {
    final stars = view.scene.bodies;
    final isStar = b.kind == BodyKind.star;
    final extent =
        radius *
            (isStar
                ? 7
                : b.rings
                ? 2.2
                : 1) +
        1;
    final bounds = Rect.fromCircle(center: center, radius: extent);
    if (!canvas.getLocalClipBounds().overlaps(bounds)) return;
    Vec3 lightFrom(Body star) {
      final d = (view.position(star) - location).normalized;
      return Vec3(d.dot(p.x), d.dot(p.y), d.dot(p.z));
    }

    final light = lightFrom(stars.first);
    final second = !view.scientific && stars[1].kind == BodyKind.star
        ? stars[1]
        : null;
    final fill = second == null ? Vec3.zero : lightFrom(second);
    final power = second == null
        ? 0.0
        : math.min(
            .6,
            math
                .pow(
                  (view.position(stars.first) - location).length *
                      second.size /
                      math.max(
                        .001,
                        (view.position(second) - location).length *
                            stars.first.size,
                      ),
                  2,
                )
                .toDouble(),
          );
    if (shaders.isEmpty) {
      _fallback(canvas, center, radius, b, light);
      return;
    }
    final i = stars.indexOf(b);
    final shader = shaders[i];
    final kind = isStar
        ? 0.0
        : b.kind == BodyKind.moon
        ? 3.0
        : Surface.forPlanet(b.planet!).shader;
    final uniforms = [
      center.dx,
      center.dy,
      radius,
      b.color.r,
      b.color.g,
      b.color.b,
      light.x,
      light.y,
      light.z,
      kind,
      view.seconds,
      i * 1.77,
      math.sin(view.camera.elevation + .18).clamp(-.99, .99),
      b.rings ? 1.0 : 0.0,
      fill.x,
      fill.y,
      fill.z,
      power,
    ];
    for (var j = 0; j < uniforms.length; j++) {
      shader.setFloat(j, uniforms[j]);
    }
    canvas.drawRect(bounds, Paint()..shader = shader);
  }

  // Preserve a dark nightside even on devices without runtime effects.
  void _fallback(
    Canvas canvas,
    Offset center,
    double r,
    Body body,
    Vec3 light,
  ) {
    final ink = Paint();
    if (body.kind == BodyKind.star) {
      canvas.drawCircle(
        center,
        r * 4,
        ink
          ..shader = ui.Gradient.radial(
            center,
            r * 4,
            [Colors.white, body.color, body.color.withValues(alpha: 0)],
            [0, .24, 1],
          ),
      );
      return;
    }
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(math.atan2(light.y, light.x));
    canvas.drawCircle(Offset.zero, r, ink..color = Colors.black);
    final phase = Path()..moveTo(0, -r);
    for (var j = 1; j <= 48; j++) {
      final t = math.pi * j / 48;
      phase.lineTo(r * math.sin(t), -r * math.cos(t));
    }
    for (var j = 48; j >= 0; j--) {
      final t = math.pi * j / 48;
      phase.lineTo(-light.z * r * math.sin(t), -r * math.cos(t));
    }
    canvas.drawPath(
      phase,
      ink
        ..shader = ui.Gradient.radial(Offset(r * .7, 0), 1.65 * r, [
          body.color,
          Colors.black,
        ]),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(OrbitPainter oldDelegate) => true;
}
