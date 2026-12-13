import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'panorama_packs.dart';
import 'panorama_background.dart';

class PanoramaDownloads extends ConsumerWidget {
  const PanoramaDownloads({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(panoramaPacksProvider);
    final notifier = ref.read(panoramaPacksProvider.notifier);
    final backgroundEnabled =
        ref.watch(panoramaBackgroundDownloaderProvider) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Panorama resolution',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 6),
        const Text(
          'NASA Deep Star Maps 2020. 8K is included; download 16K or 32K '
          'for more detail when zooming in. Installed maps work offline. '
          'Higher resolutions use more storage and memory. Wi-Fi recommended.',
        ),
        if (backgroundEnabled)
          const Text(
            'Downloads continue when you switch apps. Allow notifications '
            'to see progress and cancel from the notification.',
          ),
        for (final r in PanoramaResolution.values)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              state.active == r
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
            ),
            title: Text(
              '${r.label}${r == PanoramaResolution.eightK ? ' (included)' : ''}',
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${r.k * 1024} x ${r.k * 512} - lossless'
                  '${r == PanoramaResolution.eightK ? '' : ' - ${(r.downloadBytes / (1024 * 1024)).toStringAsFixed(1)} MiB'}'
                  '${state.installed.contains(r) ? ' - installed' : ''}',
                ),
                if (r != PanoramaResolution.eightK &&
                    !state.installed.contains(r))
                  TextButton.icon(
                    onPressed: state.downloading == null
                        ? () => notifier.install(r)
                        : null,
                    icon: const Icon(Icons.download_outlined),
                    label: Text('Download ${r.label}'),
                  ),
              ],
            ),
            onTap: r == PanoramaResolution.eightK || state.installed.contains(r)
                ? () => notifier.select(r)
                : null,
            trailing:
                r == PanoramaResolution.eightK || !state.installed.contains(r)
                ? null
                : IconButton(
                    tooltip: 'Remove ${r.label} download',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: state.downloading == null
                        ? () => notifier.remove(r)
                        : null,
                  ),
          ),
        if (state.downloading != null) ...[
          LinearProgressIndicator(value: state.progress),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Downloading ${state.downloading!.label}: ${(state.progress * 100).round()}%',
                ),
              ),
              TextButton(
                onPressed: notifier.cancel,
                child: const Text('Cancel'),
              ),
            ],
          ),
          if (state.downloadMessage != null)
            Text(
              state.downloadMessage!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        if (state.error != null)
          Text(
            state.error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}
