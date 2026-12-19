import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// On the web, use a direct YouTube embed iframe instead of the
/// youtube_player_iframe package, which relies on an inline `srcdoc` script
/// blocked by the app's CSP.
class YoutubePlayerView extends StatefulWidget {
  const YoutubePlayerView({super.key, required this.videoId});

  final String videoId;

  @override
  State<YoutubePlayerView> createState() => _YoutubePlayerViewState();
}

class _YoutubePlayerViewState extends State<YoutubePlayerView> {
  static int _nextViewId = 0;
  late final String _viewType;

  @override
  void initState() {
    super.initState();
    final viewType = 'forevernote-youtube-${_nextViewId++}';
    final videoId = Uri.encodeComponent(widget.videoId);
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) {
      final iframe = web.HTMLIFrameElement()
        ..src =
            'https://www.youtube-nocookie.com/embed/$videoId?autoplay=1&rel=0';
      iframe.setAttribute(
        'style',
        'border:0;width:100%;height:100%;background:#000;',
      );
      iframe.setAttribute(
        'allow',
        'accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; fullscreen',
      );
      iframe.setAttribute('allowfullscreen', 'true');
      iframe.setAttribute('referrerpolicy', 'strict-origin-when-cross-origin');
      iframe.setAttribute('title', 'YouTube');
      return iframe;
    });
    _viewType = viewType;
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
