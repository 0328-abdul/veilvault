import 'file_digest.dart';
import '../vault/cache_maintenance.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;


class GoogleAuthClient extends http.BaseClient {
  final GoogleSignInAccount _account;
  final http.Client _client = http.Client();

  GoogleAuthClient(this._account);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final headers = await _account.authHeaders;
    request.headers.addAll(headers);
    return _client.send(request);
  }
}

abstract interface class BackupSource {
  Future<List<drive.File>> listEncryptedBackups();
  Future<void> downloadEncryptedFile({required String fileId, required File destinationFile});
}

class DriveService implements BackupSource {
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: [
      drive.DriveApi.driveAppdataScope,
    ],
  );

  GoogleSignInAccount? _currentUser;
  drive.DriveApi? _driveApi;

  GoogleSignInAccount? get currentUser => _currentUser;
  bool get isSignedIn => _currentUser != null;

  Future<T> _withRetry<T>(Future<T> Function() action, {int maxAttempts = 3}) async {
    int attempts = 0;
    while (true) {
      try {
        attempts++;
        return await action();
      } catch (e) {
        if (attempts >= maxAttempts) rethrow;
        await Future.delayed(Duration(seconds: attempts * 2));
      }
    }
  }

  /// Attempts silent sign-in on app startup/session init to restore previous Google Drive session seamlessly.
  Future<bool> signInSilently() async {
    try {
      _currentUser = await _googleSignIn.signInSilently();
      if (_currentUser == null) return false;

      final authenticateClient = GoogleAuthClient(_currentUser!);
      _driveApi = drive.DriveApi(authenticateClient);

      return true;
    } catch (e) {
      return false;
    }
  }

  /// Signs in the user with Google OAuth 2.0.
  Future<bool> signIn() async {
    try {
      _currentUser = await _googleSignIn.signIn();
      if (_currentUser == null) return false;

      final authenticateClient = GoogleAuthClient(_currentUser!);
      _driveApi = drive.DriveApi(authenticateClient);

      return true;
    } catch (e) {
      rethrow;
    }
  }

  /// Signs out from Google Account.
  Future<void> signOut() async {
    await _googleSignIn.signOut();
    _currentUser = null;
    _driveApi = null;
    await CacheMaintenance.bestEffort(() async {
      await CacheMaintenance.trimDownloads(await getTemporaryDirectory(), budget: 0);
    });
  }

  static const indexName = 'vault.index.v2';
  static bool isIndex(String? name) => name == indexName || name == 'vault.db';

  Future<drive.File> uploadEncryptedFile(File file, {String? name, String? replaceId}) async {
    final api = _driveApi;
    if (api == null) throw StateError('Drive disconnected');
    return _withRetry(() async {
      final media = drive.Media(file.openRead(), await file.length());
      const fields = 'id,name,size,sha256Checksum,modifiedTime';
      if (replaceId != null) {
        return api.files.update(drive.File(), replaceId, uploadMedia: media, $fields: fields);
      }
      final item = drive.File()
        ..name = name ?? file.uri.pathSegments.last
        ..parents = ['appDataFolder'];
      return api.files.create(item, uploadMedia: media, $fields: fields);
    });
  }

  /// Lists all encrypted backups present in the Google Drive appDataFolder with full pagination support.
  @override
  Future<List<drive.File>> listEncryptedBackups() async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    final List<drive.File> allFiles = [];
    String? pageToken;

    do {
      final fileList = await _withRetry(() => _driveApi!.files.list(
        spaces: 'appDataFolder',
        q: 'trashed = false',
        $fields: 'nextPageToken, files(id, name, size, createdTime, modifiedTime, sha256Checksum)',
        pageToken: pageToken,
        pageSize: 500,
      ));

      if (fileList.files != null) {
        allFiles.addAll(fileList.files!);
      }
      pageToken = fileList.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    return allFiles;
  }

  final _downloading = <String>{};
  @override
  Future<void> downloadEncryptedFile({
    required String fileId,
    required File destinationFile,
  }) => _download(fileId, destinationFile, null);

  Future<void> downloadListed(drive.File entry, File destination) =>
      _download(entry.id!, destination,
          entry.size != null && entry.sha256Checksum != null ? entry : null);

  Future<void> _download(String fileId, File destinationFile, drive.File? listed) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    final api = _driveApi!;
    final account = _currentUser!.id;
    if (!_downloading.add(fileId)) throw StateError('Download already active');
    try {
      final info = listed ?? await _withRetry<drive.File>(() async => (await api.files.get(fileId,
          $fields: 'name,size,sha256Checksum')) as drive.File);
      final size = int.parse(info.size!);
      final digest = info.sha256Checksum;
      final resumable = digest != null && info.name != 'vault.db';
      final root = await getTemporaryDirectory();
      final key = sha256.convert(utf8.encode('$account/$fileId/$digest'));
      final part = File('${root.path}/$key.vvpart');
      if (!CacheMaintenance.beginDownload(part)) throw StateError('Download already active');
      try {
        await _withRetry(() async {
          if (_currentUser?.id != account) throw StateError('Account changed');
          final offset = resumable && await part.exists() ? await part.length() : 0;
          if (offset < size) {
            final response = await api.files.get(fileId, downloadOptions: offset == 0
                ? drive.DownloadOptions.fullMedia
                : drive.PartialDownloadOptions(drive.ByteRange(offset, size - 1))) as drive.Media;
            await response.stream.timeout(const Duration(seconds: 60)).pipe(
                part.openWrite(mode: offset == 0 ? FileMode.write : FileMode.append));
          }
          final actual = await part.length();
          if (actual < size) throw const FormatException('Incomplete download');
          if (actual != size || (digest != null && await fileDigest(part) != digest)) {
            await part.delete();
            throw const FormatException('Drive checksum does not match');
          }
          if (_currentUser?.id != account) throw StateError('Account changed');
          await part.rename(destinationFile.path);
        });
      } finally {
        await CacheMaintenance.finishDownload(part,
            resumable: resumable && _currentUser?.id == account);
      }
    } finally {
      _downloading.remove(fileId);
    }
  }

  /// Deletes a cloud backup from Google Drive.
  Future<void> deleteBackup(String fileId) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');
    await _driveApi!.files.delete(fileId);
  }

  /// Deletes a list of file IDs from Google Drive in parallel batches of 15.
  Future<void> deleteBackupsInParallel(
    List<String> fileIds, {
    void Function(int deletedCount, int totalCount)? onProgress,
  }) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');
    if (fileIds.isEmpty) return;

    int deletedCount = 0;
    const int concurrencyLimit = 15;

    for (int i = 0; i < fileIds.length; i += concurrencyLimit) {
      final end = (i + concurrencyLimit < fileIds.length) ? i + concurrencyLimit : fileIds.length;
      final chunk = fileIds.sublist(i, end);

      await Future.wait(chunk.map((id) async {
        await _driveApi!.files.delete(id);
        deletedCount++;
        onProgress?.call(deletedCount, fileIds.length);
      }));
    }
  }

  /// Wipes ALL files inside the appDataFolder with multi-pass guarantee.
  /// Repeatedly lists files and deletes them in parallel until appDataFolder is completely empty.
  Future<int> wipeAllAppData({
    void Function(int deletedCount, int totalCount)? onProgress,
  }) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    int totalWipedOverall = 0;

    while (true) {
      final files = await listEncryptedBackups();
      if (files.isEmpty) break;

      final fileIds = files.map((f) => f.id).whereType<String>().toList();
      if (fileIds.isEmpty) break;

      int passDeleted = 0;
      final passTotal = fileIds.length;

      const int concurrencyLimit = 15;
      for (int i = 0; i < fileIds.length; i += concurrencyLimit) {
        final end = (i + concurrencyLimit < fileIds.length) ? i + concurrencyLimit : fileIds.length;
        final chunk = fileIds.sublist(i, end);

        await Future.wait(chunk.map((id) async {
          await _driveApi!.files.delete(id);
          passDeleted++;
          totalWipedOverall++;
          onProgress?.call(totalWipedOverall, totalWipedOverall + (passTotal - passDeleted));
        }));
      }
    }



    return totalWipedOverall;
  }
}
