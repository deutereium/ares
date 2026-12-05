import 'package:flutter/material.dart';

/// A compact, bounded replacement for Flutter's default [ErrorWidget].
///
/// The default release error box expands to the largest constraint it receives.
/// Inside the transcript's unbounded list that becomes a gray rectangle about
/// 100,000 px tall, hiding every message around the one broken row. This card
/// keeps the failure local, shows its first line, and leaves the chat usable.
class NgBuildErrorView extends StatelessWidget {
  const NgBuildErrorView({super.key, required this.details});

  final FlutterErrorDetails details;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = ngBuildErrorSummary(details);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        heightFactor: 1,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 640),
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: scheme.error),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  Text(
                    'This part could not be rendered',
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onErrorContainer,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The exception as one short line, safe to call from a build-error path.
String ngBuildErrorSummary(FlutterErrorDetails details) {
  try {
    final text = details
        .exceptionAsString()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text.length > 240 ? '${text.substring(0, 240)}...' : text;
  } catch (_) {
    return '';
  }
}
