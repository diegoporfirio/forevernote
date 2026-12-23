import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_config.dart';
import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../security/vault_models.dart';
import '../../services/backup/folder_bookmark_service.dart';
import '../../services/backup/google_drive_service.dart';
import '../../services/backup/snapshot_document.dart';
import '../../services/backup/snapshot_file.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';
import '../../widgets/dialogs.dart';
import 'widgets/google_sign_in_button.dart';

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  bool _restoring = false;
  bool _exporting = false;
  bool _testingRestore = false;
  BackupRestoreTestResult? _restoreTestResult;

  VaultSession? _session() {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) {
      showAppSnack(
        context,
        AppStrings.tr('Desbloqueie o cofre primeiro.'),
        error: true,
      );
    }
    return session;
  }

  bool get _localBusy => _exporting || _restoring || _testingRestore;

  Future<T> _runBackupExport<T>(Future<T> Function() action) {
    final coordinator = ref.read(vaultOperationCoordinatorProvider);
    return coordinator.runExclusive<T>(
      kind: VaultOperationKind.backup,
      action: (token) async {
        token.throwIfCancelled();
        final operation = ref.read(operationInProgressProvider.notifier);
        operation.set(true);
        try {
          return await action();
        } finally {
          operation.set(false);
        }
      },
    );
  }

  Future<void> _createBackup() async {
    final session = _session();
    if (session == null) {
      return;
    }
    await ref.read(backupControllerProvider.notifier).createBackup(session);
  }

  Future<void> _syncNow() async {
    final session = _session();
    if (session == null) {
      return;
    }
    await ref.read(backupControllerProvider.notifier).syncNow(session);
  }

  Future<void> _exportLocal() async {
    if (_localBusy || ref.read(backupControllerProvider).busy) {
      return;
    }
    final session = _session();
    if (session == null) {
      return;
    }
    setState(() => _exporting = true);
    try {
      final bytes = await _runBackupExport(
        () => ref
            .read(backupControllerProvider.notifier)
            .buildBackupBytes(session),
      );
      final location = await FileSaver.instance.saveAs(
        name:
            '${AppConfig.backupFilePrefix}-${timestampForFile(DateTime.now())}',
        bytes: bytes,
        fileExtension: 'fnec',
        mimeType: MimeType.custom,
        customMimeType: 'application/octet-stream',
      );
      if (location != null) {
        await ref
            .read(backupControllerProvider.notifier)
            .markLocalBackup(bytes.length);
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível salvar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _testRestore() async {
    final session = _session();
    if (session == null ||
        _testingRestore ||
        _localBusy ||
        ref.read(backupControllerProvider).busy) {
      return;
    }
    setState(() {
      _testingRestore = true;
      _restoreTestResult = null;
    });
    try {
      final result = await ref
          .read(backupControllerProvider.notifier)
          .testLatestRestore(session);
      if (mounted) {
        setState(() => _restoreTestResult = result);
        showAppSnack(context, result.message, error: !result.success);
      }
    } finally {
      if (mounted) {
        setState(() => _testingRestore = false);
      }
    }
  }

  Future<void> _refreshBackupHealth() async {
    await ref.read(backupControllerProvider.notifier).refresh();
  }

  Future<void> _chooseBackupFolder() async {
    try {
      final service = ref.read(fileBackupServiceProvider);
      final folder = await service.chooseFolder();
      if (folder != null && mounted) {
        final bookmark = await const FolderBookmarkService().createBookmark(
          folder,
        );
        await ref
            .read(fileBackupSettingsProvider.notifier)
            .setFolder(folder, bookmark: bookmark);
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _exportToFolder() async {
    if (_localBusy || ref.read(backupControllerProvider).busy) {
      return;
    }
    final session = _session();
    if (session == null) {
      return;
    }
    final service = ref.read(fileBackupServiceProvider);
    final settingsController = ref.read(fileBackupSettingsProvider.notifier);
    var settings =
        ref.read(fileBackupSettingsProvider).value ??
        const FileBackupSettings();
    var folder = settings.folder;
    if (folder == null || folder.trim().isEmpty) {
      folder = await service.chooseFolder();
      if (folder == null) {
        return;
      }
      final bookmark = await const FolderBookmarkService().createBookmark(
        folder,
      );
      await settingsController.setFolder(folder, bookmark: bookmark);
      settings = settings.copyWith(folder: folder, bookmark: bookmark);
    }
    if (!mounted) {
      return;
    }
    setState(() => _exporting = true);
    try {
      final now = DateTime.now();
      final path = await _runBackupExport(() async {
        final controller = ref.read(backupControllerProvider.notifier);
        final bytes = controller.buildBackupStream(session);
        return service.saveStream(
          folder: folder!,
          fileName:
              '${AppConfig.backupFilePrefix}-${timestampForFile(now)}.fnec',
          bytes: bytes,
          bookmark: settings.bookmark,
        );
      });
      await settingsController.markBackup(now);
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr('Backup salvo em {path}', args: {'path': path}),
        );
      }
    } catch (error) {
      await settingsController.markError(
        AppStrings.tr(
          'Não foi possível salvar o backup na pasta: {error}',
          args: {'error': error},
        ),
      );
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível salvar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _importLocal() async {
    if (_localBusy || ref.read(backupControllerProvider).busy) {
      return;
    }
    final typeGroup = XTypeGroup(
      label: AppStrings.tr('Backup ForeverNote'),
      extensions: ['fnec'],
      mimeTypes: ['application/octet-stream'],
    );
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null || !mounted) {
      return;
    }
    // The system picker can background the app long enough for auto-lock to
    // close the database. Abort instead of restoring through a closed handle.
    if (!ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    try {
      final length = await file.length();
      if (length > SnapshotFile.defaultMaxDecodedBytes) {
        throw FormatException(
          AppStrings.tr(
            'O backup excede o limite de tamanho permitido ({size} bytes).',
            args: {'size': SnapshotFile.defaultMaxDecodedBytes},
          ),
        );
      }
      final bytes = await file.readAsBytes();
      await _restoreBytes(bytes, source: file.name);
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível restaurar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _restoreRemote(DriveBackupFile file) async {
    if (_localBusy || ref.read(backupControllerProvider).busy) {
      return;
    }
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Restaurar este backup?'),
      message: context.tr(
        'O conteúdo atual deste aparelho será substituído pelas notas do backup "{name}".',
        args: {'name': file.name},
      ),
      confirmLabel: context.tr('Restaurar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    if (!ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    final currentSession = ref.read(vaultControllerProvider).session;
    setState(() => _restoring = true);
    try {
      // Stream directly from Drive through chunked decryption/restore instead
      // of downloading the whole encrypted file into memory first.
      final outcome = await _restoreRemoteStreaming(
        file,
        session: currentSession,
      );
      if (!mounted) {
        return;
      }
      showAppSnack(
        context,
        context.tr(
          'Backup restaurado: {notes} nota(s), {attachments} anexo(s).',
          args: {
            'notes': outcome.noteCount,
            'attachments': outcome.attachmentCount,
          },
        ),
      );
      ref.read(selectedNoteIdProvider.notifier).clear();
      context.go('/');
    } on _RestoreCancelled {
      return;
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Falha ao restaurar o backup: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  Future<RestoreOutcome> _restoreRemoteStreaming(
    DriveBackupFile file, {
    VaultSession? session,
    String? password,
    String? recoveryKey,
    bool allowPartial = false,
  }) async {
    final controller = ref.read(backupControllerProvider.notifier);
    try {
      return await controller.restoreRemote(
        fileId: file.id,
        session: session,
        password: password,
        recoveryKey: recoveryKey,
        allowPartial: allowPartial,
      );
    } on RestoreNeedsCredentials {
      if (!mounted) {
        rethrow;
      }
      final credentials = await showDialog<_RestoreCredentials>(
        context: context,
        builder: (context) => const _RestoreCredentialsDialog(),
      );
      if (credentials == null) {
        throw const _RestoreCancelled();
      }
      if (!ref.read(vaultControllerProvider).isUnlocked) {
        throw const _RestoreCancelled();
      }
      return _restoreRemoteStreaming(
        file,
        session: session,
        password: credentials.password,
        recoveryKey: credentials.recoveryKey,
        allowPartial: allowPartial,
      );
    } on FormatException catch (error) {
      if (allowPartial ||
          error.message != SnapshotDocument.partialBackupError().message) {
        rethrow;
      }
      if (!mounted) {
        rethrow;
      }
      final confirmed = await showConfirmDialog(
        context,
        title: context.tr('Exportação parcial'),
        message: context.tr(
          'Este arquivo contém apenas algumas notas exportadas. Restaurá-lo substituirá TODOS os dados atuais por essas notas.',
        ),
        confirmLabel: context.tr('Restaurar mesmo assim'),
        destructive: true,
      );
      if (!confirmed) {
        throw const _RestoreCancelled();
      }
      if (!ref.read(vaultControllerProvider).isUnlocked) {
        throw const _RestoreCancelled();
      }
      return _restoreRemoteStreaming(
        file,
        session: session,
        password: password,
        recoveryKey: recoveryKey,
        allowPartial: true,
      );
    }
  }

  Future<void> _restoreBytes(
    Uint8List bytes, {
    required String source,
    bool askConfirmation = true,
  }) async {
    SnapshotFile parsed;
    try {
      parsed = SnapshotFile.parse(bytes);
    } on FormatException catch (error) {
      if (mounted) {
        showAppSnack(context, AppStrings.tr(error.message), error: true);
      }
      return;
    }

    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    var partialConfirmed = false;
    if (parsed.partial) {
      // A selective export contains only part of a vault; restoring it as a
      // full backup would silently wipe everything else. Say so plainly.
      final confirmed = await showConfirmDialog(
        context,
        title: context.tr('Exportação parcial'),
        message: context.tr(
          'Este arquivo contém apenas algumas notas exportadas. Restaurá-lo substituirá TODOS os dados atuais por essas notas.',
        ),
        confirmLabel: context.tr('Restaurar mesmo assim'),
        destructive: true,
      );
      if (!confirmed || !mounted) {
        return;
      }
      partialConfirmed = true;
    } else if (askConfirmation) {
      final confirmed = await showConfirmDialog(
        context,
        title: context.tr('Restaurar backup?'),
        message: context.tr(
          'Todas as notas, cadernos, tags, anexos e ajustes deste aparelho serão substituídos pelo conteúdo de "{source}".',
          args: {'source': source},
        ),
        confirmLabel: context.tr('Restaurar'),
        destructive: true,
      );
      if (!confirmed || !mounted) {
        return;
      }
    }

    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    final currentSession = ref.read(vaultControllerProvider).session;
    setState(() => _restoring = true);
    try {
      var outcome = await _tryRestore(
        bytes,
        parsed.metadata,
        session: currentSession,
        allowPartial: partialConfirmed,
      );
      if (outcome == null && mounted) {
        final credentials = await showDialog<_RestoreCredentials>(
          context: context,
          builder: (context) => const _RestoreCredentialsDialog(),
        );
        if (credentials == null) {
          return;
        }
        if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
          return;
        }
        outcome = await _tryRestore(
          bytes,
          parsed.metadata,
          session: currentSession,
          password: credentials.password,
          recoveryKey: credentials.recoveryKey,
          allowPartial: partialConfirmed,
        );
      }
      if (outcome != null && mounted) {
        showAppSnack(
          context,
          context.tr(
            'Backup restaurado: {notes} nota(s), {attachments} anexo(s).',
            args: {
              'notes': outcome.noteCount,
              'attachments': outcome.attachmentCount,
            },
          ),
        );
        ref.read(selectedNoteIdProvider.notifier).clear();
        context.go('/');
      }
    } on RestoreNeedsCredentials {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Este backup pertence a outro cofre. Informe a senha ou a chave.',
          ),
          error: true,
        );
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível restaurar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  Future<RestoreOutcome?> _tryRestore(
    Uint8List bytes,
    VaultMetadata metadata, {
    VaultSession? session,
    String? password,
    String? recoveryKey,
    bool allowPartial = false,
  }) async {
    final sameVault =
        session != null && session.metadata.vaultId == metadata.vaultId;
    if (!sameVault && password == null && recoveryKey == null) {
      return null;
    }
    return ref
        .read(backupControllerProvider.notifier)
        .restoreBytes(
          bytes: bytes,
          session: sameVault ? session : null,
          password: password,
          recoveryKey: recoveryKey,
          allowPartial: allowPartial,
        );
  }

  Future<void> _deleteRemote(DriveBackupFile file) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Apagar backup do Drive?'),
      message: context.tr(
        '"{name}" será removido permanentemente do Google Drive.',
        args: {'name': file.name},
      ),
      confirmLabel: context.tr('Apagar'),
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    await ref.read(backupControllerProvider.notifier).deleteBackup(file.id);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final state = ref.watch(backupControllerProvider);
    final session = ref.watch(vaultControllerProvider).session;
    final fileSettings =
        ref.watch(fileBackupSettingsProvider).value ??
        const FileBackupSettings();
    final fileBackup = ref.watch(fileBackupServiceProvider);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
          tooltip: context.tr('Voltar'),
        ),
        title: Text(
          context.tr('Backup'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
        actions: [
          if (state.connected)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton.icon(
                onPressed: state.busy ? null : _createBackup,
                icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                label: Text(context.tr('Fazer backup')),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
              children: [
                _BackupHero(
                  connected: state.connected,
                  configured: state.configured,
                  lastBackupAt: state.lastBackupAt,
                  lastSyncAt: state.lastSyncAt,
                ),
                if (state.configured) ...[
                  const SizedBox(height: 16),
                  _BackupHealthCard(
                    state: state,
                    testing: _testingRestore,
                    testResult: _restoreTestResult,
                    onTestRestore: state.connected && session != null
                        ? _testRestore
                        : null,
                    onRefresh: state.busy ? null : _refreshBackupHealth,
                  ),
                ],
                if (state.busy || _restoring || _exporting) ...[
                  const SizedBox(height: 14),
                  if (state.busy && state.progress != null) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.tr('Sincronizando…'),
                            style: context.texts.bodySmall?.copyWith(
                              color: palette.inkMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          '${(state.progress!.clamp(0.0, 1.0) * 100).round()}%',
                          style: context.texts.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: state.progress!.clamp(0.0, 1.0),
                      minHeight: 4,
                    ),
                  ] else
                    const LinearProgressIndicator(minHeight: 2),
                ],
                if (state.error != null) ...[
                  const SizedBox(height: 14),
                  _MessageBanner(
                    message: state.error!,
                    error: true,
                    onDismiss: () => ref
                        .read(backupControllerProvider.notifier)
                        .clearMessages(),
                  ),
                ],
                if (state.message != null) ...[
                  const SizedBox(height: 14),
                  _MessageBanner(
                    message: state.message!,
                    onDismiss: () => ref
                        .read(backupControllerProvider.notifier)
                        .clearMessages(),
                  ),
                ],
                const SizedBox(height: 20),
                _SectionCard(
                  title: context.tr('Google Drive'),
                  subtitle: context.tr(
                    'O ForeverNote cria a pasta "ForeverNote" e só acessa os arquivos que ele mesmo criou (escopo drive.file).',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!state.configured)
                        _DriveSetupHint()
                      else if (state.connected)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: palette.highlight,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.cloud_done_outlined,
                                    size: 20,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        state.accountEmail?.isNotEmpty == true
                                            ? state.accountEmail!
                                            : context.tr(
                                                'Conta Google conectada',
                                              ),
                                        style: context.texts.titleSmall,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        context.tr(
                                          '{count} backup(s) na nuvem',
                                          args: {'count': state.backups.length},
                                        ),
                                        style: context.texts.bodySmall
                                            ?.copyWith(color: palette.inkMuted),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton(
                                  onPressed: state.busy
                                      ? null
                                      : () => ref
                                            .read(
                                              backupControllerProvider.notifier,
                                            )
                                            .refresh(),
                                  child: Text(context.tr('Atualizar')),
                                ),
                                TextButton(
                                  onPressed: state.busy
                                      ? null
                                      : () => ref
                                            .read(
                                              backupControllerProvider.notifier,
                                            )
                                            .disconnect(),
                                  child: Text(context.tr('Desconectar')),
                                ),
                              ],
                            ),
                          ],
                        )
                      else ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                context.tr(
                                  'Conecte a conta que vai guardar os backups. Nada é enviado antes de ser criptografado.',
                                ),
                                style: context.texts.bodySmall?.copyWith(
                                  color: palette.inkMuted,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: googleSignInButton(
                            onPressed: state.busy
                                ? () {}
                                : () => ref
                                      .read(backupControllerProvider.notifier)
                                      .connect(),
                            label: context.tr('Conectar Google Drive'),
                          ),
                        ),
                      ],
                      if (state.connected) ...[
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: state.busy || session == null
                                  ? null
                                  : _syncNow,
                              icon: const Icon(Icons.sync, size: 18),
                              label: Text(context.tr('Sincronizar agora')),
                            ),
                            OutlinedButton.icon(
                              onPressed: state.busy || session == null
                                  ? null
                                  : _createBackup,
                              icon: const Icon(
                                Icons.cloud_upload_outlined,
                                size: 18,
                              ),
                              label: Text(context.tr('Só enviar backup')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.tr(
                            'Sincronizar baixa os deltas dos outros aparelhos, mescla as notas e envia só o que mudou. Um snapshot completo é mantido a cada 24h para restauração.',
                          ),
                          style: context.texts.bodySmall?.copyWith(
                            fontSize: 11,
                            color: palette.inkMuted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (state.connected) ...[
                  const SizedBox(height: 20),
                  _SectionCard(
                    title: context.tr('Backups no Drive'),
                    subtitle: context.tr(
                      'Arquivos .fnec selados com AES-256-GCM. O Google não consegue abrir o conteúdo.',
                    ),
                    child: state.backups.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              context.tr(
                                'Nenhum backup ainda. Faça o primeiro acima.',
                              ),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            ),
                          )
                        : Column(
                            children: [
                              for (final file in state.backups)
                                _RemoteBackupTile(
                                  file: file,
                                  busy: state.busy || _restoring,
                                  onRestore: () => _restoreRemote(file),
                                  onDelete: () => _deleteRemote(file),
                                ),
                            ],
                          ),
                  ),
                ],
                const SizedBox(height: 20),
                _SectionCard(
                  title: context.tr('Backup em arquivo'),
                  subtitle: context.tr(
                    'Guarde uma cópia local ou leve para outro aparelho. O arquivo também é criptografado e precisa da senha do cofre.',
                  ),
                  child: Column(
                    children: [
                      _ActionTile(
                        icon: Icons.download_outlined,
                        title: context.tr('Salvar backup em arquivo'),
                        subtitle: _exporting
                            ? context.tr('Gerando arquivo…')
                            : context.tr('Extensão .fnec'),
                        onTap:
                            _exporting ||
                                _restoring ||
                                _testingRestore ||
                                state.busy ||
                                session == null
                            ? null
                            : _exportLocal,
                      ),
                      if (fileBackup.supportsFolder) ...[
                        Divider(height: 1, color: palette.divider),
                        _ActionTile(
                          icon: Icons.folder_outlined,
                          title: context.tr('Pasta de backup'),
                          subtitle:
                              fileSettings.folder ??
                              context.tr(
                                'Escolha uma pasta (ex.: Google Drive)',
                              ),
                          onTap: _exporting || _restoring || state.busy
                              ? null
                              : _chooseBackupFolder,
                        ),
                        if (fileSettings.hasFolder) ...[
                          Divider(height: 1, color: palette.divider),
                          _ActionTile(
                            icon: Icons.save_alt_outlined,
                            title: context.tr('Salvar backup na pasta'),
                            subtitle: context.tr(
                              'Cópia cifrada em {path}',
                              args: {'path': fileSettings.folder!},
                            ),
                            onTap:
                                _exporting ||
                                    _restoring ||
                                    _testingRestore ||
                                    state.busy ||
                                    session == null
                                ? null
                                : _exportToFolder,
                          ),
                          Material(
                            color: Colors.transparent,
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              value: fileSettings.auto,
                              onChanged: (value) => ref
                                  .read(fileBackupSettingsProvider.notifier)
                                  .setAuto(value),
                              title: Text(
                                context.tr('Backup automático na pasta'),
                              ),
                              subtitle: Text(
                                context.tr(
                                  'Uma vez por dia enquanto o app estiver aberto.',
                                ),
                              ),
                            ),
                          ),
                          if (fileSettings.lastError != null)
                            Container(
                              key: const ValueKey('file-backup-error'),
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .errorContainer
                                    .withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    size: 17,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onErrorContainer,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      fileSettings.lastError!,
                                      style: context.texts.bodySmall?.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onErrorContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (fileSettings.lastBackupAt != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                context.tr(
                                  'Último backup na pasta: {date}',
                                  args: {
                                    'date': formatFullDate(
                                      fileSettings.lastBackupAt!,
                                    ),
                                  },
                                ),
                                style: context.texts.bodySmall?.copyWith(
                                  color: palette.inkMuted,
                                ),
                              ),
                            ),
                        ],
                      ],
                      Divider(height: 1, color: palette.divider),
                      _ActionTile(
                        icon: Icons.upload_outlined,
                        title: context.tr('Restaurar de arquivo'),
                        subtitle: context.tr(
                          'Substitui os dados deste aparelho',
                        ),
                        onTap:
                            _restoring ||
                                _exporting ||
                                _testingRestore ||
                                state.busy
                            ? null
                            : _importLocal,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: palette.divider),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          context.tr(
                            'Cada backup carrega os metadados do cofre (parâmetros Argon2id e a chave mestra embrulhada) e o snapshot comprimido. Sem a senha ou a chave de recuperação, o arquivo é inútil — inclusive para nós.',
                          ),
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                            height: 1.55,
                          ),
                        ),
                      ),
                    ],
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

class _BackupHealthCard extends StatelessWidget {
  const _BackupHealthCard({
    required this.state,
    required this.testing,
    required this.testResult,
    required this.onTestRestore,
    required this.onRefresh,
  });

  final BackupState state;
  final bool testing;
  final BackupRestoreTestResult? testResult;
  final VoidCallback? onTestRestore;
  final VoidCallback? onRefresh;

  String _operationLabel(BuildContext context, String? operation) {
    return switch (operation) {
      'sync' => context.tr('Sincronização'),
      'backup' => context.tr('Backup'),
      'restore' => context.tr('Restauração'),
      'deleteAll' => context.tr('Exclusão total'),
      _ => context.tr('Nenhuma operação ainda'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final hasError = state.lastHealthError != null;
    final totalBytes = state.spaceSnapshotBytes + state.spaceDeltaBytes;
    return _SectionCard(
      title: context.tr('Saúde do backup'),
      subtitle: context.tr(
        'Última tentativa, último sucesso, espaço usado e teste de restauração seguro.',
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              _HealthFact(
                icon: Icons.schedule_outlined,
                label: context.tr('Última tentativa'),
                value: state.lastAttemptAt == null
                    ? context.tr('Nenhuma operação ainda')
                    : '${_operationLabel(context, state.lastHealthOperation)} • '
                          '${formatFullDate(state.lastAttemptAt!)}',
              ),
              _HealthFact(
                icon: Icons.check_circle_outline,
                label: context.tr('Último sucesso'),
                value: state.lastSuccessAt == null
                    ? context.tr('Nenhuma operação ainda')
                    : formatFullDate(state.lastSuccessAt!),
              ),
              _HealthFact(
                icon: Icons.cloud_outlined,
                label: context.tr('Espaço usado no Drive'),
                value:
                    '${formatBytes(totalBytes)} '
                    '(${formatBytes(state.spaceSnapshotBytes)} ${context.tr('em backups')}, '
                    '${formatBytes(state.spaceDeltaBytes)} ${context.tr('em deltas')})',
              ),
            ],
          ),
          if (hasError) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('backup-health-error'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer
                    .withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 17,
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      state.lastHealthError!,
                      style: context.texts.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (testResult != null) ...[
            const SizedBox(height: 10),
            Text(
              testResult!.message,
              key: const ValueKey('backup-restore-test-result'),
              style: context.texts.bodySmall?.copyWith(
                color: testResult!.success
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh, size: 17),
                label: Text(context.tr('Atualizar espaço usado')),
              ),
              FilledButton.icon(
                key: const ValueKey('backup-test-restore'),
                onPressed: testing ? null : onTestRestore,
                icon: testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_outlined, size: 18),
                label: Text(
                  testing
                      ? context.tr('Testando restauração…')
                      : context.tr('Testar restauração'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HealthFact extends StatelessWidget {
  const _HealthFact({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 360),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: palette.inkMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: context.texts.labelSmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(value, style: context.texts.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BackupHero extends StatelessWidget {
  const _BackupHero({
    required this.connected,
    required this.configured,
    required this.lastBackupAt,
    required this.lastSyncAt,
  });

  final bool connected;
  final bool configured;
  final DateTime? lastBackupAt;
  final DateTime? lastSyncAt;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [palette.highlight, palette.surface],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.divider),
            ),
            child: Icon(
              Icons.shield_outlined,
              size: 26,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Backup criptografado'),
                  style: context.texts.titleLarge?.copyWith(
                    fontFamily: 'Lora',
                    fontSize: 24,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  connected
                      ? context.tr(
                          'Sincronize com o Google Drive ou salve um arquivo.',
                        )
                      : configured
                      ? context.tr(
                          'Conecte o Google Drive ou use um arquivo local.',
                        )
                      : context.tr(
                          'Você pode usar backups locais agora mesmo.',
                        ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                if (lastBackupAt != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    context.tr(
                      'Último backup: {date}',
                      args: {'date': formatFullDate(lastBackupAt!)},
                    ),
                    style: context.texts.bodySmall?.copyWith(
                      fontSize: 11,
                      color: palette.inkMuted,
                    ),
                  ),
                ],
                if (lastSyncAt != null)
                  Text(
                    context.tr(
                      'Última sincronização: {date}',
                      args: {'date': formatFullDate(lastSyncAt!)},
                    ),
                    style: context.texts.bodySmall?.copyWith(
                      fontSize: 11,
                      color: palette.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.texts.titleMedium),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: context.texts.bodySmall?.copyWith(
              color: palette.inkMuted,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _RemoteBackupTile extends StatelessWidget {
  const _RemoteBackupTile({
    required this.file,
    required this.busy,
    required this.onRestore,
    required this.onDelete,
  });

  final DriveBackupFile file;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(Icons.description_outlined, size: 18, color: palette.inkMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium?.copyWith(fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  '${file.createdAt == null ? '' : formatFullDate(file.createdAt!)}'
                  '${file.createdAt == null ? '' : ' • '}${formatBytes(file.size)}',
                  style: context.texts.bodySmall?.copyWith(
                    fontSize: 11,
                    color: palette.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: context.tr('Restaurar'),
            onPressed: busy ? null : onRestore,
            icon: const Icon(Icons.settings_backup_restore, size: 18),
          ),
          IconButton(
            tooltip: context.tr('Apagar'),
            onPressed: busy ? null : onDelete,
            icon: const Icon(Icons.delete_outline, size: 18),
          ),
        ],
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 18, color: palette.inkMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.texts.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: palette.inkMuted),
          ],
        ),
      ),
    );
  }
}

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({
    required this.message,
    this.error = false,
    required this.onDismiss,
  });

  final String message;
  final bool error;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final scheme = Theme.of(context).colorScheme;
    final background = error
        ? scheme.errorContainer.withValues(alpha: 0.45)
        : palette.highlight;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: error ? scheme.error.withValues(alpha: 0.35) : palette.divider,
        ),
      ),
      child: Row(
        children: [
          Icon(
            error ? Icons.error_outline : Icons.check_circle_outline,
            size: 17,
            color: error ? scheme.error : scheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: context.texts.bodySmall?.copyWith(
                color: error ? scheme.onErrorContainer : palette.ink,
                height: 1.4,
              ),
            ),
          ),
          IconButton(
            onPressed: onDismiss,
            icon: const Icon(Icons.close, size: 15),
            tooltip: context.tr('Fechar'),
          ),
        ],
      ),
    );
  }
}

class _DriveSetupHint extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(
            'Este build não tem os IDs OAuth do Google Cloud. O backup local já funciona; para ativar o Drive, configure:',
          ),
          style: context.texts.bodySmall?.copyWith(
            color: palette.inkMuted,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.surfaceMuted,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.divider),
          ),
          child: const SelectableText(
            'flutter run \\\n'
            '  --dart-define=GOOGLE_WEB_CLIENT_ID=... \\\n'
            '  --dart-define=GOOGLE_ANDROID_CLIENT_ID=... \\\n'
            '  --dart-define=GOOGLE_IOS_CLIENT_ID=... \\\n'
            '  --dart-define=GOOGLE_MACOS_CLIENT_ID=... \\\n'
            '  --dart-define=GOOGLE_DESKTOP_CLIENT_ID=... \\\n'
            '  --dart-define=GOOGLE_DESKTOP_CLIENT_SECRET=...',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              height: 1.6,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Passo a passo em docs/GOOGLE_DRIVE_SETUP.md.',
          style: context.texts.bodySmall?.copyWith(
            fontSize: 11,
            color: palette.inkMuted,
          ),
        ),
      ],
    );
  }
}

class _RestoreCredentials {
  const _RestoreCredentials({this.password, this.recoveryKey});

  final String? password;
  final String? recoveryKey;
}

class _RestoreCredentialsDialog extends StatefulWidget {
  const _RestoreCredentialsDialog();

  @override
  State<_RestoreCredentialsDialog> createState() =>
      _RestoreCredentialsDialogState();
}

class _RestoreCredentialsDialogState extends State<_RestoreCredentialsDialog> {
  final _secret = TextEditingController();
  bool _useRecovery = false;

  @override
  void dispose() {
    _secret.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _secret.text.trim();
    if (value.isEmpty) {
      return;
    }
    Navigator.of(context).pop(
      _RestoreCredentials(
        password: _useRecovery ? null : value,
        recoveryKey: _useRecovery ? value : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr('Backup de outro cofre')),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr(
                'Informe a senha desse backup ou a chave de recuperação que o acompanha.',
              ),
              style: context.texts.bodyMedium?.copyWith(
                color: context.palette.inkMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 14),
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(value: false, label: Text(context.tr('Senha'))),
                ButtonSegment(
                  value: true,
                  label: Text(context.tr('Chave de recuperação')),
                ),
              ],
              selected: {_useRecovery},
              onSelectionChanged: (selection) =>
                  setState(() => _useRecovery = selection.first),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _secret,
              autofocus: true,
              obscureText: !_useRecovery,
              maxLines: _useRecovery ? 3 : 1,
              minLines: 1,
              style: _useRecovery
                  ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
                  : null,
              decoration: InputDecoration(
                labelText: _useRecovery
                    ? context.tr('Chave de recuperação')
                    : context.tr('Senha do cofre'),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(onPressed: _submit, child: Text(context.tr('Continuar'))),
      ],
    );
  }
}

class _RestoreCancelled implements Exception {
  const _RestoreCancelled();
}
