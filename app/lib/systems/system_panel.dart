import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../sky_view/sky_catalog.dart';
import 'catalog.dart';
import 'orbit_painter.dart';
import 'scene.dart';

class SystemPanel extends ConsumerStatefulWidget {
  const SystemPanel({super.key, required this.landmark});
  final Landmark landmark;
  @override
  ConsumerState<SystemPanel> createState() => _SystemPanelState();
}

class _SystemPanelState extends ConsumerState<SystemPanel>
    with AutomaticKeepAliveClientMixin {
  OrbitView? _view;
  @override
  bool get wantKeepAlive => true;

  OrbitView _make(Host? host) {
    final lm = widget.landmark;
    final sky = ref.read(skyCatalogProvider).value;
    final hip = int.tryParse(lm.id.replaceFirst('HIP', ''));
    final i = hip == null ? -1 : sky?.indexOfHip(hip) ?? -1;
    final scene = SystemScene.create(
      lm.id,
      lm.name,
      host: host,
      starColor: i < 0 ? null : Color(sky!.starColorArgb[i]),
    );
    return OrbitView(scene)..paused = MediaQuery.disableAnimationsOf(context);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final archive = ref.watch(systemsProvider);
    if (archive.hasError) {
      return TextButton(
        onPressed: () => ref.invalidate(systemsProvider),
        child: const Text('Retry loading planetary catalogue'),
      );
    }
    final data = archive.value;
    if (data == null) return const SizedBox.shrink();
    final host = data.hosts[widget.landmark.id];
    if (host != null && _view?.scene.host != host) _view = _make(host);
    if (_view == null) {
      ref.watch(skyCatalogProvider);
      return ListTile(
        title: const Text(
          'No planets listed for this star',
          style: TextStyle(fontSize: 14),
        ),
        subtitle: const Text('Explore a hypothetical system'),
        trailing: const Icon(Icons.auto_awesome_outlined),
        onTap: () => setState(() => _view = _make(null)),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: SystemViewer(
          view: _view!,
          snapshot: data.date,
          onClose: host == null ? () => setState(() => _view = null) : null,
        ),
      ),
    );
  }
}

class SystemViewer extends StatefulWidget {
  const SystemViewer({
    super.key,
    required this.view,
    required this.snapshot,
    this.fullscreen = false,
    this.onClose,
  });
  final OrbitView view;
  final String snapshot;
  final bool fullscreen;
  final VoidCallback? onClose;
  @override
  State<SystemViewer> createState() => _SystemViewerState();
}

class _SystemViewerState extends State<SystemViewer>
    with SingleTickerProviderStateMixin {
  OrbitView get v => widget.view;
  SystemScene get scene => v.scene;
  final _repaint = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration? _previous;
  ScrollPosition? _scroll;
  bool _covered = false;
  double _scale = 1;
  Offset? _hold;
  Size _size = Size.zero;
  Timer? _hide;
  static final _program = ui.FragmentProgram.fromAsset(
    'shaders/orbital_body.frag',
  );
  final _shaders = <ui.FragmentShader>[];

  Future<void> _loadEffects() async {
    try {
      final program = await _program;
      if (!mounted) return;
      for (final _ in scene.bodies) {
        _shaders.add(program.fragmentShader());
      }
      _repaint.value++;
    } catch (error) {
      debugPrint('Orbital lighting unavailable: $error');
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (v.paused ||
        !v.controls ||
        v.selected != null ||
        MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => v.controls = false);
    });
  }

  void _toggle() {
    setState(() {
      if (v.selected != null) {
        v.selected = null;
        v.controls = false;
      } else {
        v.controls = !v.controls;
      }
    });
    _scheduleHide();
  }

  static const _mint = Color(0xff90e6d8);
  static const _amber = Color(0xffffcc80);

  @override
  void initState() {
    super.initState();
    _loadEffects();
    _ticker = createTicker((elapsed) {
      final delta = elapsed - (_previous ?? elapsed);
      _previous = elapsed;
      v.seconds += delta.inMicroseconds.clamp(0, 80000) / 1e6 * v.speed;
      _repaint.value++;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll?.removeListener(_sync);
    _scroll = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    _scroll?.addListener(_sync);
    TickerMode.valuesOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  void _sync() {
    final box = context.findRenderObject() as RenderBox?;
    final visible =
        box != null &&
        box.attached &&
        box.hasSize &&
        (box.localToGlobal(Offset.zero) & box.size).overlaps(
          Offset.zero & MediaQuery.sizeOf(context),
        );
    final play =
        visible &&
        !_covered &&
        !v.paused &&
        TickerMode.valuesOf(context).enabled;
    if (play == _ticker.isActive) return;
    _previous = null;
    if (play) {
      _ticker.start();
    } else {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_sync);
    _hide?.cancel();
    for (final shader in _shaders) {
      shader.dispose();
    }
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  Future<void> _expand() async {
    if (widget.fullscreen) {
      Navigator.of(context).pop();
      return;
    }
    _hide?.cancel();
    _covered = true;
    _sync();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: SystemViewer(
              view: v,
              snapshot: widget.snapshot,
              fullscreen: true,
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _covered = false);
    _scheduleHide();
    _sync();
  }

  void _rotate(Offset delta) {
    v.camera.yaw += delta.dx * .012;
    v.camera.elevation = (v.camera.elevation + delta.dy * .012).clamp(
      -1.571,
      1.571,
    );
    _repaint.value++;
  }

  void _select(Body? body) {
    setState(() {
      if (v.camera.focus != null) v.focus(body);
      v.selected = body;
      v.controls = true;
    });
  }

  void _info() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${scene.title} · ${scene.tag}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(scene.explanation),
            if (!scene.generated) ...[
              const SizedBox(height: 12),
              Text('Catalogue snapshot · ${widget.snapshot}'),
              if (scene.closestOrbits case final comparison?) ...[
                const SizedBox(height: 12),
                Text(comparison),
              ],
              const SizedBox(height: 12),
              Text(
                v.scientific
                    ? 'Scientific scale · Orbits and known radii share one AU scale. Rings locate tiny bodies. Crosses mark unknown radii or a binary centre of mass. Reset for a face-on view.'
                    : 'Illustrative view · Planets are enlarged together and stars are sized separately. Known orbital distances remain proportional.',
              ),
              if (scene.scientificAvailable)
                TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    setState(() => v.setScientific(!v.scientific));
                  },
                  child: Text(
                    v.scientific
                        ? 'Use illustrative view'
                        : 'Use scientific scale',
                  ),
                )
              else
                const Text(
                  'Scientific scale unavailable without a reliable orbital distance.',
                ),
              if (scene.daysPerSecond case final rate?)
                Text(
                  'At 1×, one second advances ${rate.toStringAsPrecision(4)} simulated days.',
                ),
            ],
            const SizedBox(height: 16),
            const Text(
              'Tap empty space for controls. Hold and drag to rotate. Pinch to zoom. Tap a body for details. Double-tap to follow it, or double-tap empty space to reset. Playback speed is relative to the animation.',
            ),
            if (scene.zone != null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'Green band · Approximate habitable zone based on stellar luminosity. It does not establish that a world supports life.',
                ),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge() {
    final color = scene.evidence == Evidence.catalogue && !scene.mixed
        ? Colors.white70
        : _amber;
    return Semantics(
      button: true,
      label: 'About this simulation',
      child: InkWell(
        onTap: _info,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              radius: .8,
              colors: [Color(0xcf000000), Color(0x00000000)],
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  [
                    if (scene.tag != 'Catalogued') scene.tag,
                    if (!scene.hasOrbits)
                      'Orbit unavailable'
                    else if (!scene.generated)
                      v.scientific ? 'Scientific' : 'Illustrative',
                    if (scene.hasOrbits &&
                        !scene.generated &&
                        (scene.hasMissing || scene.hasEstimates))
                      scene.hasMissing ? 'Partial data' : 'Estimates',
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: 13,
                    color: color,
                    fontWeight: FontWeight.w500,
                    shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Icon(Icons.info_outline, size: 15, color: color),
            ],
          ),
        ),
      ),
    );
  }

  Widget _canvas() => LayoutBuilder(
    builder: (context, box) {
      _size = box.biggest;
      return RepaintBoundary(
        child: GestureDetector(
          key: const Key('orbit-stage'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            final body = v.hit(d.localPosition, _size);
            if (body == null) {
              _toggle();
            } else {
              _hide?.cancel();
              _select(body);
            }
          },
          onDoubleTapDown: (d) => setState(() {
            v.focus(v.hit(d.localPosition, _size));
            v.controls = false;
          }),
          onDoubleTap: () {},
          onScaleStart: (_) => _scale = v.camera.zoom,
          onScaleUpdate: (d) {
            v.camera.zoom = (_scale * d.scale).clamp(.42, v.maxZoom);
            _rotate(d.focalPointDelta);
          },
          onLongPressStart: (d) => _hold = d.localPosition,
          onLongPressMoveUpdate: (d) {
            _rotate(d.localPosition - (_hold ?? d.localPosition));
            _hold = d.localPosition;
          },
          child: Semantics(
            image: true,
            label:
                '${scene.tag} simulation of ${scene.title}. Tap for controls.',
            child: CustomPaint(
              painter: OrbitPainter(v, _repaint, _shaders),
              size: _size,
            ),
          ),
        ),
      );
    },
  );

  Widget _controls() => Row(
    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
    children: [
      IconButton(
        tooltip: v.paused ? 'Play' : 'Pause',
        onPressed: () {
          setState(() => v.paused = !v.paused);
          _scheduleHide();
          _sync();
        },
        icon: Icon(v.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
      ),
      for (final speed in [1, 5, 10])
        Flexible(
          child: TextButton(
            onPressed: () => setState(() => v.speed = speed),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              foregroundColor: v.speed == speed ? _mint : Colors.white70,
              backgroundColor: v.speed == speed
                  ? _mint.withValues(alpha: .12)
                  : null,
              minimumSize: const Size(44, 38),
            ),
            child: Text('$speed×'),
          ),
        ),
      IconButton(
        tooltip: 'Reset view',
        onPressed: () => setState(() => v.focus(null)),
        icon: const Icon(Icons.center_focus_strong),
      ),
      PopupMenuButton<String>(
        tooltip: 'View options',
        icon: const Icon(Icons.tune_rounded),
        onSelected: (key) => setState(() {
          switch (key) {
            case 'scientific':
              v.setScientific(!v.scientific);
            case 'bodies':
              _chooseBody();
            case 'labels':
              v.labels = !v.labels;
            case 'zone':
              v.zone = !v.zone;
            default:
              v.trails = Trails.values.byName(key);
          }
        }),
        itemBuilder: (_) => [
          if (!scene.generated) ...[
            CheckedPopupMenuItem(
              value: 'scientific',
              checked: v.scientific,
              enabled: scene.scientificAvailable,
              child: Text(
                scene.scientificAvailable
                    ? 'Scientific scale'
                    : 'Scale unavailable',
              ),
            ),
            const PopupMenuDivider(),
          ],
          for (final mode in Trails.values)
            CheckedPopupMenuItem(
              value: mode.name,
              checked: v.trails == mode,
              child: Text(switch (mode) {
                Trails.dotted => 'Dotted orbits',
                Trails.full => 'Full orbits',
                Trails.off => 'Hide trails',
                Trails.fading => 'Fading trails',
              }),
            ),
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'bodies', child: Text('Choose a body')),

          CheckedPopupMenuItem(
            value: 'labels',
            checked: v.labels,
            child: const Text('Labels'),
          ),
          CheckedPopupMenuItem(
            value: 'zone',
            checked: v.zone,
            enabled: scene.zone != null,
            child: Text(
              scene.zone == null ? 'Zone unavailable' : 'Habitable zone',
            ),
          ),
        ],
      ),
    ],
  );

  Widget _details(Body b) {
    final p = b.planet;
    final facts = [
      if (scene.generated) 'Hypothetical' else if (p != null) p.evidence.label,
      if (!scene.generated && p != null) ...[
        if (p.classification case final kind?) kind else 'Type unknown',
        if (b.days case final days?)
          p.days == null
              ? 'Est. ${days.toStringAsPrecision(4)} days'
              : '$days days'
        else
          'Period unknown',
        if (b.au case final axis?)
          b.projected
              ? 'Separation ≈ $axis AU (possibly projected)'
              : p.au == null
              ? 'Est. ${axis.toStringAsPrecision(4)} AU'
              : 'Semi-major axis $axis AU'
        else
          'Semi-major axis unknown',
        if (p.earthRadii case final radius?)
          '${p.modelRadius ? "Est. " : ""}$radius Earth radii'
        else
          'Radius unknown',
        if (p.eccentricity == null && !b.unplaced)
          'Circular assumption'
        else if (p.eccentricity != null)
          'e = ${p.eccentricity}',
        if (!scene.visible(b, v.scientific)) 'Orbit unavailable in this view',
      ],
      if (p?.circumbinary == true) 'Orbits the pair',
      if (b.kind == BodyKind.star)
        if (v.scientific && scene.anchor == null && b == scene.bodies.first)
          'Binary centre of mass'
        else if (!scene.generated &&
            b == scene.bodies.first &&
            scene.host!.solarRadii != null)
          'Star · ${scene.host!.solarRadii} solar radii'
        else if (!scene.generated)
          'Star · Radius unknown'
        else
          'Star',
      if (b.rings) 'Rings',
      if (b.kind == BodyKind.moon) 'Moon',
    ];
    return ListTile(
      dense: true,
      title: Text(b.name),
      subtitle: Text(facts.join(' · ')),
      trailing: !scene.visible(b, v.scientific)
          ? null
          : IconButton(
              tooltip: 'Focus body',
              icon: const Icon(Icons.zoom_in),
              onPressed: () => setState(() => v.focus(b)),
            ),
    );
  }

  void _chooseBody() async {
    _hide?.cancel();
    final body = await showModalBottomSheet<Body>(
      context: context,
      backgroundColor: Colors.black,
      builder: (_) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final b in scene.bodies)
              ListTile(
                title: Text(b.name),
                subtitle: Text(
                  !scene.visible(b, v.scientific)
                      ? 'Details only'
                      : b.planet?.evidence.label ??
                            (scene.generated ? 'Hypothetical' : 'Star'),
                ),
                onTap: () => Navigator.pop(context, b),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (body != null) _select(body);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final full = widget.fullscreen;
    final viewport = LayoutBuilder(
      builder: (_, box) {
        final compact = box.maxHeight < 380;
        return Stack(
          fit: StackFit.expand,
          children: [
            _canvas(),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth * .6),
                    child: _badge(),
                  ),
                  if (full && v.controls)
                    Expanded(
                      child: Text(
                        scene.title,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  if (!full || !v.controls) const Spacer(),
                  if (widget.onClose != null && v.controls)
                    IconButton(
                      tooltip: 'Close simulation',
                      onPressed: widget.onClose,
                      icon: const Icon(
                        Icons.close,
                        color: Colors.white70,
                        size: 19,
                      ),
                    ),
                  IconButton(
                    tooltip: full ? 'Exit fullscreen' : 'Fullscreen',
                    onPressed: _expand,
                    icon: Icon(
                      full ? Icons.fullscreen_exit : Icons.fullscreen,
                      size: 22,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: IgnorePointer(
                  ignoring: !v.controls,
                  child: AnimatedOpacity(
                    opacity: v.controls ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: 420,
                        maxHeight: box.maxHeight * .59,
                      ),
                      child: Listener(
                        onPointerDown: (_) => _scheduleHide(),
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Color(0xdd000000),
                                Colors.black,
                              ],
                              stops: [0, .5, 1],
                            ),
                          ),
                          child: SingleChildScrollView(
                            reverse: true,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (v.selected case final b?) _details(b),
                                if (v.scientific && scene.daysPerSecond != null)
                                  Text(
                                    '${(scene.daysPerSecond! * v.speed).toStringAsPrecision(3)} simulated days / second',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.white70,
                                    ),
                                  ),
                                if (v.zone)
                                  const Text(
                                    'Approx. habitable zone',
                                    style: TextStyle(
                                      color: _mint,
                                      fontSize: 12,
                                    ),
                                  ),
                                _controls(),
                                if (!compact) const SizedBox(height: 6),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    return Material(
      color: Colors.black,
      child: full ? viewport : AspectRatio(aspectRatio: 1.06, child: viewport),
    );
  }
}
