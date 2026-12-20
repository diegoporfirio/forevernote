import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A resolved security-scoped folder access on macOS.
class FolderAccess {
  const FolderAccess({
    required this.path,
    required this.bookmark,
    required this.service,
  });

  final String path;
  final String bookmark;
  final FolderBookmarkService service;

  Future<void> release() => service.stopAccess(bookmark);
}

/// Persists and resolves macOS security-scoped bookmarks for folder backups.
///
/// On other platforms these methods are no-ops, and callers keep using the
/// stored folder path directly.
class FolderBookmarkService {
  const FolderBookmarkService();

  static const MethodChannel _channel = MethodChannel(
    'forevernote/folder_bookmark',
  );

  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Future<String?> createBookmark(String path) async {
    if (!isSupported) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>('createBookmark', {
        'path': path,
      });
    } on MissingPluginException {
      return null;
    } on Object {
      return null;
    }
  }

  Future<FolderAccess?> startAccess(String? bookmark) async {
    if (bookmark == null || bookmark.trim().isEmpty || !isSupported) {
      return null;
    }
    try {
      final path = await _channel.invokeMethod<String>('startAccess', {
        'bookmark': bookmark,
      });
      if (path == null || path.isEmpty) {
        return null;
      }
      return FolderAccess(path: path, bookmark: bookmark, service: this);
    } on MissingPluginException {
      return null;
    } on Object {
      return null;
    }
  }

  Future<void> stopAccess(String bookmark) async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopAccess', {'bookmark': bookmark});
    } on Object {
      // Releasing access is best effort.
    }
  }
}
