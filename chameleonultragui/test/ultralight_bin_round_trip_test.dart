import 'dart:io';
import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The page only reads the path.
final class _PickedFile extends PlatformFile {
  _PickedFile(this.uri);

  @override
  final Uri uri;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Saves to [file] and picks the same file again.
class _OneFilePicker extends FilePickerPlatform {
  _OneFilePicker(this.file);

  final File file;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    file.writeAsBytesSync(bytes);
    return file.uri;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _PickedFile(file.uri);
}

void main() {
  testWidgets('unread Ultralight pages keep their place in a .bin', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1200, 1200);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final originalPicker = FilePickerPlatform.instance;
    addTearDown(() => FilePickerPlatform.instance = originalPicker);
    FilePickerPlatform.instance = _OneFilePicker(File('${dir.path}/dump.bin'));

    SharedPreferences.setMockInitialValues({});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    Uint8List page(int i) => Uint8List.fromList([i, i, i, i]);
    prefs.setCards([
      CardSave(
        uid: '00 00 00 01 01 01 01',
        name: 'x',
        tag: TagType.ntag213,
        // Of the 45 pages, 5 couldn't be read and the last 5 are missing
        data: [for (var i = 0; i < 40; i++) i == 5 ? Uint8List(0) : page(i)],
      ),
    ]);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ChameleonGUIState(prefs),
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SavedCardsPage(),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Export'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save as .bin'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Import card').first);
    final save = find.textContaining('Save as 7');
    // The page reads the picked file with real I/O
    for (var i = 0; i < 100 && save.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    final imported = prefs.getCards().last;
    expect(prefs.getCards(), hasLength(2));
    expect(imported.tag, TagType.ntag213);
    expect(imported.data, [
      for (var i = 0; i < 45; i++) i == 5 || i >= 40 ? page(0) : page(i),
    ]);
  });
}
