import 'dart:io';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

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

class DriveService {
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
  }

  /// Uploads the SQLite DB file containing folder hierarchy and metadata.
  Future<drive.File> uploadDatabaseBackup(File dbFile) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    return await _withRetry(() async {
      final allFiles = await listEncryptedBackups();
      final matchingFiles = allFiles.where((f) => f.name == 'vault.db').toList();

      final media = drive.Media(
        dbFile.openRead(),
        await dbFile.length(),
      );

      if (matchingFiles.isNotEmpty) {
        matchingFiles.sort((a, b) => (b.createdTime ?? DateTime.now()).compareTo(a.createdTime ?? DateTime.now()));
        final fileId = matchingFiles.first.id!;
        
        final updated = await _driveApi!.files.update(
          drive.File(),
          fileId,
          uploadMedia: media,
        );

        for (int i = 1; i < matchingFiles.length; i++) {
          try {
            await deleteBackup(matchingFiles[i].id!);
          } catch (_) {}
        }
        return updated;
      } else {
        final driveFile = drive.File()
          ..name = 'vault.db'
          ..parents = ['appDataFolder'];
        return await _driveApi!.files.create(
          driveFile,
          uploadMedia: media,
        );
      }
    });
  }

  /// Uploads an ENCRYPTED file blob to the private Google Drive appDataFolder with 3-retry resilience.
  Future<drive.File> uploadEncryptedFile(File encryptedFile) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    return await _withRetry(() async {
      final fileName = p.basename(encryptedFile.path);
      
      final allFiles = await listEncryptedBackups();
      final matchingFiles = allFiles.where((f) => f.name == fileName).toList();

      final media = drive.Media(
        encryptedFile.openRead(),
        await encryptedFile.length(),
      );

      if (matchingFiles.isNotEmpty) {
        matchingFiles.sort((a, b) => (b.createdTime ?? DateTime.now()).compareTo(a.createdTime ?? DateTime.now()));
        final fileId = matchingFiles.first.id!;

        final updated = await _driveApi!.files.update(
          drive.File(),
          fileId,
          uploadMedia: media,
        );

        for (int i = 1; i < matchingFiles.length; i++) {
          try {
            await deleteBackup(matchingFiles[i].id!);
          } catch (_) {}
        }
        return updated;
      } else {
        final driveFile = drive.File()
          ..name = fileName
          ..parents = ['appDataFolder'];

        return await _driveApi!.files.create(
          driveFile,
          uploadMedia: media,
        );
      }
    });
  }

  /// Lists all encrypted backups present in the Google Drive appDataFolder with full pagination support.
  Future<List<drive.File>> listEncryptedBackups() async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    final List<drive.File> allFiles = [];
    String? pageToken;

    do {
      final fileList = await _driveApi!.files.list(
        spaces: 'appDataFolder',
        $fields: 'nextPageToken, files(id, name, size, createdTime)',
        pageToken: pageToken,
        pageSize: 1000,
      );

      if (fileList.files != null) {
        allFiles.addAll(fileList.files!);
      }
      pageToken = fileList.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    return allFiles;
  }

  /// Downloads an encrypted file from Google Drive to a local file destination with 3-retry resilience.
  Future<void> downloadEncryptedFile({
    required String fileId,
    required File destinationFile,
  }) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    await _withRetry(() async {
      final drive.Media media = await _driveApi!.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;

      final outSink = destinationFile.openWrite();
      await outSink.addStream(media.stream);
      await outSink.flush();
      await outSink.close();
    });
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
        try {
          await _driveApi!.files.delete(id);
        } catch (_) {}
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
          try {
            await _driveApi!.files.delete(id);
          } catch (_) {}
          passDeleted++;
          totalWipedOverall++;
          onProgress?.call(totalWipedOverall, totalWipedOverall + (passTotal - passDeleted));
        }));
      }
    }

    try {
      await _driveApi!.files.emptyTrash();
    } catch (_) {}

    return totalWipedOverall;
  }

  /// Downloads the SQLite DB backup from Google Drive and restores it to local storage.
  Future<void> restoreDatabaseBackup(File localDbDest) async {
    if (_driveApi == null) throw Exception('Google Drive is not connected');

    final existingFiles = await _driveApi!.files.list(
      spaces: 'appDataFolder',
      q: "name = 'vault.db'",
      $fields: 'files(id)',
    );

    if (existingFiles.files != null && existingFiles.files!.isNotEmpty) {
      final fileId = existingFiles.files!.first.id!;
      await downloadEncryptedFile(fileId: fileId, destinationFile: localDbDest);
    } else {
      throw Exception('No vault.db backup found on Google Drive.');
    }
  }
}
