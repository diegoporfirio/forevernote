import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'sync_status.dart';

class SyncStatusChip extends ConsumerWidget {
  const SyncStatusChip({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    final (icon, color, label) = _visuals(context, status.phase, compact);
    return Tooltip(
      message: _tooltip(context, status),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 4 : 6,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: compact ? 13 : 15, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: context.texts.bodySmall?.copyWith(
                fontSize: compact ? 10.5 : 11.5,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (status.phase == SyncPhase.syncing &&
                status.progress != null) ...[
              const SizedBox(width: 4),
              Text(
                '${(status.progress!.clamp(0.0, 1.0) * 100).round()}%',
                style: context.texts.bodySmall?.copyWith(
                  fontSize: compact ? 10.5 : 11.5,
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (status.conflicts > 0) ...[
              const SizedBox(width: 5),
              Icon(Icons.warning_amber_rounded, size: 12, color: color),
              Text(
                '${status.conflicts}',
                style: context.texts.bodySmall?.copyWith(
                  fontSize: compact ? 10 : 11,
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ] else if (status.pendingChanges &&
                status.phase != SyncPhase.pending) ...[
              const SizedBox(width: 4),
              Icon(Icons.circle, size: 5, color: color),
            ],
          ],
        ),
      ),
    );
  }

  (IconData, Color, String) _visuals(
    BuildContext context,
    SyncPhase phase,
    bool compact,
  ) {
    final palette = context.palette;
    final primary = Theme.of(context).colorScheme.primary;
    return switch (phase) {
      SyncPhase.synced => (
        Icons.cloud_done_outlined,
        primary,
        compact ? context.tr('Sincronizado') : context.tr('Tudo sincronizado'),
      ),
      SyncPhase.syncing => (
        Icons.cloud_sync_outlined,
        primary,
        compact ? context.tr('Sincronizando') : context.tr('Sincronizando…'),
      ),
      SyncPhase.pending => (
        Icons.cloud_upload_outlined,
        palette.accent,
        compact ? context.tr('Pendente') : context.tr('Alterações pendentes'),
      ),
      SyncPhase.offline => (
        Icons.cloud_off_outlined,
        palette.inkMuted,
        compact
            ? context.tr('Offline')
            : context.tr('Sem internet — sincroniza depois'),
      ),
      SyncPhase.error => (
        Icons.cloud_off_outlined,
        Theme.of(context).colorScheme.error,
        compact ? context.tr('Erro') : context.tr('Erro ao sincronizar'),
      ),
      SyncPhase.localOnly => (
        Icons.phonelink_off_outlined,
        palette.inkMuted,
        compact ? context.tr('Local') : context.tr('Somente local'),
      ),
    };
  }

  String _tooltip(BuildContext context, SyncStatus status) {
    final last = status.lastSyncAt;
    if (last == null) {
      return context.tr(
        'As notas ficam neste aparelho e serão sincronizadas quando o Drive estiver conectado.',
      );
    }
    return context.tr(
      'Última sincronização: {time}',
      args: {'time': formatNoteTimestamp(last)},
    );
  }
}

class NoteSyncBadge extends ConsumerWidget {
  const NoteSyncBadge({super.key, required this.note});

  final Note note;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phase = ref.watch(noteSyncStatusProvider(note));
    final palette = context.palette;
    final (icon, color, label) = switch (phase) {
      NoteSyncPhase.synced => (
        Icons.cloud_done_outlined,
        Theme.of(context).colorScheme.primary,
        context.tr('Sincronizada'),
      ),
      NoteSyncPhase.pending => (
        Icons.cloud_upload_outlined,
        palette.accent,
        context.tr('Pendente'),
      ),
      NoteSyncPhase.localOnly => (
        Icons.cloud_off_outlined,
        palette.inkMuted,
        context.tr('Somente local'),
      ),
    };
    return Tooltip(
      message: context.tr(
        'Estado desta nota no backup em nuvem: {status}',
        args: {'status': label},
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: context.texts.bodySmall?.copyWith(
              fontSize: 10.5,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
