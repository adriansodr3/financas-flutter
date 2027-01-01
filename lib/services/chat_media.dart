import 'dart:convert';
import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/social.dart';
import 'chat_crypto.dart';

/// Formato pelo conteúdo real. Só o que está aqui é mostrado ou tocado, seja
/// qual for o tipo que a mensagem diz ter.
String? mediaMime(Uint8List b) {
  bool at(int i, List<int> sign) =>
      b.length >= i + sign.length && [for (var k = 0; k < sign.length; k++) b[i + k] == sign[k]].every((ok) => ok);
  if (at(0, const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'image/png';
  if (at(4, const [0x66, 0x74, 0x79, 0x70])) return 'audio/mp4';
  if (at(0, const [0x1A, 0x45, 0xDF, 0xA3])) return 'audio/webm';
  return null;
}

/// Arquivos cifrados das conversas e fotos dos amigos. Ficam só em memória.
class ChatMediaStore {
  static const maxBytes = 10 * 1024 * 1024 - 64;
  static const _cacheLimit = 40 * 1024 * 1024;
  static final _sb = Supabase.instance.client;
  static final _cache = <String, Future<Uint8List>>{};
  static final _sizes = <String, int>{};
  static final _avatars = <String, Future<Uint8List>>{};

  /// Ao travar o app ou sair da conta.
  static void clear() {
    _cache.clear();
    _sizes.clear();
    _avatars.clear();
  }

  static void _remember(String id, int size) {
    _sizes[id] = size;
    var total = _sizes.values.fold<int>(0, (a, b) => a + b);
    while (total > _cacheLimit && _sizes.length > 1) {
      final oldest = _sizes.keys.first;
      total -= _sizes.remove(oldest)!;
      _cache.remove(oldest);
    }
  }

  static void put(String messageId, Uint8List bytes) {
    _cache[messageId] = Future.value(bytes);
    _remember(messageId, bytes.length);
  }

  static Future<Uint8List> load(String friendshipId, String messageId, ChatMedia media) =>
      _cache[messageId] ??= _fetch(friendshipId, messageId, media).then((bytes) {
        _remember(messageId, bytes.length);
        return bytes;
      }, onError: (Object e) {
        _cache.remove(messageId); // tentar de novo depois
        throw e;
      });

  static Future<Uint8List> _fetch(String friendshipId, String messageId, ChatMedia media) async {
    final sealed = await _sb.storage.from('chat-media').download('$friendshipId/$messageId');
    final bytes = await ChatCrypto.decryptFile(sealed, base64Decode(media.key), '$friendshipId|$messageId|media');
    final mime = mediaMime(bytes);
    if (mime == null || mime.startsWith('image/') != media.isImage) throw const UnreadableMessage();
    return bytes;
  }

  static Future<void> upload(String friendshipId, String messageId, Uint8List sealed) async {
    try {
      await _sb.storage.from('chat-media').uploadBinary('$friendshipId/$messageId', sealed,
          fileOptions: const FileOptions(contentType: 'application/octet-stream', cacheControl: '0'));
    } on StorageException catch (e) {
      // Repetição de um envio que já tinha chegado.
      if (e.statusCode == '409' || e.message.toLowerCase().contains('already exists')) return;
      rethrow;
    }
  }

  static Future<Uint8List> avatar(String userId, String version) =>
      _avatars['$userId|$version'] ??= _sb.storage.from('avatars').download('$userId/avatar')
          .then((bytes) => bytes, onError: (Object e) {
        _avatars.remove('$userId|$version');
        throw e;
      });
}
