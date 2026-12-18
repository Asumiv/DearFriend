import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/chat_media_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<({Directory source, Directory target, Database db})> _fixture() async {
  final source = await Directory.systemTemp.createTemp('dearfriend-media-profile-check-');
  addTearDown(() => source.delete(recursive: true));
  final db = await openDatabase(p.join(source.path, 'synthetic.sqlite'));
  addTearDown(db.close);
  await db.execute('ATTACH DATABASE ? AS staged', [p.join(source.path, 'staged.sqlite')]);
  await db.execute('CREATE TABLE staged.messages (image_paths TEXT)');
  await db.execute('CREATE TABLE staged.personas (avatar_image_path TEXT)');
  final target = await isolatedChatMediaRoot(source);
  return (source: source, target: target, db: db);
}

Future<File> _file(Directory root, String relative, List<int> bytes) async {
  final file = File(p.joinAll([root.path, ...relative.split('/')]));
  await file.parent.create(recursive: true);
  return file.writeAsBytes(bytes, flush: true);
}

File _path(Directory root, String relative) =>
    File(p.joinAll([root.path, ...relative.split('/')]));

const _picture = 'chat_images/synthetic/message.png';
const _portrait = 'avatars/synthetic.png';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DatabaseHelper.ensurePlatformInitialized);

  test('only staged references migrate; old pruner and deletes cannot reach new media', () async {
    final f = await _fixture();
    final oldPicture = await _file(f.source, _picture, [255, 0, 1, 4]);
    final oldAvatar = await _file(f.source, _portrait, [2, 7, 11]);
    final unrelated = await _file(f.source, 'chat_images/not-referenced.png', [9, 0]);
    final oldAbsolute = await _file(f.source, 'chat_images/absolute-reference.png', [8]);
    final batch = f.db.batch();
    for (var i = 0; i < 258; i++) {
      batch.rawInsert('INSERT INTO staged.messages VALUES (?)', [
        jsonEncode([_picture, 'chat_images/synthetic/missing.png', oldAbsolute.path]),
      ]);
    }
    batch.rawInsert('INSERT INTO staged.messages VALUES (?)', [
      jsonEncode(['chat_images/flat.webp', '../../synthetic.png', 'chat_images/NUL.png']),
    ]);
    batch.rawInsert('INSERT INTO staged.messages VALUES (?)', ['[bad json']);
    batch.rawInsert('INSERT INTO staged.personas VALUES (?)', [_portrait]);
    batch.rawInsert('INSERT INTO staged.personas VALUES (?)', ['assets/default.png']);
    await batch.commit(noResult: true);
    await _file(f.source, 'chat_images/flat.webp', [81, 11]);

    Future<void> migrate() => f.db.transaction((tx) => copyLegacyChatMedia(
      snapshot: tx, legacySupportRoot: f.source, schema: 'staged',
    ));
    await migrate();
    await migrate(); // A prior successful copy is not replaced on retry.
    expect(await _path(f.target, _picture).readAsBytes(), [255, 0, 1, 4]);
    expect(await _path(f.target, _portrait).readAsBytes(), [2, 7, 11]);
    expect(await _path(f.target, 'chat_images/flat.webp').readAsBytes(), [81, 11]);
    expect(await _path(f.target, 'chat_images/not-referenced.png').exists(), isFalse);
    expect(await _path(f.target, 'chat_images/absolute-reference.png').exists(), isFalse);
    expect(await _path(f.target, 'chat_images/synthetic/missing.png').exists(), isFalse);
    expect(await unrelated.readAsBytes(), [9, 0]);
    expect(await oldPicture.readAsBytes(), [255, 0, 1, 4]);
    expect(await oldAvatar.readAsBytes(), [2, 7, 11]);

    final oldStore = ChatImageStore(customRootDir: f.source);
    final newStore = ChatImageStore(
      customRootDir: f.target, restrictToManagedPaths: true,
    );
    expect(await newStore.resolveFile(oldAbsolute.path), isNull);
    expect(await newStore.resolveFile('chat_images/../avatars/synthetic.png'), isNull);
    final saved = await newStore.saveImageBytes(
      personaId: 'synthetic',
      bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 5]),
    );
    await oldStore.deleteAvatar(_portrait);
    await oldStore.pruneOrphanFiles(
      referencedImagePaths: const {}, referencedAvatarPaths: const {},
      minAge: const Duration(minutes: -5),
    );
    expect(await oldPicture.exists(), isFalse);
    expect(await oldAvatar.exists(), isFalse);
    expect(await _path(f.target, _picture).readAsBytes(), [255, 0, 1, 4]);
    expect(await _path(f.target, _portrait).readAsBytes(), [2, 7, 11]);
    expect(await _path(f.target, saved).exists(), isTrue);
  });

  test('migration refuses a competing destination and leaves both copies unchanged', () async {
    final f = await _fixture();
    final source = await _file(f.source, _picture, [1, 2, 3]);
    final destination = await _file(f.target, _picture, [3, 2, 1]);
    await f.db.rawInsert('INSERT INTO staged.messages VALUES (?)', [jsonEncode([_picture])]);
    await expectLater(
      copyLegacyChatMedia(snapshot: f.db, legacySupportRoot: f.source, schema: 'staged'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await source.readAsBytes(), [1, 2, 3]);
    expect(await destination.readAsBytes(), [3, 2, 1]);
  });

  test('present but unsafe media fails closed rather than becoming missing', () async {
    final f = await _fixture();
    // The expected file exists as a directory. This also works on locked-down
    // Windows runners where creating filesystem symlinks requires privilege.
    await Directory(_path(f.source, _picture).path).create(recursive: true);
    await f.db.rawInsert('INSERT INTO staged.messages VALUES (?)', [jsonEncode([_picture])]);
    await expectLater(
      copyLegacyChatMedia(snapshot: f.db, legacySupportRoot: f.source, schema: 'staged'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await _path(f.target, _picture).exists(), isFalse);
    expect(await Directory(_path(f.source, _picture).path).exists(), isTrue);
  });
}
