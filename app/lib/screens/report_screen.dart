import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../reports.dart';

class ReportScreen extends ConsumerStatefulWidget {
  const ReportScreen({super.key, required this.kind});
  final ReportKind kind;

  static void open(BuildContext context, ReportKind kind) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => ReportScreen(kind: kind)));
  }

  @override
  ConsumerState<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends ConsumerState<ReportScreen> {
  final _message = TextEditingController();
  int? _rating;
  String? _error;
  bool _sending = false;
  bool get _isBug => widget.kind == ReportKind.bug;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    final reminder = ref.read(feedbackReminderProvider.notifier);
    final route = ModalRoute.of(context);
    final result = await ref
        .read(reportClientProvider)
        .send(widget.kind, _message.text, rating: _rating);
    if (!mounted || route == null || !route.isActive) return;
    if (result == ReportResult.sent) {
      if (!_isBug) reminder.dismiss();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isBug
                ? 'Bug report sent. Thank you!'
                : 'Thank you for your feedback!',
          ),
        ),
      );
      // An Android widget can open another screen while the request is in flight.
      if (route.isCurrent) {
        Navigator.of(context).pop();
      } else {
        Navigator.of(context).removeRoute(route);
      }
      return;
    }
    setState(() {
      _sending = false;
      _error = switch (result) {
        ReportResult.rateLimited =>
          'Too many reports. Wait a few minutes before trying again.',
        ReportResult.invalid => 'Check your message and try sending it again.',
        _ => 'Couldn’t confirm delivery. Check your connection and try again.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final length = _message.text.trim().length;
    final tooLong = length > maxReportLength;
    return Scaffold(
      appBar: AppBar(title: Text(_isBug ? 'Report a bug' : 'Feedback')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: [
                Text(
                  _isBug
                      ? 'What went wrong?'
                      : 'How’s NightSky working for you?',
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  _isBug
                      ? 'Tell us what you tried, what you expected and what happened instead.'
                      : 'What do you enjoy? What would make your next night out better?',
                ),
                if (!_isBug) ...[
                  const SizedBox(height: 20),
                  Text('Rating (optional)', style: theme.textTheme.labelLarge),
                  Wrap(
                    children: [
                      for (int i = 1; i <= 5; i++)
                        IconButton(
                          tooltip: '$i out of 5',
                          isSelected: i == _rating,
                          onPressed: _sending
                              ? null
                              : () => setState(
                                  () => _rating = _rating == i ? null : i,
                                ),
                          color: i <= (_rating ?? 0) ? Colors.amber : null,
                          icon: Icon(
                            i <= (_rating ?? 0)
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                TextField(
                  controller: _message,
                  readOnly: _sending,
                  minLines: 4,
                  maxLines: 10,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) => setState(() => _error = null),
                  decoration: InputDecoration(
                    labelText: _isBug ? 'Bug details' : 'Your feedback',
                    alignLabelWithHint: true,
                    border: const OutlineInputBorder(),
                    counterText: '$length / $maxReportLength',
                    errorText: tooLong
                        ? 'Shorten your message to send it.'
                        : null,
                    errorMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Goes directly to the NightSky developer at ${Uri.parse(reportsUrl).host}. '
                  'No photos, location or logs are attached. Please leave out personal details.',
                  style: theme.textTheme.bodySmall,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _sending || length == 0 || tooLong ? null : _send,
                  icon: _sending
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded),
                  label: Text(
                    _sending
                        ? 'Sending…'
                        : _isBug
                        ? 'Send report'
                        : 'Send feedback',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
