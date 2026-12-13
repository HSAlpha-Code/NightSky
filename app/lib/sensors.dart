import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import 'sky_math.dart';

/// Which sensors produce the orientation.
enum SensorMode {
  /// Accelerometer + magnetometer only (no gyroscope). "Up" comes straight from gravity,
  /// so above/below the horizon is never flipped. Default.
  compass,

  /// Android's rotation vector: gyroscope fused with accelerometer and magnetometer.
  /// Smoother, but on some phones the fusion can flip or drift.
  gyro,
}

/// Turns raw sensor readings into a smoothed device -> world orientation and keeps a short
/// rolling buffer for averaging and the steadiness check. No platform code, so it is unit
/// tested with synthetic readings.
///
/// Frame: world X = East, Y = magnetic North, Z = Up; device axes as on Android (the
/// rear camera looks along device -Z). Matches the backend.
class OrientationEngine {
  OrientationEngine({this.mode = SensorMode.compass, this.alpha = 0.2});

  static const window = Duration(milliseconds: 600);

  SensorMode mode;

  /// Low-pass factor per reading (1 = no smoothing). See SensorSmoothing.
  double alpha;

  List<double>? _gravity;
  List<double>? _magnetic;
  List<double>? _smoothed;
  final _samples = <(Duration, List<double>)>[];

  bool get hasData => _samples.isNotEmpty;

  /// Latest smoothed orientation [x, y, z, w], or null before the first reading.
  List<double>? get current => _smoothed;

  void reset() {
    _gravity = _magnetic = _smoothed = null;
    _samples.clear();
  }

  void addAccelerometer(List<double> v, Duration t) {
    _gravity = lowPass(_gravity, v, alpha);
    _update(t);
  }

  void addMagnetometer(List<double> v, Duration t) {
    _magnetic = lowPass(_magnetic, v, alpha);
    _update(t);
  }

  void addRotationVector(List<double> v, Duration t) {
    _push(smoothQuaternion(_smoothed, quaternionFromRotationVector(v), alpha), t);
  }

  void _update(Duration t) {
    final g = _gravity, m = _magnetic;
    if (g == null || m == null) return;
    final r = rotationFromGravityAndMagnetic(g, m);
    if (r == null) return;
    // The vectors are already low-passed, so the orientation itself is not filtered again.
    _push(matrixToQuaternion(r), t);
  }

  void _push(List<double> q, Duration t) {
    _smoothed = q;
    _samples.add((t, q));
    _samples.removeWhere((s) => t - s.$1 > window * 2);
  }

  /// Samples from the last [window] before [now] (default: the newest sample).
  List<List<double>> recent([Duration? now]) {
    if (_samples.isEmpty) return const [];
    final cutoff = (now ?? _samples.last.$1) - window;
    return [for (final s in _samples) if (s.$1 > cutoff) s.$2];
  }

  /// Averaged orientation over the last [window], or null if there is no data.
  List<double>? averaged([Duration? now]) {
    final r = recent(now);
    return r.isEmpty ? null : averageQuaternion(r);
  }

  /// How much the phone moved during the last [window], degrees.
  double shake([Duration? now]) => maxSpreadDeg(recent(now));
}

/// Which motion sensors the phone has.
@immutable
class SensorAvailability {
  const SensorAvailability({
    this.accelerometer = false,
    this.magnetometer = false,
    this.gyroscope = false,
    this.rotationVector = false,
  });

  final bool accelerometer;
  final bool magnetometer;
  final bool gyroscope;
  final bool rotationVector;

  bool supports(SensorMode mode) => switch (mode) {
        SensorMode.compass => accelerometer && magnetometer,
        SensorMode.gyro => rotationVector && gyroscope,
      };

  static const _channel = MethodChannel('night_sky/sensors');

  static Future<SensorAvailability> query() async {
    try {
      final r = await _channel.invokeMapMethod<String, bool>('available') ?? const {};
      return SensorAvailability(
        accelerometer: r['accelerometer'] ?? false,
        magnetometer: r['magnetometer'] ?? false,
        gyroscope: r['gyroscope'] ?? false,
        rotationVector: r['rotationVector'] ?? false,
      );
    } on MissingPluginException {
      return const SensorAvailability();
    } on PlatformException {
      return const SensorAvailability();
    }
  }
}

/// Connects [OrientationEngine] to the phone's sensors (MainActivity.kt, `night_sky/sensor_events`).
class OrientationTracker {
  OrientationTracker({SensorMode mode = SensorMode.compass, double alpha = 0.2})
      : engine = OrientationEngine(mode: mode, alpha: alpha);

  // Camera and Sky View can both be mounted during navigation. Each mode has
  // one broadcast stream, so leaving a route only removes its own listener.
  static final _streams = {
    SensorMode.compass: const EventChannel('night_sky/sensor_events')
        .receiveBroadcastStream({'mode': 'compass'}),
    SensorMode.gyro: const EventChannel('night_sky/gyro_events')
        .receiveBroadcastStream({'mode': 'gyro'}),
  };

  final OrientationEngine engine;
  StreamSubscription<dynamic>? _sub;
  Object? lastError;

  /// Latest Android SensorManager accuracy (0 = unreliable, 1 = low, 2 = medium, 3 = high),
  /// or null before any reading arrives.
  int? magnetometerAccuracy;
  int? rotationAccuracy;

  /// Latest Android Display rotation in degrees (0 = natural portrait, 90 = landscape left,
  /// 180 = upside down, 270 = landscape right), or null when unavailable.
  int? displayRotationDeg;

  SensorMode get mode => engine.mode;
  bool get hasData => engine.hasData;

  /// True when the active heading sensor reports unreliable or low calibration accuracy.
  bool get needsCalibration {
    final acc = mode == SensorMode.gyro ? rotationAccuracy : magnetometerAccuracy;
    return acc != null && acc <= 1;
  }

  /// Start (or restart, e.g. after the sensor mode changed in Settings).
  void start({SensorMode? mode, double? alpha}) {
    if (alpha != null) engine.alpha = alpha;
    if (mode != null && mode != engine.mode) {
      engine.mode = mode;
      stop();
    }
    if (_sub != null) return;
    lastError = null;
    magnetometerAccuracy = null;
    rotationAccuracy = null;
    engine.reset();
    _sub = _streams[engine.mode]!.listen(_onEvent,
        onError: (Object err) => lastError = err);
  }

  @visibleForTesting
  void handleEventForTest(List<num> event) => _onEvent(event);

  void _onEvent(dynamic event) {
    final d = [for (final v in event as List<dynamic>) (v as num).toDouble()];
    if (d.length > 7 && d[7].isFinite) {
      displayRotationDeg = ((d[7].round() % 360) + 360) % 360;
    }
    if (d[0].round() == 4) {
      if (d[1].isFinite) {
        displayRotationDeg = ((d[1].round() % 360) + 360) % 360;
      }
      return;
    }
    final t = Duration(microseconds: d[6] ~/ 1000);
    final acc = d[5].isFinite ? d[5].round() : null;
    switch (d[0].round()) {
      case 0:
        engine.addAccelerometer(d.sublist(1, 4), t);
      case 1:
        if (acc != null && acc >= 0) magnetometerAccuracy = acc;
        engine.addMagnetometer(d.sublist(1, 4), t);
      case 2:
        if (acc != null && acc >= 0) rotationAccuracy = acc;
        engine.addRotationVector(d.sublist(1, 5), t);
      case 3:
        final level = d[2].round();
        if (d[1].round() == 1) magnetometerAccuracy = level;
        if (d[1].round() == 2) rotationAccuracy = level;
    }
  }

  /// Averaged orientation over the last 0.6 s, or null if there is no recent data.
  List<double>? averaged() => engine.averaged();

  /// How much the phone moved during the last 0.6 s, degrees.
  double shake() => engine.shake();

  void stop() {
    _sub?.cancel().catchError((_) {});
    _sub = null;
    displayRotationDeg = null;
    engine.reset();
  }
}

enum LocationStatus { granted, denied, deniedForever, serviceDisabled }

class LocationService {
  Position? _last;

  Future<LocationStatus> ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) return LocationStatus.serviceDisabled;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    return switch (perm) {
      LocationPermission.deniedForever => LocationStatus.deniedForever,
      LocationPermission.denied || LocationPermission.unableToDetermine => LocationStatus.denied,
      _ => LocationStatus.granted,
    };
  }

  /// Start fetching a fix in the background so it's ready when the shutter is pressed.
  Future<void> warmUp() async {
    try {
      _last = await Geolocator.getLastKnownPosition() ?? _last;
      _last = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 20)),
      );
    } catch (_) {
      // Keep whatever we had; position is optional.
    }
  }

  /// Best available position: a fresh fix if quick, else the last known one.
  Future<Position?> current() async {
    try {
      final fresh = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 4)),
      );
      return _last = fresh;
    } on PermissionDeniedException {
      // Permission may have been revoked after warm-up. Never reuse that fix.
      _last = null;
      return null;
    } catch (_) {
      try {
        return _last ?? await Geolocator.getLastKnownPosition();
      } on Exception {
        // The fallback also needs the location plugin and permission.
        return null;
      }
    }
  }
}

/// Horizontal FOV of portrait and landscape photos from the camera's optics (Android camera2).
class CameraOptics {
  static const _channel = MethodChannel('night_sky/camera');

  static Future<({double portraitDeg, double landscapeDeg})?> fieldOfViewDeg(
    CameraDescription camera,
  ) async {
    try {
      final r = await _channel
          .invokeMapMethod<String, double>('getCameraOptics', {'cameraId': camera.name});
      if (r == null) return null;
      final focal = r['focalLength']!;
      final sw = r['sensorWidth']!;
      final sh = r['sensorHeight']!;
      return (
        portraitDeg: fovFromOptics(
          focalLengthMm: focal,
          sensorWidthMm: sw,
          sensorHeightMm: sh,
          portrait: true,
        ),
        landscapeDeg: fovFromOptics(
          focalLengthMm: focal,
          sensorWidthMm: sw,
          sensorHeightMm: sh,
          portrait: false,
        ),
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<double?> portraitFovDeg(CameraDescription camera) async =>
      (await fieldOfViewDeg(camera))?.portraitDeg;
}
