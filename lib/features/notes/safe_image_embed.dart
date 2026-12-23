import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../services/external_image_service.dart';
import 'attachment_viewer.dart';

/// Image embed builder that only renders locally embedded `data:image/...`
/// payloads. Remote URLs and local file paths are shown as safe placeholders;
/// remote downloads require an explicit user action.
class SafeImageEmbedBuilder extends EmbedBuilder {
  const SafeImageEmbedBuilder({this.downloadImage});

  final Future<String> Function(String source)? downloadImage;

  @override
  String get key => BlockEmbed.imageType;

  @override
  String toPlainText(dynamic node) => AppStrings.tr('[imagem bloqueada]');

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final rawValue = embedContext.node.value.data;
    final source = rawValue is String ? rawValue.trim() : '';
    if (source.isNotEmpty && isEmbeddedImageData(source)) {
      return _EmbeddedImage(source: source);
    }

    final parsed = Uri.tryParse(source);
    final isHttp =
        parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.host.isNotEmpty;
    final canDownload =
        isHttp && !embedContext.readOnly && downloadImage != null;
    final label = isHttp
        ? AppStrings.tr('Imagem externa bloqueada')
        : AppStrings.tr('Imagem local bloqueada');
    return _BlockedImagePlaceholder(
      label: label,
      download: canDownload
          ? () async {
              final dataUri = await downloadImage!(source);
              if (!isEmbeddedImageData(dataUri)) {
                throw const ExternalImageException(
                  'Formato de imagem inválido.',
                );
              }
              try {
                final offset = embedContext.node.documentOffset;
                embedContext.controller.replaceText(
                  offset,
                  1,
                  BlockEmbed.image(dataUri),
                  TextSelection.collapsed(offset: offset + 1),
                );
              } catch (_) {
                // The editor controller may have been replaced or disposed
                // while the remote image download was in flight.
              }
            }
          : null,
    );
  }
}

/// Decodes the embedded image once per source instead of on every rebuild.
/// Keeping the same [Uint8List] identity also preserves Flutter's image cache.
class _EmbeddedImage extends StatefulWidget {
  const _EmbeddedImage({required this.source});

  final String source;

  @override
  State<_EmbeddedImage> createState() => _EmbeddedImageState();
}

class _EmbeddedImageState extends State<_EmbeddedImage> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = decodeEmbeddedImageData(widget.source);
  }

  @override
  void didUpdateWidget(_EmbeddedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _bytes = decodeEmbeddedImageData(widget.source);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null || bytes.isEmpty) {
      return _BlockedImagePlaceholder(
        label: AppStrings.tr('Imagem incorporada inválida'),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: GestureDetector(
        key: const ValueKey('inline-image-open'),
        behavior: HitTestBehavior.opaque,
        onTap: () => showImageBytesViewer(context, bytes),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Image.memory(
            bytes,
            semanticLabel: context.tr('Imagem da nota'),
            cacheWidth: 1600,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) =>
                _BlockedImagePlaceholder(
                  label: AppStrings.tr('Imagem incorporada inválida'),
                ),
          ),
        ),
      ),
    );
  }
}

class _BlockedImagePlaceholder extends StatefulWidget {
  const _BlockedImagePlaceholder({required this.label, this.download});

  final String label;
  final Future<void> Function()? download;

  @override
  State<_BlockedImagePlaceholder> createState() =>
      _BlockedImagePlaceholderState();
}

class _BlockedImagePlaceholderState extends State<_BlockedImagePlaceholder> {
  bool _busy = false;
  String? _error;

  Future<void> _download() async {
    final action = widget.download;
    if (action == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
      return;
    }
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.image_not_supported_outlined,
            size: 16,
            color: palette.inkMuted,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.label,
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: context.texts.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
          if (widget.download != null) ...[
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('blocked-image-download'),
              onPressed: _busy ? null : _download,
              child: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(context.tr('Baixar imagem')),
            ),
          ],
        ],
      ),
    );
  }
}
