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
  Body? selected;

  Projection projection(Size size) =>
      Projection(scene, camera, size, seconds, zone);
  Body? hit(Offset spot, Size size) {
    final p = projection(size);
    Body? nearest;
    var best = double.infinity;
    for (final b in scene.bodies) {
      final v = b.position(seconds);
      final d = (spot - p.point(v)).distance;
      final score = d - p.depth(v) * .1;
      if (d <= math.max(20, b.size * p.unit) && score < best) {
        nearest = b;
        best = score;
      }
    }
    return nearest;
  }

  void focus(Body? b) {
    selected = b;
    if (b == null) {
      camera.reset();
      return;
    }
    camera.focus = b;
    camera.zoom = b.kind == BodyKind.star ? 2 : 4;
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
    final projection = view.projection(size);
    final frame = Offset.zero & size;
    final brush = Paint();
    canvas.save();
    canvas.clipRect(frame);
    canvas.drawColor(Colors.black, BlendMode.src);
    final center = projection.point(scene.anchor?.position(t) ?? Vec3.zero);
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
    final bodies = scene.bodies.map((b) => (b, b.position(t))).toList()
      ..sort(
        (a, b) => projection.depth(a.$2).compareTo(projection.depth(b.$2)),
      );
    if (view.trails != Trails.off) {
      for (final (body, _) in bodies) {
        if (body.orbit == 0) continue;
        final origin = body.parent?.position(t) ?? Vec3.zero;
        if (view.trails == Trails.dotted) {
          _dottedOrbit(canvas, projection, body, origin);
          continue;
        }
        final fade = view.trails == Trails.fading;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = body == view.selected ? 1.55 : .9;
        final path = Path();
        final pieces = fade ? 14 : 1;
        final steps = fade ? 4 : 100;
        for (var i = 0; i < pieces; i++) {
          path.reset();
          for (var k = 0; k <= steps; k++) {
            final a = (i + k / steps) / pieces;
            final pos =
                origin + body.relative(t - body.period * a * (fade ? .46 : 1));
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
      final r = math.max(3.5, b.size * projection.unit);
      stars.add((projection.depth(v), Rect.fromCircle(center: pt, radius: r)));
      _sphere(canvas, pt, r, b, v, projection);
    }
    for (final (b, v) in bodies) {
      final pt = projection.point(v);
      final r = math.max(
        b.kind == BodyKind.moon ? 1.7 : 3.5,
        b.size * projection.unit,
      );
      occupied.add(Rect.fromCircle(center: pt, radius: r + 2));
      if (b.kind != BodyKind.star) {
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
        final gap = b.size * projection.unit * (b.rings ? 2 : 1) + 7;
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
    canvas.restore();
  }

  // Only a change of camera or scale requires resampling. Moons reuse the
  // same points translated to the current position of their parent.
  final _dots = <Body, List<Offset>>{};
  (double, double, double)? _lastCamera;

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
    canvas.drawPoints(
      ui.PointMode.points,
      dots,
      Paint()
        ..color = const Color(0x6b999999)
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.05,
    );
    canvas.restore();
  }

  // Screen-space arc length keeps dots evenly spaced on tilted ellipses.
  List<Offset> _sampleOrbit(Projection p, Body body, double radius) {
    final path = Path();
    final segments = (radius * .55).round().clamp(48, 240);
    for (var j = 0; j < segments; j++) {
      final v = body.relative(body.period * j / segments);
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
    final count = (metric.length / 6.5).round();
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
      final d = (star.position(view.seconds) - location).normalized;
      return Vec3(d.dot(p.x), d.dot(p.y), d.dot(p.z));
    }

    final light = lightFrom(stars.first);
    final second = stars[1].kind == BodyKind.star ? stars[1] : null;
    final fill = second == null ? Vec3.zero : lightFrom(second);
    final power = second == null
        ? 0.0
        : math.min(
            .6,
            math
                .pow(
                  (stars.first.position(view.seconds) - location).length *
                      second.size /
                      math.max(
                        .001,
                        (second.position(view.seconds) - location).length *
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
        : (b.planet?.earthRadii ?? 0) > 4
        ? 2.0
        : 1.0;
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
