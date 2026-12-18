import 'dart:typed_data';

import '../../data/models/cloud_sync_models.dart';

/// Fixed diagnostic values only. Never persist a Graph URL, response message,
/// request header, filename, or provider string.
enum CloudSyncRequestStep {
  connect, folderRead, folderCreate, metadata, download, upload,
  uploadSession, uploadChunk, directoryList, remove,
}

enum SafeGraphError {
  badRequest, invalidRequest, invalidArgument, notSupported,
  nameAlreadyExists, itemNotFound, accessDenied, quotaLimitReached,
}

/// Error thrown by cloud sync transports (OneDrive / WebDAV).
class CloudSyncTransportException implements Exception {
  const CloudSyncTransportException(
    this.message, {
    this.statusCode,
    this.isAuthError = false,
    this.isConflict = false,
    this.isNotFound = false,
    this.step,
    this.graphError,
  });

  final String message;
  final int? statusCode;
  final bool isAuthError;
  final bool isConflict;
  final bool isNotFound;
  final CloudSyncRequestStep? step;
  final SafeGraphError? graphError;

  @override
  String toString() => message;
}

class RemoteObject {
  const RemoteObject({
    required this.bytes,
    this.eTag,
    this.lastModified,
  });

  final Uint8List bytes;
  final String? eTag;
  final DateTime? lastModified;
}

class RemoteFileEntry {
  const RemoteFileEntry({
    required this.name,
    required this.relativePath,
    this.isDirectory = false,
    this.sizeBytes = 0,
    this.eTag,
    this.lastModified,
  });

  final String name;
  final String relativePath;
  final bool isDirectory;
  final int sizeBytes;
  final String? eTag;
  final DateTime? lastModified;
}

/// Unified storage backend abstraction implemented by both [OneDriveTransport]
/// and [WebDavTransport].
abstract class CloudSyncTransport {
  String get backendDisplayName;

  /// Verifies credentials and ensures the sync root folder is reachable.
  Future<CloudAccountInfo> testConnection();

  /// Ensures the remote directory path (relative to sync root) exists.
  Future<void> ensureDirectory(String relativeDirPath);

  /// Downloads a file relative to the sync root, returning `null` if missing.
  Future<RemoteObject?> getFile(String relativePath);

  /// Uploads a file relative to the sync root and returns its new ETag if any.
  ///
  /// When [ifMatchETag] is supplied and supported by the server, a concurrent
  /// modification results in a [CloudSyncTransportException] with
  /// `isConflict == true` (HTTP 412).
  Future<String?> putFile(
    String relativePath,
    Uint8List bytes, {
    String? contentType,
    String? ifMatchETag,
    bool ifAbsent = false,
  });

  /// Deletes a file relative to the sync root (missing files are ignored).
  Future<void> deleteFile(String relativePath);

  /// Lists immediate children under [relativeDirPath] (empty list if missing).
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath);

  /// Sanitizes secrets before surfacing transport errors to logs or UI.
  static String redactError(Object error) {
    return error
        .toString()
        .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*'), 'Bearer ***')
        .replaceAll(RegExp(r'Basic\s+[A-Za-z0-9+/=]+'), 'Basic ***')
        .replaceAllMapped(
          RegExp(r'(https?://)([^/@\s:]+):([^/@\s]+)@', caseSensitive: false),
          (m) => '${m.group(1)}***:***@',
        )
        .replaceAllMapped(
          RegExp(
            r'([?&]|^)(access_token|refresh_token|password|client_secret|code)=[^&\s]+',
            caseSensitive: false,
          ),
          (m) => '${m.group(1)}${m.group(2)}=***',
        )
        .replaceAllMapped(
          RegExp(
            r'("(?:access_token|refresh_token|password|client_secret)"\s*:\s*")[^"]*(")',
            caseSensitive: false,
          ),
          (m) => '${m.group(1)}***${m.group(2)}',
        );
  }
}
