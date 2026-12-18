import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/db/database_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _oldName = 'dear_friend.db';
const _newName = 'dear_friend_v17.db';

Future<Database> _portableLegacy(
  String dir, {
  int version = 16,
  bool preview = false,
}) => openDatabase(
  p.join(dir, _oldName),
  singleInstance: false,
  version: version,
  onConfigure: (db) async {
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.execute('PRAGMA wal_autocheckpoint = 0');
  },
  onCreate: (db, _) async {
    await db.execute('CREATE TABLE personas (id TEXT PRIMARY KEY, name TEXT)');
    final memberColumn = preview ? ', qq_member TEXT' : '';
    final pendingColumn = preview ? ', qq_turn_pending INTEGER NOT NULL DEFAULT 0' : '';
    await db.execute(
      'CREATE TABLE messages (id TEXT PRIMARY KEY, persona_id TEXT '
      'REFERENCES personas(id), created_at INTEGER, content TEXT, source TEXT'
      '$memberColumn$pendingColumn)',
    );
    await db.execute(
      'CREATE TABLE memories (id TEXT PRIMARY KEY, persona_id TEXT, created_at INTEGER$memberColumn)',
    );
    await db.execute(
      'CREATE TABLE chat_drafts (persona_id TEXT PRIMARY KEY REFERENCES personas(id), text TEXT)',
    );
    await db.execute(
      'CREATE TABLE draft_image_chunks (persona_id TEXT REFERENCES chat_drafts(persona_id), '
      'image_no INTEGER, chunk_no INTEGER, file_name TEXT, bytes BLOB, PRIMARY KEY(persona_id,image_no,chunk_no))',
    );
    await db.execute(
      'CREATE UNIQUE INDEX "same time" ON messages(persona_id,created_at,id) WHERE content!=\'\'',
    );
    await db.execute('CREATE TABLE updates (message TEXT)');
    await db.execute(
      'CREATE TRIGGER log_update AFTER UPDATE ON messages '
      'BEGIN INSERT INTO updates VALUES (NEW.id); END',
    );
    await db.execute('CREATE VIEW "friendly list" AS SELECT id FROM messages');
  },
);

Future<void> _seed(Database legacy) async {
  await legacy.insert('personas', {'id': 'fixture', 'name': 'fixture'});
  await legacy.insert('messages', {
    'rowid': 4,
    'id': 'a',
    'persona_id': 'fixture',
    'created_at': 100,
    'content': 'Exact  \r\nbody',
    'source': 'qq_official',
  });
  await legacy.insert('messages', {
    'rowid': 99,
    'id': 'b',
    'persona_id': 'fixture',
    'created_at': 100,
    'content': 'legacy imported',
    'source': 'onebot_v11',
  });
  await legacy.insert('memories', {
    'id': 'mem',
    'persona_id': 'fixture',
    'created_at': 100,
  });
  await legacy.insert('chat_drafts', {
    'persona_id': 'fixture',
    'text': 'Keep draft',
  });
  await legacy.insert('draft_image_chunks', {
    'persona_id': 'fixture',
    'image_no': 0,
    'chunk_no': 0,
    'file_name': 'temporary.png',
    'bytes': Uint8List.fromList([1, 0, 233, 255]),
  });
}

Future<Directory> _freshDir() async {
  final dir = await Directory.systemTemp.createTemp(
    'dearfriend-isolated-profile-',
  );
  addTearDown(() async => dir.delete(recursive: true));
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DatabaseHelper.ensurePlatformInitialized);

  test('production profile copies committed WAL rows and schema with rowids, then never recopies', () async {
    final dir = await _freshDir();
    final legacy = await _portableLegacy(dir.path);
    addTearDown(legacy.close);
    await _seed(legacy);
    expect(
      await File(p.join(dir.path, '$_oldName-wal')).length(),
      greaterThan(0),
    );

    final paths = await Future.wait([
      resolveDatabaseProfile(dir.path),
      resolveDatabaseProfile(dir.path),
    ]);
    expect(paths.toSet(), hasLength(1));
    expect(p.basename(paths.first), _newName);
    final snapshot = await openDatabase(paths.first, singleInstance: false);
    try {
      expect(await snapshot.getVersion(), 16);
      expect(await snapshot.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect(
        await snapshot.rawQuery('SELECT rowid,id FROM messages ORDER BY rowid'),
        [
          {'rowid': 4, 'id': 'a'},
          {'rowid': 99, 'id': 'b'},
        ],
      );
      expect((await snapshot.query('draft_image_chunks')).single['bytes'], [
        1,
        0,
        233,
        255,
      ]);
      expect(
        (await snapshot.query('chat_drafts')).single['text'],
        'Keep draft',
      );
      expect(
        await snapshot.rawQuery('SELECT id FROM "friendly list" ORDER BY id'),
        [
          {'id': 'a'},
          {'id': 'b'},
        ],
      );
      await snapshot.update(
        'messages',
        {'content': 'protected-marker'},
        where: 'id=?',
        whereArgs: ['a'],
      );
      expect((await snapshot.query('updates')).single['message'], 'a');
      expect(
        (await legacy.query(
          'messages',
          where: 'id=?',
          whereArgs: ['a'],
        )).single['content'],
        'Exact  \r\nbody',
      );
      expect(await legacy.query('updates'), isEmpty);
      expect(await resolveDatabaseProfile(dir.path), paths.first);
      expect(
        (await snapshot.query(
          'messages',
          where: 'id=?',
          whereArgs: ['a'],
        )).single['content'],
        'protected-marker',
      );
    } finally {
      await snapshot.close();
    }
  });

  test('after an interrupted staging attempt the next start publishes a complete copy', () async {
    final dir = await _freshDir();
    final legacy = await _portableLegacy(dir.path);
    try {
      await _seed(legacy);
    } finally {
      await legacy.close();
    }
    final stale = File(p.join(dir.path, '$_newName.migrating'));
    await stale.writeAsString('simulated interrupted database write');
    final finalPath = await resolveDatabaseProfile(dir.path);
    expect(await stale.exists(), isFalse);
    final snapshot = await openDatabase(finalPath, singleInstance: false);
    try {
      expect(await snapshot.getVersion(), 16);
      expect(await snapshot.query('messages'), hasLength(2));
    } finally {
      await snapshot.close();
    }
  });

  for (final version in [16, 17]) {
    test(
      'blocks legacy preview with scoped rows even when user_version became $version',
      () async {
        final dir = await _freshDir();
        final legacy = await _portableLegacy(
          dir.path,
          version: version,
          preview: true,
        );
        addTearDown(legacy.close);
        await _seed(legacy);
        await legacy.update(
          'messages',
          {'qq_member': 'fixture scope'},
          where: 'id=?',
          whereArgs: ['a'],
        );
        await expectLater(
          DatabaseHelper(profileDirectory: dir.path).database,
          throwsA(
            isA<UnsafeLegacyProfileException>().having(
              (e) => p.basename(e.path),
              'path',
              _oldName,
            ),
          ),
        );
        expect(await File(p.join(dir.path, _newName)).exists(), isFalse);
        expect(
          await File(p.join(dir.path, '$_newName.migrating')).exists(),
          isFalse,
        );
        expect(
          (await legacy.query(
            'messages',
            where: 'id=?',
            whereArgs: ['a'],
          )).single['qq_member'],
          'fixture scope',
        );
        expect(await legacy.getVersion(), version);
      },
    );
  }

  test('one-click rechecks eligibility, imports scoped rows and keeps recovery', () async {
    final dir = await _freshDir();
    final source = p.join(dir.path, _oldName);
    final error = UnsafeLegacyProfileException(source);
    final archive = File(error.recoveryPath);
    final db = await _portableLegacy(dir.path, version: 17, preview: true);
    try {
      await _seed(db);
      await db.update('messages', {'qq_member': 'synthetic member'});
    } finally {
      await db.close();
    }
    await expectLater(resolveDatabaseProfile(dir.path), throwsA(isA<UnsafeLegacyProfileException>()));
    await archiveUnsafePreviewProfile(dir.path,error,archiveFiles:(root) async {
      expect(root, dir.path);
      await archive.parent.create();
      final dest = archive.path;
      for (final suffix in ['','-wal','-shm']) {
        final original=File('$source$suffix');
        if (await original.exists()) await original.rename('$dest$suffix');
      }
    });
    final originalBytes = await archive.readAsBytes();
    final protectedPath=await resolveDatabaseProfile(dir.path);
    final isolated=await openDatabase(protectedPath, singleInstance:false);
    try {
      expect((await isolated.query('messages')).first['qq_member'],'synthetic member');
    } finally { await isolated.close(); }
    expect(await File(source).exists(),isFalse);
    expect(await archive.readAsBytes(),originalBytes);
  });

  test('stale actions, manual collisions and unrelated sources never invoke archiver', () async {
    final dir = await _freshDir();
    final source = p.join(dir.path, _oldName);
    final error = UnsafeLegacyProfileException(source);
    final db=await _portableLegacy(dir.path);
    await db.close();
    var calls=0;
    Future<void> unexpected(String _) async { calls++; }
    await expectLater(archiveUnsafePreviewProfile(dir.path,error,archiveFiles:unexpected),throwsStateError);
    await expectLater(archiveUnsafePreviewProfile(dir.path,UnsafeLegacyProfileException(p.join(dir.path,'other.db')),archiveFiles:unexpected),throwsStateError);
    final archive=File(error.recoveryPath);
    await archive.parent.create();
    await File(source).copy(archive.path);
    await expectLater(archiveUnsafePreviewProfile(dir.path,error,archiveFiles:unexpected),
      throwsA(isA<UnsafeLegacyProfileException>().having((e)=>e.canArchive,'eligible',isFalse)));
    expect(calls,0);
  });

  test('interrupted native archive never creates an empty or partial profile', () async {
    final dir=await _freshDir();
    final source=p.join(dir.path,_oldName);
    final recovery=File(UnsafeLegacyProfileException(source).recoveryPath);
    await recovery.parent.create();
    final marker=File(p.join(recovery.parent.path,'.df-archive-v1'));
    await marker.writeAsString('fixture intent is verified by native backend');
    final protected=File(p.join(dir.path,_newName));
    await expectLater(resolveDatabaseProfile(dir.path),throwsA(isA<UnsafeLegacyProfileException>()
        .having((e)=>e.archivePending && e.canArchive,'resume possible',isTrue)));
    expect(await protected.exists(),isFalse);
    await protected.writeAsString('already present: never replace it');
    await expectLater(resolveDatabaseProfile(dir.path),throwsA(isA<UnsafeLegacyProfileException>()
        .having((e)=>e.protectedProfileExists && !e.canArchive,'refuse',isTrue)));
    expect(await protected.readAsString(),'already present: never replace it');
  });
  test('Windows startup backup keeps committed WAL and really upgrades a preview to v18', () async {
    final dir=await _freshDir();
    final source=p.join(dir.path,_oldName);
    final recovered=File(UnsafeLegacyProfileException(source).recoveryPath);
    await recovered.parent.create();
    // Already archived synthetic group. Keep a reader/writer open only to
    // keep committed WAL frames present while testing the read-only snapshot.
    final fixture=DatabaseHelper(customPath:recovered.path);
    final preview=await fixture.database;
    try {
      await preview.rawQuery('PRAGMA wal_autocheckpoint = 0');
      await preview.insert('personas',{'id':'fixture','name':'fixture','created_at':1,'updated_at':1});
      await preview.setVersion(17);
      await preview.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await preview.insert('messages',{'id':'wal-row','persona_id':'fixture','role':'user',
        'content':'only in committed WAL','created_at':2,'qq_member':'fixture-member'});
      final wal=File('${recovered.path}-wal');
      final walBefore=await wal.readAsBytes();
      final mainBefore=await recovered.readAsBytes();
      expect(walBefore,isNotEmpty);
      final app=DatabaseHelper(profileDirectory:dir.path, legacyMediaRoot:dir);
      try {
        final protected=await app.database;
        expect(await protected.getVersion(),18);
        final row=(await protected.query('messages',where:'id=?',whereArgs:['wal-row'])).single;
        expect(row['qq_member'],'fixture-member');
        expect(row['content'],'only in committed WAL');
        expect(await wal.readAsBytes(),walBefore);
        expect(await recovered.readAsBytes(),mainBefore);
        expect(await File(source).exists(),isFalse);
      } finally { await app.close(); }
    } finally { await fixture.close(); }
  },skip:!Platform.isWindows);
  test('explicit preview archive recovers member data and rejects competing legacy files', () async {
    final dir = await _freshDir();
    final legacy = await _portableLegacy(dir.path, version: 17, preview: true);
    try {
      await _seed(legacy);
      await legacy.update(
        'messages',
        {
          'qq_member': '["qq_official","fixture-channel","fixture-group","fixture-sender"]',
          'qq_turn_pending': 1,
        },
        where: 'id=?',
        whereArgs: ['a'],
      );
      await legacy.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await legacy.close();
    }
    final sourcePath = p.join(dir.path, _oldName);
    final archiveDir = await Directory(
      p.join(dir.path, 'dear_friend_preview_recovery'),
    ).create();
    final archivePath = p.join(archiveDir.path, _oldName);
    // Synthetic only. Copy first to prove competing inputs are refused.
    await File(sourcePath).copy(archivePath);
    await expectLater(
      resolveDatabaseProfile(dir.path),
      throwsA(
        isA<UnsafeLegacyProfileException>().having(
          (e) => e.recoveryConflict,
          'conflicting sources',
          isTrue,
        ),
      ),
    );
    expect(await File(p.join(dir.path, _newName)).exists(), isFalse);
    await File(sourcePath)
        .delete(); // Emulate the already completed manual move.
    final isolatedPath = await resolveDatabaseProfile(dir.path);
    expect(await File(sourcePath).exists(), isFalse);
    final snapshot = await openDatabase(isolatedPath, singleInstance: false);
    try {
      expect(await snapshot.getVersion(), 17);
      final first = (await snapshot.query(
        'messages',
        where: 'id=?',
        whereArgs: ['a'],
      )).single;
      expect(first['content'], 'Exact  \r\nbody');
      expect(first['qq_member'], contains('fixture-sender'));
      expect(first['qq_turn_pending'], 1);
    } finally {
      await snapshot.close();
    }
    // An old executable opening its fixed path later sees a fresh v16 file,
    // not the archive or the newer protected copy.
    final oldAgain = await _portableLegacy(dir.path);
    try {
      expect(await oldAgain.getVersion(), 16);
      expect(await oldAgain.query('messages'), isEmpty);
      expect(await resolveDatabaseProfile(dir.path), isolatedPath);
    } finally {
      await oldAgain.close();
    }
    expect(await File(archivePath).exists(), isTrue);
  });

  test(
    'interrupted archive move and unexpected file types fail closed',
    () async {
      final dir = await _freshDir();
      final oldWal = File(p.join(dir.path, '$_oldName-wal'));
      await oldWal.writeAsString('fixture WAL left beside missing database');
      await expectLater(
        resolveDatabaseProfile(dir.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await oldWal.exists(), isTrue);
      await oldWal.delete();
      final lockPath = p.join(dir.path, '$_newName.lock');
      await File(lockPath)
          .delete(); // This fixture created an empty lock above.
      final falseLock = await Directory(lockPath).create();
      await expectLater(
        resolveDatabaseProfile(dir.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await falseLock.exists(), isTrue);
    },
  );

  test(
    'fresh production DB is versioned and never creates the old filename',
    () async {
      final dir = await _freshDir();
      final helper = DatabaseHelper(profileDirectory: dir.path);
      addTearDown(helper.close);
      final db = await helper.database;
      expect(p.basename(db.path), _newName);
      expect(await File(p.join(dir.path, _oldName)).exists(), isFalse);
      expect(await db.query('messages'), isEmpty);
    },
  );
}
