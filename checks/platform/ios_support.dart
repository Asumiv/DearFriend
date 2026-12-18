import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/widgets/persona_avatar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Minimal valid 1x1 transparent PNG.
final Uint8List _samplePngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  group('iOS support & portable avatar storage', () {
    test('ChatImageStore.saveAvatarBytes persists under avatars/ and resolves', () async {
      final tempDir = await Directory.systemTemp.createTemp('df_ios_avatar_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final store = ChatImageStore(customRootDir: tempDir);
      final storedPath = await store.saveAvatarBytes(
        bytes: _samplePngBytes,
        originalFileName: 'picked_photo.png',
      );

      expect(storedPath, startsWith('${ChatImageStore.avatarFolderName}/'));
      expect(storedPath, endsWith('.png'));

      final resolved = store.resolveFileSync(storedPath);
      expect(resolved, isNotNull);
      expect(resolved!.existsSync(), isTrue);
      expect(await resolved.readAsBytes(), _samplePngBytes);
    });

    test('ChatImageStore.saveAvatarBytes rejects unsupported format', () async {
      final tempDir = await Directory.systemTemp.createTemp('df_ios_invalid_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final store = ChatImageStore(customRootDir: tempDir);
      await expectLater(
        () => store.saveAvatarBytes(
          bytes: Uint8List.fromList([0x00, 0x01, 0x02, 0x03]),
          originalFileName: 'bad.bin',
        ),
        throwsFormatException,
      );
    });

    testWidgets('PersonaAvatar resolves portable relative avatar path via AppState', (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();

      late Directory tempDir;
      late DatabaseHelper dbHelper;
      late AppState state;
      late String storedAvatarPath;

      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('df_ios_widget_');
        final imageStore = ChatImageStore(customRootDir: tempDir);
        storedAvatarPath = await imageStore.saveAvatarBytes(
          bytes: _samplePngBytes,
          originalFileName: 'avatar.png',
        );
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
          imageStore: imageStore,
        );
        await state.initialize();
      });

      addTearDown(() async {
        await tester.runAsync(() async {
          state.dispose();
          await dbHelper.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      final now = DateTime(2026, 12, 14);
      final persona = Persona(
        id: 'p-ios',
        name: '小屿',
        tagline: '海边慢聊伙伴',
        systemPrompt: '你是温和真诚的朋友',
        greeting: '嗨，今天过得怎么样？',
        avatarEmoji: '🌊',
        avatarColor: 0xFFCC785C,
        avatarImagePath: storedAvatarPath,
        createdAt: now,
        updatedAt: now,
      );

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: Center(child: PersonaAvatar(persona: persona, size: 48)),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('🌊'), findsNothing);
    });

    test('AppL10n includes iOS across all supported languages', () {
      for (final lang in AppLanguage.values) {
        final l10n = AppL10n.of(lang);
        expect(l10n.aboutReleasesSub, contains('iOS'));
        expect(l10n.exportModalSub, contains('iOS'));
      }
    });

    test('SecureSecretStore constructs cleanly with iOS Keychain options', () {
      final secretStore = SecureSecretStore();
      expect(secretStore, isA<SecretStore>());
    });
  });
}
