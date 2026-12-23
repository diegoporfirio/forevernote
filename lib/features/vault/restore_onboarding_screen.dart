import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../services/backup/google_drive_service.dart';
import '../../services/backup/snapshot_file.dart';
import '../../widgets/app_logo.dart';
import '../../widgets/dialogs.dart';
import '../backup/widgets/google_sign_in_button.dart';
import '../vault/vault_widgets.dart';

/// Restoration on a new device, before a local vault exists.
///
/// The `.fnec` file carries the vault metadata, so the password (or the
/// recovery key) is enough to open the backup and adopt the vault.
class RestoreOnboardingScreen extends ConsumerStatefulWidget {
  const RestoreOnboardingScreen({super.key});

  @override
  ConsumerState<RestoreOnboardingScreen> createState() =>
      _RestoreOnboardingScreenState();
}

class _RestoreOnboardingScreenState
    extends ConsumerState<RestoreOnboardingScreen> {
  Uint8List? _bytes;
  String? _sourceName;
  VaultMetadataPreview? _preview;
  bool _useRecovery = false;
  bool _busy = false;
  String? _error;
  final _secret = TextEditingController();

  @override
  void dispose() {
    _secret.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    if (_busy) {
      return;
    }
    final group = XTypeGroup(
      label: AppStrings.tr('Backup ForeverNote'),
      extensions: ['fnec'],
      mimeTypes: ['application/octet-stream'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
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
      if (!mounted) {
        return;
      }
      _acceptBytes(bytes, file.name);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Falha ao ler o arquivo: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _downloadFromDrive(DriveBackupFile file) async {
    if (_busy) {
      return;
    }
    if (file.size > SnapshotFile.defaultMaxDecodedBytes) {
      setState(
        () => _error = AppStrings.tr(
          'O backup excede o limite de tamanho permitido ({size} bytes).',
          args: {'size': SnapshotFile.defaultMaxDecodedBytes},
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await ref
          .read(backupControllerProvider.notifier)
          .downloadBackup(file.id);
      _acceptBytes(bytes, file.name);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Falha ao baixar: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _acceptBytes(Uint8List bytes, String name) {
    if (!mounted) {
      return;
    }
    try {
      final parsed = SnapshotFile.parse(bytes);
      setState(() {
        _bytes = bytes;
        _sourceName = name;
        _preview = VaultMetadataPreview(
          vaultId: parsed.metadata.vaultId,
          createdAt: parsed.metadata.createdAt,
          size: bytes.length,
        );
        _error = null;
      });
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Future<void> _restore() async {
    if (_busy) {
      return;
    }
    final bytes = _bytes;
    if (bytes == null) {
      return;
    }
    if (_secret.text.trim().isEmpty) {
      setState(
        () => _error = AppStrings.tr(
          'Informe a senha ou a chave de recuperação.',
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(backupControllerProvider.notifier)
          .restoreBytes(
            bytes: bytes,
            password: _useRecovery ? null : _secret.text,
            recoveryKey: _useRecovery ? _secret.text : null,
            // First-vault onboarding (no existing user data to lose beyond
            // the seeded welcome content), so a selective export is an
            // acceptable restore source here.
            allowPartial: true,
            // A new device restoring the cloud snapshot must still merge the
            // deltas captured after that snapshot on its first sync.
            syncWithCloud: true,
          );
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Backup restaurado. Bem-vindo de volta!'),
        );
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível restaurar: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final drive = ref.watch(googleDriveServiceProvider);
    final backup = ref.watch(backupControllerProvider);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
          tooltip: context.tr('Voltar'),
        ),
        title: Text(
          context.tr('Restaurar backup'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 40),
              children: [
                const AppLogo(markSize: 40, fontSize: 23, showTagline: true),
                const SizedBox(height: 26),
                Text(
                  context.tr('Traga seu cofre de volta'),
                  style: context.texts.displaySmall?.copyWith(
                    fontFamily: 'Lora',
                    fontSize: 32,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  context.tr(
                    'Escolha um backup .fnec ou baixe direto do Google Drive. O arquivo já contém os metadados necessários; sua senha ou chave de recuperação abre o restante.',
                  ),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                    height: 1.55,
                  ),
                ),
                const SizedBox(height: 22),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: palette.divider),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.folder_open_outlined,
                            size: 19,
                            color: palette.inkMuted,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              context.tr('Backup em arquivo'),
                              style: context.texts.titleSmall,
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _busy ? null : _pickFile,
                            child: Text(context.tr('Escolher .fnec')),
                          ),
                        ],
                      ),
                      if (_sourceName != null && _preview != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: palette.surfaceMuted,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            context.tr(
                              '{name}\n{size} • cofre {vault}…',
                              args: {
                                'name': _sourceName!,
                                'size': formatBytes(_preview!.size),
                                'vault': _preview!.vaultId.length > 8
                                    ? _preview!.vaultId.substring(0, 8)
                                    : _preview!.vaultId,
                              },
                            ),
                            style: context.texts.bodySmall?.copyWith(
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (drive.isConfigured) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: palette.divider),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.cloud_outlined,
                              size: 19,
                              color: palette.inkMuted,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                context.tr('Google Drive'),
                                style: context.texts.titleSmall,
                              ),
                            ),
                            if (!backup.connected)
                              googleSignInButton(
                                onPressed: backup.busy
                                    ? () {}
                                    : () => ref
                                          .read(
                                            backupControllerProvider.notifier,
                                          )
                                          .connect(),
                                label: context.tr('Conectar'),
                              )
                            else
                              OutlinedButton(
                                onPressed: backup.busy
                                    ? null
                                    : () => ref
                                          .read(
                                            backupControllerProvider.notifier,
                                          )
                                          .refresh(),
                                child: Text(context.tr('Atualizar')),
                              ),
                          ],
                        ),
                        if (backup.busy)
                          const Padding(
                            padding: EdgeInsets.only(top: 10),
                            child: LinearProgressIndicator(minHeight: 2),
                          ),
                        if (backup.connected) ...[
                          const SizedBox(height: 8),
                          if (backup.backups.isEmpty)
                            Text(
                              context.tr(
                                'Nenhum backup encontrado nessa conta.',
                              ),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            )
                          else
                            for (final file in backup.backups.take(6))
                              Material(
                                color: Colors.transparent,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.description_outlined,
                                    size: 18,
                                    color: palette.inkMuted,
                                  ),
                                  title: Text(
                                    file.name,
                                    style: context.texts.bodySmall,
                                  ),
                                  subtitle: Text(
                                    '${file.createdAt == null ? '' : formatFullDate(file.createdAt!)}'
                                    '${file.createdAt == null ? '' : ' • '}${formatBytes(file.size)}',
                                    style: context.texts.bodySmall?.copyWith(
                                      fontSize: 10.5,
                                      color: palette.inkMuted,
                                    ),
                                  ),
                                  trailing: IconButton(
                                    tooltip: context.tr('Baixar e usar'),
                                    onPressed: _busy
                                        ? null
                                        : () => _downloadFromDrive(file),
                                    icon: const Icon(
                                      Icons.download_outlined,
                                      size: 18,
                                    ),
                                  ),
                                ),
                              ),
                        ],
                      ],
                    ),
                  ),
                ],
                if (_error != null || backup.error != null) ...[
                  const SizedBox(height: 14),
                  VaultErrorBanner(message: _error ?? backup.error!),
                ],
                if (_bytes != null) ...[
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: palette.divider),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          context.tr('Abra o cofre'),
                          style: context.texts.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          context.tr(
                            'Use a senha ou a chave de recuperação deste backup.',
                          ),
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SegmentedButton<bool>(
                          segments: [
                            ButtonSegment(
                              value: false,
                              label: Text(context.tr('Senha')),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text(context.tr('Chave de recuperação')),
                            ),
                          ],
                          selected: {_useRecovery},
                          onSelectionChanged: _busy
                              ? null
                              : (selection) => setState(() {
                                  // Clear the shared secret field when switching
                                  // modes so a typed masked password is never
                                  // revealed in plaintext in recovery mode.
                                  if (_useRecovery != selection.first) {
                                    _secret.clear();
                                  }
                                  _useRecovery = selection.first;
                                }),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _secret,
                          enabled: !_busy,
                          obscureText: !_useRecovery,
                          maxLines: _useRecovery ? 3 : 1,
                          minLines: 1,
                          style: _useRecovery
                              ? const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                )
                              : null,
                          decoration: InputDecoration(
                            labelText: _useRecovery
                                ? context.tr('Chave de recuperação')
                                : context.tr('Senha do cofre'),
                          ),
                          onSubmitted: (_) => _restore(),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _busy ? null : _restore,
                          icon: _busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.lock_open_outlined, size: 18),
                          label: Text(
                            _busy
                                ? context.tr('Restaurando…')
                                : context.tr('Restaurar este backup'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class VaultMetadataPreview {
  const VaultMetadataPreview({
    required this.vaultId,
    required this.createdAt,
    required this.size,
  });

  final String vaultId;
  final DateTime createdAt;
  final int size;
}
