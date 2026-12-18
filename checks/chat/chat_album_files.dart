import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/services/chat_album_files.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dear_friend/window');
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j1h0AAAAASUVORK5CYII=',
  );
  final gif = base64Decode(
    'R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==',
  );
  late Directory sandbox;
  late Directory app;
  late Directory destination;
  late Directory images;
  late File attachment;
  late File legacy;
  late ChatAlbumFiles files;
  late Uri? selectedDirectory;
  late Uri? saveResult;
  late List<({String name, Uint8List bytes, String mime})> saveCalls;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    sandbox = await Directory.systemTemp.createTemp('dearfriend-album-test-');
    app = await Directory(p.join(sandbox.path, 'app')).create();
    destination = await Directory(p.join(sandbox.path, 'destination')).create();
    images = await Directory(p.join(app.path, 'chat_images')).create();
    selectedDirectory = destination.uri;
    saveResult = File(p.join(destination.path, 'selected.gif')).uri;
    saveCalls = [];
    attachment = File(p.join(images.path, 'private-persona', 'a.png'));
    await attachment.parent.create();
    await attachment.writeAsBytes(png);
    legacy = await File(p.join(images.path, 'legacy-name.gif'))
        .writeAsBytes(gif);
    files = ChatAlbumFiles.withPickers(
      ChatImageStore(customRootDir: app),
      savePicker: (name, bytes, mime) async {
        saveCalls.add((name: name, bytes: bytes, mime: mime));
        return saveResult;
      },
      directoryPicker: () async => selectedDirectory,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    await sandbox.delete(recursive: true);
  });

  test(
    'only managed regular images resolve, including legacy absolute paths',
    () async {
      expect(
        await files.resolve('chat_images/private-persona/a.png'),
        isNotNull,
      );
      expect(await files.resolve(legacy.path), isNotNull);
      expect(await files.resolve('chat_images/missing.png'), isNull);
      final accidental = await File(p.join(images.path, 'bogus.png'))
          .writeAsString('not an image');
      expect(await files.resolve(accidental.path), isNull);
      final external = await File(p.join(sandbox.path, 'outside.png'))
          .writeAsBytes(png);
      expect(await files.resolve(external.path), isNull);
      expect(await files.resolve('../outside.png'), isNull);
      final unrelated = await File(p.join(app.path, 'other-art.png'))
          .writeAsBytes(png);
      expect(await files.resolve(unrelated.path), isNull);
      expect(await files.resolve('not\u0000an-image'), isNull);
    },
  );

  test('rejects file and parent-directory symlink escapes', () async {
    final outside = await File(p.join(sandbox.path, 'outside.png'))
        .writeAsBytes(png);
    // Windows can require admin/developer mode for creating test symlinks.
    try {
      await Link(p.join(images.path, 'alias.png')).create(outside.path);
      await Link(p.join(images.path, 'alias-folder')).create(destination.path);
    } on FileSystemException catch (e) {
      if (!Platform.isWindows ||
          (e.osError?.errorCode != 1314 && e.osError?.errorCode != 5)) {
        rethrow;
      }
      markTestSkipped(
        'This Windows executor cannot create synthetic symbolic links.',
      );
      return;
    }
    await File(p.join(destination.path, 'escaped.png')).writeAsBytes(png);
    expect(await files.resolve('chat_images/alias.png'), isNull);
    expect(await files.resolve('chat_images/alias-folder/escaped.png'), isNull);
  });

  test(
    'single save supplies source bytes and a generic name to the picker',
    () async {
      expect(await files.saveOriginal(legacy.path), isTrue);
      expect(saveCalls.single.name, 'DearFriend-image.gif');
      expect(saveCalls.single.mime, 'image/gif');
      expect(saveCalls.single.bytes, orderedEquals(gif));
      saveResult = null;
      expect(await files.saveOriginal(legacy.path), isFalse);
      expect(await files.saveOriginal('missing.jpg'), isFalse);
      expect(saveCalls, hasLength(2));
      expect(await legacy.readAsBytes(), orderedEquals(gif));
    },
  );

  test(
    'batch uses separate folders, preserves encodings and counts misses',
    () async {
      final existing = await File(
        p.join(destination.path, 'DearFriend-image-1.png'),
      ).writeAsString('keep this');
      final result = await files.exportOriginals([
        attachment.path,
        legacy.path,
        'missing.jpg',
      ]);
      expect(result, (saved: 2, failed: 1));
      expect(await existing.readAsString(), 'keep this');
      final output = await destination
          .list()
          .where((e) => e is Directory)
          .single;
      expect(p.basename(output.path), startsWith('DearFriend-images-'));
      expect(
        await File(p.join(output.path, 'DearFriend-image-1.png')).readAsBytes(),
        orderedEquals(png),
      );
      expect(
        await File(p.join(output.path, 'DearFriend-image-2.gif')).readAsBytes(),
        orderedEquals(gif),
      );
      expect(await attachment.readAsBytes(), orderedEquals(png));

      expect(await files.exportOriginals([legacy.path]), (saved: 1, failed: 0));
      expect(await destination.list().where((e) => e is Directory).length, 2);
      selectedDirectory = app.uri;
      expect(await files.exportOriginals([legacy.path]), (saved: 0, failed: 1));
      selectedDirectory = null;
      expect(await files.exportOriginals([legacy.path]), isNull);
    },
  );

  test(
    'clipboard sends PNG pixels, and unsupported platforms do not dispatch',
    () async {
      final binaryMessenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      binaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      expect(files.canCopyImage, isTrue);
      expect(await files.copyImage(legacy.path), isTrue);
      expect(calls.single.method, 'writeClipboardImage');
      final bytes = calls.single.arguments as Uint8List;
      expect(ChatImageStore.detectMimeType(bytes), 'image/png');

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(files.canCopyImage, isFalse);
      expect(files.canExportOriginals, isFalse);
      expect(await files.copyImage(legacy.path), isFalse);
      expect(calls, hasLength(1));

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      binaryMessenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'unavailable');
      });
      expect(files.canCopyImage, isTrue);
      expect(await files.copyImage(legacy.path), isFalse);
    },
  );
}
