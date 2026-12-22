import 'dart:async';
import 'dart:js_interop';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import '../../l10n/app_strings.dart';

typedef DroppedFilesCallback = Future<void> Function(List<XFile> files);

/// Web drop target that accepts files dragged from the operating system or
/// another browser window and forwards them as [XFile]s.
class FileDropRegion extends StatefulWidget {
  const FileDropRegion({
    super.key,
    required this.child,
    required this.enabled,
    required this.onFilesDropped,
  });

  final Widget child;
  final bool enabled;
  final DroppedFilesCallback onFilesDropped;

  @override
  State<FileDropRegion> createState() => _FileDropRegionState();
}

class _FileDropRegionState extends State<FileDropRegion> {
  bool _started = false;
  bool _dragging = false;
  int _dragDepth = 0;
  late final web.EventListener _onDragEnter;
  late final web.EventListener _onDragOver;
  late final web.EventListener _onDragLeave;
  late final web.EventListener _onDrop;

  @override
  void initState() {
    super.initState();
    _onDragEnter = ((web.Event event) => _handleDragEnter(event)).toJS;
    _onDragOver = ((web.Event event) => _handleDragOver(event)).toJS;
    _onDragLeave = ((web.Event event) => _handleDragLeave(event)).toJS;
    _onDrop = ((web.Event event) => _handleDrop(event)).toJS;
    if (widget.enabled) {
      _start();
    }
  }

  @override
  void didUpdateWidget(covariant FileDropRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      if (widget.enabled) {
        _start();
      } else {
        _stop();
      }
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _start() {
    if (_started) {
      return;
    }
    _started = true;
    web.document.addEventListener('dragenter', _onDragEnter);
    web.document.addEventListener('dragover', _onDragOver);
    web.document.addEventListener('dragleave', _onDragLeave);
    web.document.addEventListener('drop', _onDrop);
  }

  void _stop() {
    if (!_started) {
      return;
    }
    _started = false;
    web.document.removeEventListener('dragenter', _onDragEnter);
    web.document.removeEventListener('dragover', _onDragOver);
    web.document.removeEventListener('dragleave', _onDragLeave);
    web.document.removeEventListener('drop', _onDrop);
    _dragDepth = 0;
    _dragging = false;
  }

  static bool _hasFiles(web.DataTransfer? transfer) {
    if (transfer == null) {
      return false;
    }
    final types = transfer.types;
    for (var index = 0; index < types.length; index++) {
      if (types[index].toDart == 'Files') {
        return true;
      }
    }
    return false;
  }

  void _setDragging(bool active) {
    if (_dragging == active || !mounted) {
      return;
    }
    setState(() => _dragging = active);
  }

  void _handleDragEnter(web.Event event) {
    if (!widget.enabled) {
      return;
    }
    final drag = event as web.DragEvent;
    if (!_hasFiles(drag.dataTransfer)) {
      return;
    }
    event.preventDefault();
    _dragDepth++;
    _setDragging(true);
  }

  void _handleDragOver(web.Event event) {
    if (!widget.enabled) {
      return;
    }
    final drag = event as web.DragEvent;
    final transfer = drag.dataTransfer;
    if (!_hasFiles(transfer)) {
      return;
    }
    event.preventDefault();
    transfer?.dropEffect = 'copy';
  }

  void _handleDragLeave(web.Event event) {
    if (!_dragging) {
      return;
    }
    if (_dragDepth > 0) {
      _dragDepth--;
    }
    if (_dragDepth == 0) {
      _setDragging(false);
    }
  }

  void _handleDrop(web.Event event) {
    if (!widget.enabled) {
      return;
    }
    final drag = event as web.DragEvent;
    final transfer = drag.dataTransfer;
    _dragDepth = 0;
    _setDragging(false);
    if (transfer == null || transfer.files.length == 0) {
      return;
    }
    event.preventDefault();

    final files = <XFile>[];
    final urls = <String>[];
    final dropped = transfer.files;
    for (var index = 0; index < dropped.length; index++) {
      final file = dropped.item(index);
      if (file == null) {
        continue;
      }
      final url = web.URL.createObjectURL(file);
      urls.add(url);
      files.add(
        XFile(
          url,
          name: file.name,
          mimeType: file.type.isEmpty ? null : file.type,
          length: file.size,
          lastModified: DateTime.fromMillisecondsSinceEpoch(file.lastModified),
        ),
      );
    }
    if (files.isEmpty) {
      return;
    }
    unawaited(
      widget.onFilesDropped(files).whenComplete(() {
        for (final url in urls) {
          web.URL.revokeObjectURL(url);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_dragging)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface
                      .withValues(alpha: 0.94),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  ),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.file_download_outlined,
                        size: 42,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        context.tr('Solte os arquivos para anexar à nota'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
