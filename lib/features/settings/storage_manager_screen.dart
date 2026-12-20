import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../services/maintenance/storage_manager.dart';
import '../../services/service_providers.dart';
import '../../widgets/dialogs.dart';
import '../notes/notes_providers.dart';

class StorageManagerScreen extends ConsumerStatefulWidget {
  const StorageManagerScreen({super.key});

  @override
  ConsumerState<StorageManagerScreen> createState() =>
      _StorageManagerScreenState();
}

class _StorageManagerScreenState extends ConsumerState<StorageManagerScreen> {
  late Future<StorageReport> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<StorageReport> _load() => ref.read(storageManagerProvider).analyze();

  void _refresh() {
    setState(() {
      _future = _load();
    });
  }

  Future<void> _cleanOrphans(StorageReport report) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Limpar mídia órfã?'),
      message: context.tr(
        'Serão removidos {count} blobs de mídia sem referência ({size}).',
        args: {
          'count': report.orphanMediaHashes.length,
          'size': formatBytes(report.orphanMediaBytes),
        },
      ),
      confirmLabel: context.tr('Limpar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      final removed = await ref
          .read(storageManagerProvider)
          .removeOrphanMedia(report);
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            '{count} blobs de mídia órfã removidos.',
            args: {'count': removed},
          ),
        );
        _refresh();
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível limpar a mídia órfã: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _purgeTrash(int days) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Limpar lixeira antiga?'),
      message: context.tr(
        'Notas na lixeira há mais de {days} dias serão excluídas permanentemente.',
        args: {'days': days},
      ),
      confirmLabel: context.tr('Limpar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      final removed = await ref
          .read(storageManagerProvider)
          .purgeTrashOlderThanDays(days);
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            '{count} notas removidas da lixeira.',
            args: {'count': removed},
          ),
        );
        _refresh();
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível limpar a lixeira: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  void _openNote(int noteId) {
    ref.read(selectedNoteIdProvider.notifier).select(noteId);
    context.push('/note/$noteId');
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: context.tr('Voltar'),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          context.tr('Gerenciador de armazenamento'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
        actions: [
          IconButton(
            tooltip: context.tr('Atualizar'),
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: FutureBuilder<StorageReport>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError || !snapshot.hasData) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        context.tr(
                          'Não foi possível analisar o armazenamento: {error}',
                          args: {'error': snapshot.error},
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                final report = snapshot.data!;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _StatCard(
                          label: context.tr('Notas'),
                          value: formatBytes(report.totalNoteBytes),
                          icon: Icons.notes_outlined,
                        ),
                        _StatCard(
                          label: context.tr('Anexos'),
                          value: formatBytes(report.totalAttachmentBytes),
                          icon: Icons.attach_file,
                        ),
                        _StatCard(
                          label: context.tr('Mídia'),
                          value: formatBytes(report.totalMediaBytes),
                          icon: Icons.image_outlined,
                        ),
                        _StatCard(
                          label: context.tr('Total'),
                          value: formatBytes(report.totalBytes),
                          icon: Icons.storage_outlined,
                          highlighted: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    _StorageSection(
                      title: context.tr('Maiores notas'),
                      child: report.largestNotes.isEmpty
                          ? Text(
                              context.tr('Nenhuma nota.'),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            )
                          : Column(
                              children: [
                                for (final note in report.largestNotes)
                                  ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(
                                      Icons.article_outlined,
                                      size: 18,
                                    ),
                                    title: Text(
                                      note.title.trim().isEmpty
                                          ? context.tr('Sem título')
                                          : note.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: Text(
                                      formatBytes(note.bytes),
                                      style: context.texts.bodySmall,
                                    ),
                                    onTap: () => _openNote(note.id),
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 16),
                    _StorageSection(
                      title: context.tr('Maiores anexos'),
                      child: report.largestAttachments.isEmpty
                          ? Text(
                              context.tr('Nenhum anexo.'),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            )
                          : Column(
                              children: [
                                for (final attachment
                                    in report.largestAttachments)
                                  ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(
                                      Icons.attach_file,
                                      size: 18,
                                    ),
                                    title: Text(
                                      attachment.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: Text(
                                      formatBytes(attachment.size),
                                      style: context.texts.bodySmall,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 16),
                    _StorageSection(
                      title: context.tr('Anexos duplicados (SHA-256)'),
                      subtitle: report.duplicateWastedBytes > 0
                          ? context.tr(
                              'Espaço repetido: {size}',
                              args: {
                                'size': formatBytes(
                                  report.duplicateWastedBytes,
                                ),
                              },
                            )
                          : null,
                      child: report.duplicateAttachments.isEmpty
                          ? Text(
                              context.tr('Nenhum anexo duplicado.'),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            )
                          : Column(
                              children: [
                                for (final group in report.duplicateAttachments)
                                  ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(
                                      Icons.copy_outlined,
                                      size: 18,
                                    ),
                                    title: Text(
                                      '${group.sha256.length > 12 ? group.sha256.substring(0, 12) : group.sha256}…',
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12,
                                      ),
                                    ),
                                    subtitle: Text(
                                      group.attachments
                                          .map((item) => item.name)
                                          .join(', '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.texts.bodySmall?.copyWith(
                                        color: palette.inkMuted,
                                      ),
                                    ),
                                    trailing: Text(
                                      '+${formatBytes(group.wastedBytes)}',
                                      style: context.texts.bodySmall,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 16),
                    _StorageSection(
                      title: context.tr('Mídia órfã'),
                      subtitle: context.tr(
                        '{count} blob(s), {size} sem referência em notas ou histórico.',
                        args: {
                          'count': report.orphanMediaHashes.length,
                          'size': formatBytes(report.orphanMediaBytes),
                        },
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: report.orphanMediaHashes.isEmpty
                              ? null
                              : () => _cleanOrphans(report),
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: Text(context.tr('Limpar mídia órfã')),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    _StorageSection(
                      title: context.tr('Limpeza da lixeira'),
                      subtitle: context.tr(
                        '{count} nota(s) na lixeira.',
                        args: {'count': report.trashTotal},
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: report.trashCandidates30Days == 0
                                ? null
                                : () => _purgeTrash(30),
                            child: Text(
                              context.tr(
                                'Limpar +30 dias ({count})',
                                args: {'count': report.trashCandidates30Days},
                              ),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: report.trashCandidates90Days == 0
                                ? null
                                : () => _purgeTrash(90),
                            child: Text(
                              context.tr(
                                'Limpar +90 dias ({count})',
                                args: {'count': report.trashCandidates90Days},
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    this.highlighted = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      width: 170,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: highlighted ? palette.highlight : palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: palette.inkMuted),
          const SizedBox(height: 8),
          Text(
            value,
            style: context.texts.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _StorageSection extends StatelessWidget {
  const _StorageSection({
    required this.title,
    required this.child,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Material(
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: palette.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: context.texts.titleSmall),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(
                subtitle!,
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 10),
            child,
          ],
        ),
      ),
    );
  }
}
