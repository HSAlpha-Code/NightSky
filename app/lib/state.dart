import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_client.dart';
import 'models.dart';
import 'photo_utils.dart';
import 'settings.dart';

/// The backend address: what the user saved in Settings, else [defaultServerUrl].
class ServerUrlNotifier extends Notifier<String> {
  @override
  String build() => ref.watch(settingsProvider.select((s) => s.serverUrl)) ?? defaultServerUrl;

  void set(String url) => ref.read(settingsProvider.notifier).setServerUrl(url);
}

final serverUrlProvider = NotifierProvider<ServerUrlNotifier, String>(ServerUrlNotifier.new);

final apiClientProvider = Provider<ApiClient>((ref) => ApiClient(ref.watch(serverUrlProvider)));

final providerCatalogProvider = FutureProvider<ProviderCatalog>(
  (ref) => ref.watch(apiClientProvider).getProviders(),
  retry: (count, error) => count < 2 ? const Duration(seconds: 2) : null,
);

/// The provider key the user picked (null = server default).
class SelectedProviderNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? key) => state = key;
}

final selectedProviderProvider =
    NotifierProvider<SelectedProviderNotifier, String?>(SelectedProviderNotifier.new);

enum Stage { idle, preparing, solving, fetchingImage, done, error }

@immutable
class SessionState {
  const SessionState({
    this.stage = Stage.idle,
    this.photo,
    this.solve,
    this.skyImage,
    this.error,
    this.imageError,
    this.landmarks,
  });

  final Stage stage;
  final PreparedPhoto? photo;
  final SolveResult? solve;
  final SkyImage? skyImage;

  /// Markers for the field (null until loaded; empty if the lookup failed).
  final LandmarkField? landmarks;

  /// Fatal error (solve failed / network); shown full-screen with a retry.
  final ApiException? error;

  /// Sky image failed but the solve succeeded; the original photo is still shown.
  final ApiException? imageError;

  bool get busy => stage == Stage.preparing || stage == Stage.solving || stage == Stage.fetchingImage;

  SessionState copyWith({
    Stage? stage,
    PreparedPhoto? photo,
    SolveResult? solve,
    SkyImage? skyImage,
    ApiException? error,
    ApiException? imageError,
    LandmarkField? landmarks,
    bool clearImage = false,
  }) =>
      SessionState(
        stage: stage ?? this.stage,
        photo: photo ?? this.photo,
        solve: solve ?? this.solve,
        skyImage: clearImage ? null : (skyImage ?? this.skyImage),
        error: error,
        imageError: imageError,
        landmarks: landmarks ?? this.landmarks,
      );
}

/// One capture -> solve -> sky-image run.
class SessionNotifier extends Notifier<SessionState> {
  /// How often to re-ask for markers while Hubble/JWST checks are pending, and how many times.
  static Duration landmarkPollInterval = const Duration(seconds: 6);
  static const landmarkMaxPolls = 6;

  CaptureMetadata? _meta;
  Uint8List? _raw;
  int _run = 0; // ignore results from superseded runs
  CancelToken? _solveCancel;
  CancelToken? _imageCancel;
  CancelToken? _landmarkCancel;
  Timer? _landmarkTimer;

  @override
  SessionState build() {
    ref.onDispose(_cancelCapture);
    return const SessionState();
  }

  ApiClient get _api => ref.read(apiClientProvider);

  Future<void> start(Uint8List rawPhoto, CaptureMetadata meta) async {
    final api = _api;
    _cancelCapture();
    _raw = rawPhoto;
    _meta = meta;
    final run = _run;
    state = const SessionState(stage: Stage.preparing);
    try {
      final photo = await compute(preparePhotoIsolate, rawPhoto);
      if (run != _run) return;
      state = state.copyWith(stage: Stage.solving, photo: photo);
      final cancel = _solveCancel = CancelToken();
      final solve = await api.solve(photo.jpeg, meta.forPhotoSize(photo.width, photo.height),
          cancelToken: cancel);
      if (run != _run) return;
      state = state.copyWith(stage: Stage.fetchingImage, solve: solve);
      unawaited(_loadLandmarks(solve));
      await _fetchImage(run);
    } on ApiException catch (e) {
      if (run == _run) state = state.copyWith(stage: Stage.error, error: e);
    } on FormatException catch (e) {
      if (run == _run) {
        state = state.copyWith(stage: Stage.error, error: ApiException('BAD_PHOTO', e.message));
      }
    }
  }

  /// Re-run after an error, reusing the captured photo and metadata.
  Future<void> retry() async {
    if (state.solve != null && state.photo != null) {
      final run = ++_run;
      state = state.copyWith(stage: Stage.fetchingImage);
      await _fetchImage(run);
    } else if (_raw != null && _meta != null) {
      await start(_raw!, _meta!);
    }
  }

  /// Fetch the sky image again with a different provider.
  Future<void> changeProvider(String key) async {
    ref.read(selectedProviderProvider.notifier).select(key);
    if (state.solve == null || state.photo == null) return;
    final run = ++_run;
    state = state.copyWith(stage: Stage.fetchingImage);
    await _fetchImage(run);
  }

  Future<void> _fetchImage(int run) async {
    final photo = state.photo!;
    final (w, h) = skyImageSize(photo.width, photo.height);
    _imageCancel?.cancel();
    final cancel = _imageCancel = CancelToken();
    try {
      final image = await _api.skyImage(
        pointing: state.solve!,
        providerKey: ref.read(selectedProviderProvider),
        width: w,
        height: h,
        cancelToken: cancel,
      );
      if (run == _run) state = state.copyWith(stage: Stage.done, skyImage: image);
    } on ApiException catch (e) {
      if (run == _run && e.code != 'CANCELLED') {
        state = state.copyWith(stage: Stage.done, imageError: e);
      }
    }
  }

  /// Stop waiting for the survey image. The original photo (or the previous survey image)
  /// stays on screen; "Retry" or the image-source picker can fetch it again.
  void cancelImage() {
    if (state.stage != Stage.fetchingImage) return;
    _run++;
    _imageCancel?.cancel();
    final keepPrevious = state.skyImage != null;
    state = state.copyWith(
      stage: Stage.done,
      imageError: keepPrevious
          ? null
          : const ApiException('CANCELLED', 'Survey image cancelled.'),
    );
  }

  /// Markers for the field. If some Hubble/JWST checks are still running on the server,
  /// ask again a few times so the "has high-res image" style fills in.
  Future<void> _loadLandmarks(SolveResult solve, [int attempt = 0]) async {
    if (_landmarkRunStale(solve)) return;
    final photo = state.photo;
    if (photo == null) return;
    _landmarkCancel?.cancel();
    final cancel = _landmarkCancel = CancelToken();
    try {
      final field = await _api.landmarks(solve,
          aspect: photo.height / photo.width, cancelToken: cancel);
      if (_landmarkRunStale(solve)) return;
      state = state.copyWith(landmarks: field, error: state.error, imageError: state.imageError);
      if (field.pending && attempt < landmarkMaxPolls) {
        _landmarkTimer?.cancel();
        _landmarkTimer =
            Timer(landmarkPollInterval, () => _loadLandmarks(solve, attempt + 1));
      }
    } on ApiException {
      // Markers are optional; keep the result screen working without them.
      if (!_landmarkRunStale(solve) && state.landmarks == null) {
        state = state.copyWith(
            landmarks: const LandmarkField(landmarks: [], pending: false),
            error: state.error,
            imageError: state.imageError);
      }
    }
  }

  /// Image runs bump [_run] (cancel, provider change), so markers check the pointing instead.
  bool _landmarkRunStale(SolveResult solve) => !ref.mounted || !identical(state.solve, solve);

  void _cancelCapture() {
    _run++;
    _solveCancel?.cancel();
    _solveCancel = null;
    _imageCancel?.cancel();
    _landmarkCancel?.cancel();
    _landmarkTimer?.cancel();
    _raw = null;
    _meta = null;
  }

  void reset() {
    _cancelCapture();
    state = const SessionState();
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, SessionState>(SessionNotifier.new);
