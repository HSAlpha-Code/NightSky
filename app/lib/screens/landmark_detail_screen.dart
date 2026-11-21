import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../curated.dart';
import '../models.dart';
import '../state.dart';
import '../widgets/curated_viewer.dart';
import '../widgets/survey_credit.dart';

/// Session cache of already-fetched detail images so resolving an `'auto'` probe into its
/// concrete view (`'jwst'`, `'hst'`, or `'survey'`) never re-downloads the image.
class ResolvedDetailCacheNotifier extends Notifier<Map<(String, DetailView), LandmarkDetail>> {
  @override
  Map<(String, DetailView), LandmarkDetail> build() {
    ref.watch(serverUrlProvider);
    return const {};
  }

  void put(String landmarkId, DetailView view, LandmarkDetail detail) {
    final updated = {...state}..remove((landmarkId, view));
    updated[(landmarkId, view)] = detail;
    // Keep a small hot cache; the bounded disk cache handles older images.
    while (updated.length > 12) {
      updated.remove(updated.keys.first);
    }
    state = updated;
  }
}

final resolvedDetailCacheProvider =
    NotifierProvider<ResolvedDetailCacheNotifier, Map<(String, DetailView), LandmarkDetail>>(
        ResolvedDetailCacheNotifier.new);

/// Verified available views per landmark id (subset of `'jwst'`, `'hst'`, `'survey'`).
class LandmarkAvailabilityNotifier extends Notifier<Map<String, Set<String>>> {
  @override
  Map<String, Set<String>> build() {
    ref.watch(serverUrlProvider);
    return const {};
  }

  void record(String landmarkId, Set<String> views) {
    state = {...state, landmarkId: Set.unmodifiable(views)};
  }

  void removeView(String landmarkId, String view) {
    final current = state[landmarkId];
    if (current == null || !current.contains(view)) return;
    final updated = {...current}..remove(view);
    if (updated.isEmpty) updated.add('survey');
    state = {...state, landmarkId: Set.unmodifiable(updated)};
  }
}

final landmarkAvailabilityProvider =
    NotifierProvider<LandmarkAvailabilityNotifier, Map<String, Set<String>>>(
        LandmarkAvailabilityNotifier.new);

/// Second-level view: one landmark seen from verified available points of view (Webb, Hubble,
/// detail-capable sky survey), plus basic facts and credit.
final landmarkDetailProvider = FutureProvider.autoDispose
    .family<LandmarkDetail, (String, DetailView)>((ref, args) async {
  final api = ref.watch(apiClientProvider);
  final cached = ref.read(resolvedDetailCacheProvider)[args];
  if (cached != null) return cached;

  final (id, view) = args;
  final cancel = CancelToken();
  ref.onDispose(cancel.cancel); // switching view or leaving stops the download
  return api.landmarkDetail(id, providerKey: view.providerKey, view: view.view, cancelToken: cancel);
}, retry: (count, error) => null);

/// Surveys with enough angular resolution for sub-degree star / DSO close-ups.
List<SkyProviderInfo> detailSurveyProviders(ProviderCatalog? catalog,
        {String? landmarkId, Set<String> missing = const {}}) => [
      for (final p in catalog?.providers ?? const <SkyProviderInfo>[])
        if (p.supportsDetail &&
            !missing.contains(p.key) &&
            !(catalog?.uncoveredStars[p.key]?.contains(landmarkId) ?? false)) p,
    ];

String effectiveDetailSurveyKey(ProviderCatalog? catalog, String? requestedKey,
    {List<SkyProviderInfo>? available}) {
  final surveys = available ?? detailSurveyProviders(catalog);
  if (surveys.isEmpty) return requestedKey == 'unwise' ? 'unwise' : 'desi_dr10';
  if (surveys.any((p) => p.key == requestedKey)) return requestedKey!;
  return surveys.where((p) => p.key == catalog?.defaultKey).firstOrNull?.key ?? surveys.first.key;
}

String _surveyLabel(String key) => key == 'unwise' ? 'unWISE' : 'DESI Legacy DR10';

DetailView _photoView(Landmark lm) =>
    DetailView('curated', null, lm.isStar ? 'Telescope photo' : curatedSourceLabel);

DetailView _concreteViewForSource(
  String source,
  String surveyKey,
  List<SkyProviderInfo> surveys,
) {
  return switch (source) {
    'jwst' => DetailView('jwst', surveyKey, 'Webb'),
    'hst' => DetailView('hst', surveyKey, 'Hubble'),
    _ => DetailView(
        'survey',
        surveyKey,
        surveys.where((p) => p.key == surveyKey).map((p) => p.name).firstOrNull ?? _surveyLabel(surveyKey),
      ),
  };
}

/// Views offered for a landmark: only verified available sources are included so the user
/// never taps dead options or receives a silent fallback image from another telescope.
List<DetailView> detailViews(
  Landmark lm,
  ProviderCatalog? catalog,
  String surveyKey, {
  bool hasCurated = false,
  Set<String>? availableViews,
  Set<String> missing = const {},
}) {
  final surveys = detailSurveyProviders(catalog, landmarkId: lm.id, missing: missing);
  final surveyChips = surveys.isNotEmpty
      ? [for (final p in surveys) DetailView('survey', p.key, p.name)]
      : [DetailView('survey', surveyKey, _surveyLabel(surveyKey))];

  final known = (lm.isStar || lm.hasHires == false) ? const {'survey'} : availableViews;

  return [
    if (hasCurated) _photoView(lm),
    if (known == null)
      DetailView('auto', surveyKey, 'Finding best view…')
    else ...[
      if (known.contains('jwst')) DetailView('jwst', surveyKey, 'Webb'),
      if (known.contains('hst')) DetailView('hst', surveyKey, 'Hubble'),
    ],
    ...surveyChips,
  ];
}

/// The view the user explicitly picked last, and the last non-curated source before it.
class DetailPreference {
  const DetailPreference({this.view, this.source});

  final DetailView? view;
  final DetailView? source;
}

class DetailPreferenceNotifier extends Notifier<DetailPreference> {
  @override
  DetailPreference build() => const DetailPreference();

  void choose(DetailView v) =>
      state = DetailPreference(view: v, source: v.view == 'curated' ? state.source : v);
}

final detailPreferenceProvider =
    NotifierProvider<DetailPreferenceNotifier, DetailPreference>(DetailPreferenceNotifier.new);

class LandmarkDetailScreen extends ConsumerStatefulWidget {
  const LandmarkDetailScreen({super.key, required this.landmark, this.providerKey});

  final Landmark landmark;

  /// Survey the user picked on the result screen (normalised if wide-field-only).
  final String? providerKey;

  @override
  ConsumerState<LandmarkDetailScreen> createState() => _LandmarkDetailScreenState();
}

class _LandmarkDetailScreenState extends ConsumerState<LandmarkDetailScreen> {
  DetailView? _selected;
  bool _explicitSelection = false;
  final _missingSurveys = <String>{};

  /// Credit, captions and facts are shown by default; the user can hide them.
  bool _showInfo = true;

  void _toggleInfo() => setState(() => _showInfo = !_showInfo);

  void _select(DetailView v) {
    setState(() {
      _explicitSelection = true;
      _selected = v;
    });
    ref.read(detailPreferenceProvider.notifier).choose(v);
  }

  DetailView _resolveActiveView({
    required Landmark lm,
    required String surveyKey,
    required List<SkyProviderInfo> surveys,
    required bool hasCurated,
    required Set<String>? knownAvail,
  }) {
    final pref = ref.read(detailPreferenceProvider);
    final desired = _selected ?? pref.view;

    if (hasCurated && ((!_explicitSelection && lm.isStar) || desired?.view == 'curated')) {
      return _photoView(lm);
    }

    // If desired was 'curated' on an object without curated highlights, consider the last
    // non-curated preference instead.
    final candidate = desired?.view == 'curated' ? pref.source : desired;

    if (knownAvail != null) {
      if (candidate != null && candidate.view != 'auto') {
        if (candidate.view == 'survey') {
          final key = effectiveDetailSurveyKey(
            ref.read(providerCatalogProvider).value,
            candidate.providerKey ?? surveyKey, available: surveys,
          );
          return _concreteViewForSource('survey', key, surveys);
        }
        if (knownAvail.contains(candidate.view)) {
          return _concreteViewForSource(candidate.view, surveyKey, surveys);
        }
      }
      // Fall back to the highest-priority verified view for this landmark.
      if (knownAvail.contains('jwst')) {
        return _concreteViewForSource('jwst', surveyKey, surveys);
      }
      if (knownAvail.contains('hst')) {
        return _concreteViewForSource('hst', surveyKey, surveys);
      }
      return _concreteViewForSource('survey', surveyKey, surveys);
    }

    // Availability not probed yet (DSO with hasHires == true or null):
    // Honour an explicit survey choice immediately; otherwise probe via 'auto' first so we
    // never request an unavailable telescope blindly.
    if (candidate?.view == 'survey') {
      final key = effectiveDetailSurveyKey(
        ref.read(providerCatalogProvider).value,
        candidate!.providerKey ?? surveyKey, available: surveys,
      );
      return _concreteViewForSource('survey', key, surveys);
    }
    return DetailView('auto', surveyKey, 'Finding best view…');
  }

  @override
  Widget build(BuildContext context) {
    final lm = widget.landmark;
    final hasCurated = ref.watch(curatedIndexProvider.select((i) => i?.has(lm.id) ?? false));
    final catalog = ref.watch(providerCatalogProvider).value;
    final surveys = detailSurveyProviders(catalog, landmarkId: lm.id, missing: _missingSurveys);
    final surveyKey = effectiveDetailSurveyKey(catalog,
        _missingSurveys.contains('desi_dr10') ? 'unwise' : widget.providerKey, available: surveys);

    final probedAvail = ref.watch(landmarkAvailabilityProvider.select((m) => m[lm.id]));
    final knownAvail =
        (lm.isStar || lm.hasHires == false) ? const <String>{'survey'} : probedAvail;

    final view = _resolveActiveView(
      lm: lm,
      surveyKey: surveyKey,
      surveys: surveys,
      hasCurated: hasCurated,
      knownAvail: knownAvail,
    );
    final curated = view.view == 'curated';
    final views = detailViews(
      lm,
      catalog,
      surveyKey,
      hasCurated: hasCurated,
      availableViews: knownAvail,
      missing: _missingSurveys,
    );
    final args = (lm.id, view);

    if (!curated) {
      ref.listen<AsyncValue<LandmarkDetail>>(landmarkDetailProvider(args), (prev, next) {
        next.whenOrNull(
          data: (d) {
            final avail = d.availableViews != null
                ? d.availableViews!.toSet()
                : <String>{
                    if (d.imageSource == 'jwst') 'jwst',
                    if (d.imageSource == 'hst') 'hst',
                    'survey',
                  };
            final concrete = _concreteViewForSource(d.imageSource, d.surveyKey ?? view.providerKey ?? surveyKey, surveys);
            ref.read(resolvedDetailCacheProvider.notifier).put(lm.id, concrete, d);
            if (knownAvail == null || d.availableViews != null) {
              ref.read(landmarkAvailabilityProvider.notifier).record(lm.id, avail);
            }
            if (view.view == 'auto' && mounted) {
              final prefSource = ref.read(detailPreferenceProvider).source;
              final target = (prefSource != null &&
                      prefSource.view != 'auto' &&
                      avail.contains(prefSource.view))
                  ? _concreteViewForSource(prefSource.view, surveyKey, surveys)
                  : concrete;
              setState(() => _selected = target);
            }
          },
          error: (e, _) {
            if (e is ApiException && e.code == 'NO_COVERAGE' &&
                view.providerKey == 'desi_dr10' && view.view == 'survey' && mounted) {
              setState(() {
                _missingSurveys.add('desi_dr10');
                _selected = const DetailView('survey', 'unwise', 'unWISE');
              });
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('No DR10 image covers this target. Showing unWISE.')),
              );
            } else if (e is ApiException &&
                e.code == 'NO_COVERAGE' &&
                (view.view == 'jwst' || view.view == 'hst')) {
              ref.read(landmarkAvailabilityProvider.notifier).removeView(lm.id, view.view);
              if (mounted) {
                setState(() => _selected = null);
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(SnackBar(content: Text(e.message)));
              }
            }
          },
        );
      });
    }

    // Curated images need none of the mosaic work.
    final detail = curated ? null : ref.watch(landmarkDetailProvider(args));
    final credit = detail?.value != null && !detail!.isLoading ? detail.value : null;
    final screenH = MediaQuery.sizeOf(context).height;
    final shortLandscape = screenH < 480;

    Widget buildDetailStage(AsyncValue<LandmarkDetail> dVal) {
      final content = dVal.when(
        skipLoadingOnReload: false,
        data: (d) => InteractiveViewer(
          key: ValueKey(view),
          maxScale: 8,
          child: Image.memory(d.image, fit: BoxFit.contain, gaplessPlayback: true),
        ),
        loading: () => _Loading(view: view),
        error: (e, _) => _Error(
          message: e is ApiException ? e.message : 'Could not load the image.',
          onRetry: () => ref.invalidate(landmarkDetailProvider(args)),
        ),
      );
      if (shortLandscape) {
        return ColoredBox(
          color: Colors.black,
          child: SizedBox(
            height: math.max(190.0, screenH * 0.62),
            child: content,
          ),
        );
      }
      return AspectRatio(aspectRatio: 1, child: content);
    }

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: shortLandscape ? 46 : kToolbarHeight,
        backgroundColor: Colors.black,
        title: Text(lm.name),
        actions: [
          IconButton(
            tooltip: _showInfo ? 'Hide details' : 'Show details',
            isSelected: _showInfo,
            icon: const Icon(Icons.info_outline),
            selectedIcon: const Icon(Icons.info),
            onPressed: _toggleInfo,
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(children: [
          _ViewPicker(views: views, selected: view, onSelected: _select),
          if (curated)
            _CuratedPanel(landmark: lm, showInfo: _showInfo)
          else if (detail != null)
            buildDetailStage(detail),
          if (credit != null) _ImageCredit(detail: credit),
          // Additional facts can be hidden; source credits remain associated with the image.
          _DetailsToggle(expanded: _showInfo, onPressed: _toggleInfo),
          AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _showInfo
                ? Column(
                    key: const Key('landmark-details'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      LandmarkFacts(landmark: lm),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ]),
      ),
    );
  }
}

/// "Show details" / "Hide details" pill under the image.
class _DetailsToggle extends StatelessWidget {
  const _DetailsToggle({required this.expanded, required this.onPressed});

  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Center(
        child: FilledButton.tonalIcon(
          key: const Key('details-toggle'),
          onPressed: onPressed,
          icon: AnimatedRotation(
            turns: expanded ? 0.5 : 0,
            duration: const Duration(milliseconds: 250),
            child: const Icon(Icons.expand_more),
          ),
          label: Text(expanded ? 'Hide details' : 'Show details'),
        ),
      ),
    );
  }
}

/// The "Curated Cosmic Highlights" source: details are fetched when this opens.
class _CuratedPanel extends ConsumerStatefulWidget {
  const _CuratedPanel({required this.landmark, required this.showInfo});

  final Landmark landmark;

  /// Show the caption, credit and source of the current image.
  final bool showInfo;

  @override
  ConsumerState<_CuratedPanel> createState() => _CuratedPanelState();
}

class _CuratedPanelState extends ConsumerState<_CuratedPanel> {
  @override
  void initState() {
    super.initState();
    // A different body starts on its first image (providers can't change during build).
    Future.microtask(() {
      if (!mounted) return;
      final id = widget.landmark.id;
      if (ref.read(curatedPageProvider).bodyId != id) {
        ref.read(curatedPageProvider.notifier).set(id, 0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.landmark.id;
    final body = ref.watch(curatedBodyProvider(id));
    return body.when(
      loading: () => const AspectRatio(
          aspectRatio: 4 / 3, child: Center(child: CircularProgressIndicator())),
      error: (e, _) => AspectRatio(
        aspectRatio: 4 / 3,
        child: _Error(
          message: e is ApiException ? e.message : 'Could not load the highlights.',
          onRetry: () => ref.invalidate(curatedBodyProvider(id)),
        ),
      ),
      data: (b) => CuratedViewer(
        key: ValueKey(b.bodyId),
        highlights: b.highlights,
        showAttribution: widget.showInfo,
        initialPage: ref.read(curatedPageProvider.notifier).pageFor(id),
        onPageChanged: (p) => ref.read(curatedPageProvider.notifier).set(id, p),
      ),
    );
  }
}

class _ViewPicker extends StatelessWidget {
  const _ViewPicker({required this.views, required this.selected, required this.onSelected});

  final List<DetailView> views;
  final DetailView selected;
  final ValueChanged<DetailView> onSelected;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          for (final v in views)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: ValueKey('view-${v.view}-${v.providerKey}'),
                avatar: Icon(
                  switch (v.view) {
                    'jwst' || 'hst' => Icons.auto_awesome,
                    'auto' => Icons.hourglass_top_rounded,
                    'curated' => Icons.auto_awesome_motion,
                    _ => Icons.public,
                  },
                  size: 16,
                ),
                label: Text(v.label),
                selected: v == selected,
                onSelected: (_) => onSelected(v),
              ),
            ),
        ],
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({required this.view});

  final DetailView view;

  @override
  Widget build(BuildContext context) {
    final text = switch (view.view) {
      'jwst' => 'Stitching Webb images…\nThe first time can take up to a minute.',
      'hst' => 'Stitching Hubble images…\nThe first time can take up to a minute.',
      'auto' => 'Checking available telescope images…\nThe first time can take up to a minute.',
      _ => 'Loading ${view.label}…',
    };
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 16),
        Text(text, textAlign: TextAlign.center),
      ]),
    );
  }
}

class _Error extends StatelessWidget {
  const _Error({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.image_not_supported_outlined, size: 48),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
        ]),
      ),
    );
  }
}

class _ImageCredit extends StatelessWidget {
  const _ImageCredit({required this.detail});

  final LandmarkDetail detail;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(detail.fromSpaceTelescope ? Icons.auto_awesome : Icons.public,
              size: 16, color: detail.fromSpaceTelescope ? Colors.amber : null),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              switch (detail.imageSource) {
                'jwst' => 'James Webb Space Telescope mosaic',
                'hst' => 'Hubble Space Telescope mosaic',
                _ => 'Survey close-up',
              },
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        ],),
        if (detail.caption.isNotEmpty) Text(detail.caption, style: small),
        SurveyCredit(detail.credit),
      ]),
    );
  }
}

/// Name, type, magnitude, distance, catalogue names.
class LandmarkFacts extends StatelessWidget {
  const LandmarkFacts({super.key, required this.landmark});

  final Landmark landmark;

  @override
  Widget build(BuildContext context) {
    final lm = landmark;
    final rows = <(String, String)>[
      ('Type', lm.typeLabel),
      if (lm.magnitude != null) ('Brightness', 'magnitude ${lm.magnitude!.toStringAsFixed(1)}'),
      if (lm.distanceLy != null) ('Distance', formatDistance(lm.distanceLy!)),
      if (lm.sizeArcmin != null && !lm.isStar)
        ('Apparent size', '${lm.sizeArcmin!.toStringAsFixed(lm.sizeArcmin! < 10 ? 1 : 0)}′'),
      if (lm.constellation.isNotEmpty) ('Constellation', lm.constellation),
      if (lm.aliases.isNotEmpty) ('Also known as', lm.aliases.join(', ')),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(children: [
        for (final (label, value) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 120,
                child: Text(label, style: Theme.of(context).textTheme.bodySmall),
              ),
              Expanded(child: Text(value)),
            ]),
          ),
        const SizedBox(height: 8),
        Text('Object data: OpenNGC (CC BY-SA 4.0) and IAU Catalog of Star Names.',
            style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}

String formatDistance(double ly) {
  if (ly >= 1e6) return '${(ly / 1e6).toStringAsFixed(ly >= 1e7 ? 0 : 1)} million light-years';
  if (ly >= 1e4) return '${(ly / 1000).round()} thousand light-years';
  return '${ly.round()} light-years';
}
