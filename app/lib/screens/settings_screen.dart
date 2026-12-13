import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api_client.dart';
import '../models.dart';
import '../reports.dart';
import '../sensors.dart';
import '../settings.dart';
import '../sky_view/panorama_downloads.dart';
import '../state.dart';
import '../widgets/feedback_invitation.dart';
import 'legal_screen.dart';
import 'report_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final _controller = TextEditingController(text: ref.read(serverUrlProvider));
  String? _status;
  bool _testing = false;
  SensorAvailability? _sensors;

  @override
  void initState() {
    super.initState();
    SensorAvailability.query().then((s) {
      if (mounted) setState(() => _sensors = s);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _saveAndTest() async {
    if (_testing) return;
    final url = _controller.text.trim();
    final problem = validateServerUrl(url);
    if (problem != null) {
      setState(() => _status = problem);
      return;
    }
    setState(() {
      _testing = true;
      _status = null;
    });
    try {
      final catalog = await ApiClient(url).getProviders();
      if (!mounted || _controller.text.trim() != url) return;
      ref.read(serverUrlProvider.notifier).set(url);
      ref.invalidate(providerCatalogProvider);
      ref.read(selectedProviderProvider.notifier).select(null);
      setState(() => _status = 'Connected: ${catalog.providers.length} image sources available.');
    } on ApiException catch (e) {
      if (mounted && _controller.text.trim() == url) setState(() => _status = e.message);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final gyroAvailable = _sensors?.supports(SensorMode.gyro);
    final list = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const FeedbackInvitation(),
        const _SectionHeader('Sensors'),
        SwitchListTile(
          key: const Key('setting-gyro'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Enable gyroscope'),
          subtitle: Text(gyroAvailable == false
              ? 'This phone has no gyroscope.'
              : 'Off: accelerometer + compass only (most reliable; never flips above/below '
                  'the horizon). On: gyroscope-fused sensor, smoother but can flip or drift '
                  'on some phones.'),
          value: s.useGyroscope && gyroAvailable != false,
          onChanged: gyroAvailable == false
              ? null
              : (v) => notifier.update((s) => s.copyWith(useGyroscope: v)),
        ),
        _ChoiceSetting<SensorSmoothing>(
          title: 'Smooth sensor movement',
          values: SensorSmoothing.values,
          selected: s.smoothing,
          label: (v) => v.label,
          description: s.smoothing.description,
          onSelected: (v) => notifier.update((s) => s.copyWith(smoothing: v)),
        ),
        _ChoiceSetting<Steadiness>(
          title: 'Steadiness',
          values: Steadiness.values,
          selected: s.steadiness,
          label: (v) => v.label,
          description: 'Counts as steady when the phone moves less than '
              '${s.steadiness.maxShakeDeg}° in 0.6 s.',
          onSelected: (v) => notifier.update((s) => s.copyWith(steadiness: v)),
        ),
        SwitchListTile(
          key: const Key('setting-auto-capture'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Auto-capture when steady'),
          subtitle: const Text('Takes the photo after holding steady for 2 seconds.'),
          value: s.autoCapture,
          onChanged: (v) => notifier.update((s) => s.copyWith(autoCapture: v)),
        ),
        SwitchListTile(
          key: const Key('setting-readout'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Show altitude and heading'),
          subtitle: const Text('Where the camera points, shown over the camera view.'),
          value: s.showPointingReadout,
          onChanged: (v) => notifier.update((s) => s.copyWith(showPointingReadout: v)),
        ),
        const SizedBox(height: 8),
        const _SectionHeader('Sky View'),
        _ChoiceSetting<SkyQuality>(
          title: 'Sky View quality',
          values: SkyQuality.values,
          selected: s.skyQuality,
          label: (v) => v.label,
          description: s.skyQuality.description,
          onSelected: (v) => notifier.update((s) => s.copyWith(skyQuality: v)),
        ),
        SwitchListTile(
          key: const Key('setting-horizon-shading'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Horizon & ground shading'),
          subtitle: const Text(
            'Dims the sky below the horizon and adds twilight glow above it. '
            'Turn off for uniform sky brightness.',
          ),
          value: s.horizonShading,
          onChanged: (v) => notifier.update((s) => s.copyWith(horizonShading: v)),
        ),
        SwitchListTile(
          key: const Key('setting-night-vision'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Red night-vision mode'),
          subtitle: const Text('Tints Sky View deep red to protect dark-adapted eyes.'),
          value: s.nightVision,
          onChanged: (v) => notifier.update((s) => s.copyWith(nightVision: v)),
        ),
        const SizedBox(height: 8),
        const PanoramaDownloads(),
        const SizedBox(height: 8),
        const _SectionHeader('Display'),
        _ChoiceSetting<ScreenOrientationMode>(
          title: 'Screen orientation',
          values: ScreenOrientationMode.values,
          selected: s.orientationMode,
          label: (v) => v.label,
          description: s.orientationMode.description,
          onSelected: (v) => notifier.update((s) => s.copyWith(orientationMode: v)),
        ),
        _ChoiceSetting<FontSize>(
          title: 'Font size',
          values: FontSize.values,
          selected: s.fontSize,
          label: (v) => v.label,
          onSelected: (v) => notifier.update((s) => s.copyWith(fontSize: v)),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: s == s.resetPreferences() ? null : notifier.reset,
            icon: const Icon(Icons.restore),
            label: const Text('Reset to defaults'),
          ),
        ),
        const SizedBox(height: 8),
        const _SectionHeader('Help & feedback'),
        ListTile(
          leading: const Icon(Icons.chat_bubble_outline),
          title: const Text('Send feedback'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ReportScreen.open(context, ReportKind.feedback),
        ),
        ListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: const Text('Report a bug'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ReportScreen.open(context, ReportKind.bug),
        ),
        const SizedBox(height: 8),
        const _SectionHeader('Server'),
        const SizedBox(height: 8),
        TextField(
          controller: _controller,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Server address',
            helperText: 'Default: $defaultServerUrl · Emulator: $legacyDefaultServerUrl',
            helperMaxLines: 6,
            border: OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_status != null) setState(() => _status = null);
          },
          onSubmitted: (_) => _saveAndTest(),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _testing ? null : _saveAndTest,
          icon: _testing
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.wifi_tethering),
          label: const Text('Save and test connection'),
        ),
        if (_status != null) ...[
          const SizedBox(height: 16),
          Text(_status!),
        ],
        const SizedBox(height: 16),
        const _SectionHeader('Privacy & licences'),
        ListTile(
          title: const Text('Privacy policy'),
          leading: const Icon(Icons.privacy_tip_outlined),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const LegalScreen(title: 'Privacy policy', asset: 'assets/legal/privacy.txt'),
            ),
          ),
        ),
        ListTile(
          title: const Text('Image & data credits'),
          leading: const Icon(Icons.photo_library_outlined),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const LegalScreen(
                title: 'Image & data credits',
                asset: 'assets/legal/credits.txt',
              ),
            ),
          ),
        ),
        ListTile(
          title: const Text('Terms of use'),
          leading: const Icon(Icons.article_outlined),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const LegalScreen(title: 'Terms of use', asset: 'assets/legal/terms.txt'),
            ),
          ),
        ),
        ListTile(
          title: const Text('Open-source licences'),
          leading: const Icon(Icons.description_outlined),
          onTap: () => showLicensePage(context: context, applicationName: 'NightSky'),
        ),
        ListTile(
          title: const Text('Revoke photo upload consent'),
          subtitle: const Text('Ask again before the next capture.'),
          leading: const Icon(Icons.cloud_off_outlined),
          onTap: () {
            notifier.setPhotoUploadConsent(null);
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('Photo upload consent revoked.')));
          },
        ),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: list),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Text(text,
          style: Theme.of(context)
              .textTheme
              .titleSmall
              ?.copyWith(color: Theme.of(context).colorScheme.primary)),
    );
  }
}

/// A titled row of choice chips for one enum setting.
class _ChoiceSetting<T> extends StatelessWidget {
  const _ChoiceSetting({
    required this.title,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.description,
  });

  final String title;
  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final String? description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.bodyLarge),
        if (description != null)
          Text(description!, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final v in values)
            ChoiceChip(
              label: Text(label(v)),
              selected: v == selected,
              onSelected: (_) => onSelected(v),
            ),
        ]),
      ]),
    );
  }
}
