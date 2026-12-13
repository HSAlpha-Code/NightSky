import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'settings.dart';

/// Deliberately independent of the user-selectable astronomy server.
const reportsUrl = String.fromEnvironment(
  'REPORTS_URL',
  defaultValue: 'https://nightsky-inbox.vercel.app/api/reports',
);

enum ReportKind { feedback, bug }

enum ReportResult { sent, invalid, rateLimited, unavailable }

const maxReportLength = 4000;

final reportClientProvider = Provider<ReportClient>((ref) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );
  ref.onDispose(() => dio.close(force: true));
  return ReportClient(dio);
});

class ReportClient {
  ReportClient(this._dio);
  final Dio _dio;

  Future<ReportResult> send(
    ReportKind kind,
    String message, {
    int? rating,
  }) async {
    final text = message.trim();
    if (text.isEmpty ||
        text.length > maxReportLength ||
        (rating != null &&
            (kind != ReportKind.feedback || rating < 1 || rating > 5))) {
      return ReportResult.invalid;
    }
    try {
      final response = await _dio.post<void>(
        reportsUrl,
        data: {
          'kind': kind.name,
          'message': text,
          if (rating != null) 'rating': rating,
        },
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          responseType: ResponseType.plain,
        ),
      );
      return switch (response.statusCode) {
        201 => ReportResult.sent,
        400 || 413 || 422 => ReportResult.invalid,
        429 => ReportResult.rateLimited,
        _ => ReportResult.unavailable,
      };
    } on DioException {
      return ReportResult.unavailable;
    }
  }
}

final feedbackReminderProvider = NotifierProvider<FeedbackReminder, bool>(
  FeedbackReminder.new,
);

class FeedbackReminder extends Notifier<bool> {
  @override
  bool build() => false;

  /// Check only on a new launch or resume. The 72-hour delay itself ensures
  /// use on separate days without storing a visit count or history.
  Future<void> onForeground(DateTime now) async {
    await ref.read(settingsProvider.notifier).restored;
    if (!ref.mounted) return;
    final settings = ref.read(settingsProvider);
    final after = settings.feedbackAfter;
    if (!settings.feedbackDismissed && after == null) {
      _schedule(now.toUtc().add(const Duration(days: 3)));
      return;
    }
    state =
        !settings.feedbackDismissed && after != null && !now.isBefore(after);
  }

  void _schedule(DateTime after) {
    state = false;
    ref
        .read(settingsProvider.notifier)
        .update(
          (s) => s.copyWith(feedbackAfter: after, feedbackDismissed: false),
        );
  }

  void snooze(DateTime now) =>
      _schedule(now.toUtc().add(const Duration(days: 7)));

  /// Keep the card available this session, but do not show it on future
  /// launches unless the person explicitly requests a reminder.
  void markShown() {
    if (ref.read(settingsProvider).feedbackDismissed) return;
    ref
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(feedbackDismissed: true));
  }

  void dismiss() {
    state = false;
    markShown();
  }
}
