import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/app_strings.dart';
import '../../services/quick_capture_service.dart';
import '../../services/service_providers.dart';
import '../home/home_providers.dart';
import 'capture_url_cleaner.dart';
import 'notes_providers.dart';

/// Creates notes from web extension URLs and native share-target intents.
class QuickCaptureScope extends ConsumerStatefulWidget {
  const QuickCaptureScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<QuickCaptureScope> createState() => _QuickCaptureScopeState();
}

class _QuickCaptureScopeState extends ConsumerState<QuickCaptureScope> {
  bool _capturing = false;

  @override
  void initState() {
    super.initState();
    ShareTargetBridge.setHandler((text) async {
      await _capture(QuickCapturePayload(text: text));
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_checkInitialCapture());
      }
    });
  }

  @override
  void dispose() {
    ShareTargetBridge.setHandler(null);
    super.dispose();
  }

  Future<void> _checkInitialCapture() async {
    final shared = await ShareTargetBridge.getSharedText();
    if (!mounted) {
      return;
    }
    if (shared != null && shared.trim().isNotEmpty) {
      await _capture(QuickCapturePayload(text: shared.trim()));
      return;
    }
    if (kIsWeb) {
      final payload = parseQuickCaptureUri(Uri.base);
      if (payload != null) {
        // Strip before creating the note: the captured text must not stay
        // in the URL (history/logs/reload duplicates).
        stripCaptureParamsFromUrl(Uri.base);
        await _capture(payload);
      }
    }
  }

  Future<void> _capture(QuickCapturePayload payload) async {
    if (_capturing || !mounted) {
      return;
    }
    _capturing = true;
    try {
      final filter = ref.read(notesFilterProvider);
      final id = await ref
          .read(quickCaptureServiceProvider)
          .capture(
            text: payload.text,
            title: payload.title,
            url: payload.url,
            notebookId: filter.notebookId,
          );
      if (!mounted) {
        return;
      }
      final wide = MediaQuery.sizeOf(context).width >= 760;
      final router = GoRouter.of(context);
      ref.read(homeVisibleProvider.notifier).hideHome();
      ref.read(selectedNoteIdProvider.notifier).select(id);
      if (!wide) {
        router.go('/note/$id');
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(content: Text(AppStrings.tr('Captura rápida criada.'))),
      );
    } catch (_) {
      // Capture failures must not interrupt the app, but a user-initiated
      // share/capture should not fail silently either.
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(AppStrings.tr('Não foi possível criar a captura.')),
          ),
        );
      }
    } finally {
      _capturing = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
