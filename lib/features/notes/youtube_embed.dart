import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../widgets/dialogs.dart';
import 'youtube_player_view.dart';

const String youtubeEmbedType = 'youtube';

final RegExp _videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// Extracts a YouTube video id from the common URL formats.
String? youtubeVideoId(String raw) {
  final value = raw.trim();
  if (_videoIdPattern.hasMatch(value)) {
    return value;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasAuthority) {
    return null;
  }
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  if (host == 'youtu.be') {
    final id = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
    return _videoIdPattern.hasMatch(id) ? id : null;
  }
  if (host != 'youtube.com' &&
      host != 'm.youtube.com' &&
      host != 'music.youtube.com' &&
      host != 'youtube-nocookie.com') {
    return null;
  }
  final queryId = uri.queryParameters['v'];
  if (queryId != null && _videoIdPattern.hasMatch(queryId)) {
    return queryId;
  }
  if (uri.pathSegments.length >= 2) {
    final prefix = uri.pathSegments[0];
    if (prefix == 'embed' ||
        prefix == 'shorts' ||
        prefix == 'live' ||
        prefix == 'v') {
      final id = uri.pathSegments[1];
      return _videoIdPattern.hasMatch(id) ? id : null;
    }
  }
  return null;
}

class YoutubeEmbedBuilder extends EmbedBuilder {
  const YoutubeEmbedBuilder();

  @override
  String get key => youtubeEmbedType;

  @override
  bool get expanded => true;

  @override
  String toPlainText(dynamic node) {
    final id = node.value.data as String? ?? '';
    return 'https://youtu.be/$id';
  }

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final id = embedContext.node.value.data as String? ?? '';
    return _YoutubeCard(videoId: id);
  }
}

class _YoutubeCard extends StatelessWidget {
  const _YoutubeCard({required this.videoId});

  final String videoId;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    if (!_videoIdPattern.hasMatch(videoId)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Material(
            color: palette.surfaceMuted,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(
                    Icons.smart_display_outlined,
                    size: 20,
                    color: palette.inkMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('Link do YouTube inválido.'),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Material(
          color: palette.surfaceMuted,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => showYoutubePlayerDialog(context, videoId),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // No network thumbnail before the user opens the video:
                  // requesting the external image host would reveal the video
                  // id and the user's IP to Google just by opening a note. The
                  // embedded player is only loaded after the card is tapped.
                  ColoredBox(
                    color: palette.ink,
                    child: Center(
                      child: Icon(
                        Icons.smart_display_outlined,
                        size: 42,
                        color: palette.surface,
                      ),
                    ),
                  ),
                  ColoredBox(color: Colors.black.withValues(alpha: 0.22)),
                  Center(
                    child: Container(
                      width: 58,
                      height: 58,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 38,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 10,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'YouTube',
                        style: context.texts.bodySmall?.copyWith(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showInsertYoutubeDialog(
  BuildContext context,
  QuillController controller,
) async {
  final value = await showTextPromptDialog(
    context,
    title: context.tr('Inserir vídeo do YouTube'),
    label: context.tr('Link do vídeo'),
    hint: 'https://www.youtube.com/watch?v=...',
    confirmLabel: context.tr('Inserir'),
  );
  if (value == null || !context.mounted) {
    return;
  }
  final id = youtubeVideoId(value);
  if (id == null) {
    showAppSnack(context, context.tr('Link do YouTube inválido.'), error: true);
    return;
  }
  final selection = controller.selection;
  final maxIndex = controller.document.length;
  final rawIndex = selection.isValid ? selection.start : maxIndex;
  final index = rawIndex < 0 ? 0 : (rawIndex > maxIndex ? maxIndex : rawIndex);
  final rawLength = selection.isValid && !selection.isCollapsed
      ? selection.end - selection.start
      : 0;
  final length = rawLength < 0
      ? 0
      : (index + rawLength > maxIndex ? maxIndex - index : rawLength);
  controller.replaceText(
    index,
    length,
    BlockEmbed(youtubeEmbedType, id),
    TextSelection.collapsed(offset: index + 1),
  );
}

Future<void> showYoutubePlayerDialog(
  BuildContext context,
  String videoId,
) async {
  if (!_videoIdPattern.hasMatch(videoId)) {
    showAppSnack(context, context.tr('Link do YouTube inválido.'), error: true);
    return;
  }
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => _YoutubePlayerDialog(videoId: videoId),
    );
    return;
  }
  final uri = Uri.https('www.youtube.com', '/watch', {'v': videoId});
  final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!opened && context.mounted) {
    showAppSnack(
      context,
      context.tr('Não foi possível abrir o vídeo.'),
      error: true,
    );
  }
}

class _YoutubePlayerDialog extends StatelessWidget {
  const _YoutubePlayerDialog({required this.videoId});

  final String videoId;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 700),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
              color: palette.surface,
              child: Row(
                children: [
                  Icon(
                    Icons.smart_display_outlined,
                    size: 18,
                    color: palette.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('Vídeo do YouTube'),
                      style: context.texts.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Fechar'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: YoutubePlayerView(videoId: videoId),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
