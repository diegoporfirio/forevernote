import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';

typedef DroppedFilesCallback = Future<void> Function(List<XFile> files);

/// Drop target for file attachments. Native platforms do not receive HTML
/// drag-and-drop events here, so this is a pass-through; the web
/// implementation listens for files dropped from the browser.
class FileDropRegion extends StatelessWidget {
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
  Widget build(BuildContext context) => child;
}
