import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../reports.dart';
import '../screens/report_screen.dart';
import '../settings.dart';

/// An inline card keeps the camera usable and never takes focus from a dialog.
class FeedbackInvitation extends ConsumerWidget {
  const FeedbackInvitation({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(feedbackReminderProvider)) return const SizedBox.shrink();
    final reminder = ref.read(feedbackReminderProvider.notifier);
    if (ModalRoute.isCurrentOf(context) == true &&
        !ref.watch(settingsProvider.select((s) => s.feedbackDismissed))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && ref.read(feedbackReminderProvider)) {
          reminder.markShown();
        }
      });
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'How’s NightSky working for you?',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 4,
                children: [
                  FilledButton.tonal(
                    onPressed: () =>
                        ReportScreen.open(context, ReportKind.feedback),
                    child: const Text('Give feedback'),
                  ),
                  TextButton(
                    onPressed: () => reminder.snooze(DateTime.now()),
                    child: const Text('In a week'),
                  ),
                  TextButton(
                    onPressed: reminder.dismiss,
                    child: const Text('Don’t ask again'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
