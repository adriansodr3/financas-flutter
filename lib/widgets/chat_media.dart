import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../models/social.dart';
import '../services/chat_media.dart';
import '../services/voice.dart';

/// Foto em tela cheia. Com [sendTo], é a conferência antes do envio e devolve
/// verdadeiro se a pessoa confirmar.
Future<bool> showPhoto(BuildContext context, Uint8List bytes, {String? sendTo}) async =>
    await showDialog<bool>(context: context, builder: (ctx) => Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: SafeArea(child: Column(children: [
        Align(alignment: Alignment.centerLeft, child: IconButton(tooltip: 'Fechar',
          icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(ctx, false))),
        Expanded(child: InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(bytes, fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Text('Não foi possível abrir a foto.', style: TextStyle(color: Colors.white)))))),
        if (sendTo != null) Padding(padding: const EdgeInsets.all(16), child: SizedBox(width: double.infinity,
          child: ElevatedButton.icon(onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.send_rounded), label: Text('Enviar para $sendTo', overflow: TextOverflow.ellipsis)))),
      ])),
    )) == true;

class ChatPhoto extends StatefulWidget {
  final String friendshipId, messageId;
  final ChatMedia media;
  final double maxWidth;
  final Color color;
  const ChatPhoto({super.key, required this.friendshipId, required this.messageId,
      required this.media, required this.maxWidth, required this.color});
  @override
  State<ChatPhoto> createState() => _ChatPhotoState();
}

class _ChatPhotoState extends State<ChatPhoto> {
  late Future<Uint8List> _bytes = _load();
  Future<Uint8List> _load() => ChatMediaStore.load(widget.friendshipId, widget.messageId, widget.media);

  @override
  Widget build(BuildContext context) {
    // O tamanho vem na mensagem: a conversa não pula quando a foto carrega.
    final w = max(widget.media.width, 1), h = max(widget.media.height, 1);
    final ratio = (w / h).clamp(0.5, 2.0).toDouble();
    final width = min(widget.maxWidth, 300 * max(ratio, 0.6)).toDouble();
    return SizedBox(width: width, height: width / ratio, child: ClipRRect(
      borderRadius: BorderRadius.circular(11),
      child: FutureBuilder<Uint8List>(future: _bytes, builder: (context, snap) {
        if (snap.hasError) {
          return InkWell(onTap: () => setState(() => _bytes = _load()), child: Center(child: Column(
            mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.refresh, color: widget.color),
              const SizedBox(height: 4),
              Text('Não carregou. Tocar para tentar', textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: widget.color)),
            ])));
        }
        final bytes = snap.data;
        if (bytes == null) {
          return Center(child: SizedBox(width: 22, height: 22,
            child: CircularProgressIndicator(strokeWidth: 2, color: widget.color)));
        }
        return GestureDetector(onTap: () => showPhoto(context, bytes), child: Image.memory(bytes,
          fit: BoxFit.cover, gaplessPlayback: true, semanticLabel: 'Foto',
          errorBuilder: (_, __, ___) => Icon(Icons.broken_image_outlined, color: widget.color)));
      }),
    ));
  }
}

/// Um áudio por vez em todo o app.
class VoicePlayer {
  static final state = ValueNotifier<({String? id, bool playing, bool loading, int ms, bool failed})>(_idle);
  static const _idle = (id: null, playing: false, loading: false, ms: 0, failed: false);

  static void stop() {
    Voice.pause();
    state.value = _idle;
  }

  static Future<void> toggle(String friendshipId, String messageId, ChatMedia media) async {
    final now = state.value;
    if (now.id == messageId && now.playing) return Voice.pause();
    if (now.id == messageId && now.loading) return;
    final from = now.id == messageId ? now.ms : 0;
    Voice.prime(); // ainda no toque: o iPhone exige
    state.value = (id: messageId, playing: false, loading: true, ms: from, failed: false);
    try {
      final bytes = await ChatMediaStore.load(friendshipId, messageId, media);
      if (state.value.id != messageId || !state.value.loading) return; // trocou ou saiu
      Voice.play(bytes, mediaMime(bytes)!, from, (event, ms) {
        if (state.value.id != messageId) return;
        state.value = (id: messageId, playing: event == 'playing', loading: false,
            ms: event == 'ended' ? 0 : ms, failed: event == 'error');
      });
    } catch (_) {
      if (state.value.id == messageId) {
        state.value = (id: messageId, playing: false, loading: false, ms: 0, failed: true);
      }
    }
  }
}

class VoiceBubble extends StatelessWidget {
  final String friendshipId, messageId;
  final ChatMedia media;
  final Color color;
  const VoiceBubble({super.key, required this.friendshipId, required this.messageId,
      required this.media, required this.color});

  @override
  Widget build(BuildContext context) {
    if (!Voice.canPlay) {
      return Text('${media.label}: abra o app pelo navegador para ouvir.', style: TextStyle(fontSize: 14, color: color));
    }
    return ValueListenableBuilder(valueListenable: VoicePlayer.state, builder: (_, now, __) {
      final mine = now.id == messageId;
      final ms = mine ? now.ms : 0;
      return SizedBox(width: 210, child: Row(children: [
        mine && now.loading
          ? SizedBox(width: 44, height: 44, child: Padding(padding: const EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2, color: color)))
          : IconButton(
              constraints: const BoxConstraints.tightFor(width: 44, height: 44), padding: EdgeInsets.zero,
              tooltip: mine && now.playing ? 'Pausar' : 'Ouvir',
              onPressed: () => VoicePlayer.toggle(friendshipId, messageId, media),
              icon: Icon(mine && now.playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: color, size: 36)),
        const SizedBox(width: 6),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(borderRadius: BorderRadius.circular(2), child: LinearProgressIndicator(
            value: media.ms == 0 ? 0 : (ms / media.ms).clamp(0.0, 1.0), minHeight: 4,
            color: color, backgroundColor: color.withOpacity(0.25))),
          const SizedBox(height: 5),
          Text(mine && now.failed ? 'Não foi possível tocar' : clockLabel(ms > 0 ? ms : media.ms),
            style: TextStyle(fontSize: 11, color: color.withOpacity(0.85))),
        ])),
      ]));
    });
  }
}
