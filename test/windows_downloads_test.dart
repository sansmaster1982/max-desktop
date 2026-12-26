import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/windows_downloads.dart';
import 'package:maxim_messenger/ui/widgets/windows_attachment_save.dart';

class _Dialog extends FilePicker {
  String? displayedFolder;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    displayedFolder = initialDirectory;
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<Directory> temporaryFolder() async {
    final folder = await Directory.systemTemp.createTemp(
      'maxim-downloads-test-',
    );
    addTearDown(() async {
      if (await folder.exists()) await folder.delete();
    });
    return folder;
  }

  test(
    'Windows Save As starts in the saved folder, cancellation writes nothing',
    () async {
      final folder = await temporaryFolder();
      final dialog = _Dialog();
      FilePicker.platform = dialog;
      await WindowsDownloads.setPreferred(folder.path);
      final saved = await saveWindowsAttachment(
        name: 'example.txt',
        bytes: Uint8List.fromList([1, 2, 3]),
        current: () => true,
      );
      expect(saved, isFalse);
      expect(dialog.displayedFolder, folder.path);
      expect(await folder.list().isEmpty, isTrue);
      expect((await WindowsDownloads.read()).preferredPath, folder.path);
    },
  );

  test(
    'Missing drive falls back to Downloads and does not erase the preference',
    () async {
      final fallback = await temporaryFolder();
      final custom = await temporaryFolder();
      Future<WindowsDownloads> location() =>
          WindowsDownloads.read(defaultFolder: () async => fallback);
      await WindowsDownloads.setPreferred(custom.path);
      await custom.delete();
      final missing = await location();
      expect(missing.usingFallback, isTrue);
      expect(missing.folder?.path, fallback.path);
      await custom.create();
      final restored = await location();
      expect(restored.usingFallback, isFalse);
      expect(restored.folder?.path, custom.path);
      await WindowsDownloads.setPreferred(null);
      final reset = await location();
      expect(reset.preferredPath, isNull);
      expect(reset.folder?.path, fallback.path);
    },
  );

  test(
    'Invalid choices are rejected before updating the saved folder',
    () async {
      final folder = await temporaryFolder();
      await WindowsDownloads.setPreferred(folder.path);
      await expectLater(
        WindowsDownloads.setPreferred('relative'),
        throwsA(isA<FileSystemException>()),
      );
      expect((await WindowsDownloads.read()).folder?.path, folder.path);
      await folder.delete();
      final noDefault = await WindowsDownloads.read(
        defaultFolder: () async => null,
      );
      expect(noDefault.folder, isNull);
      expect(noDefault.preferredPath, folder.path);
    },
  );
}
