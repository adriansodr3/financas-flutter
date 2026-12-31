import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'package:url_launcher/url_launcher.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../services/receipt_picker.dart';
import '../theme.dart';
import 'widgets.dart';

/// Botões de câmera, imagem e PDF. Cada toque abre o seletor direto, porque o
/// navegador do celular só permite isso em resposta ao toque.
class ReceiptPickButtons extends StatelessWidget {
  final bool enabled;
  final ValueChanged<PickedReceipt> onPicked;
  final ValueChanged<String> onError;
  const ReceiptPickButtons({
    super.key, this.enabled = true, required this.onPicked, required this.onError,
  });

  Future<void> _pick(Future<PickedReceipt?> Function() picker) async {
    try {
      final file = await picker();
      if (file != null) onPicked(file);
    } on ReceiptException catch (e) {
      onError(e.message);
    } catch (_) {
      onError('Não foi possível abrir o arquivo. Tente de novo.');
    }
  }

  Widget _button(IconData icon, String label, Future<PickedReceipt?> Function() picker) =>
      Expanded(child: OutlinedButton(
        onPressed: enabled ? () => _pick(picker) : null,
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: kBorder), foregroundColor: kText,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 20),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ));

  @override
  Widget build(BuildContext context) => Row(children: [
    _button(Icons.photo_camera_outlined, 'Câmera', () => pickReceiptImage(ImageSource.camera)),
    const SizedBox(width: 8),
    _button(Icons.image_outlined, 'Imagem', () => pickReceiptImage(ImageSource.gallery)),
    const SizedBox(width: 8),
    _button(Icons.picture_as_pdf_outlined, 'PDF', pickReceiptPdf),
  ]);
}

/// Comprovantes de uma despesa já lançada.
class ReceiptsSection extends StatefulWidget {
  final String transactionId;
  final VoidCallback? onChanged;
  const ReceiptsSection({super.key, required this.transactionId, this.onChanged});

  @override
  State<ReceiptsSection> createState() => _ReceiptsSectionState();
}

class _ReceiptsSectionState extends State<ReceiptsSection> {
  static const _maxPerExpense = 5;
  List<Receipt>? _items;
  DateTime _loadedAt = DateTime.now();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await DB.getReceipts(widget.transactionId);
      if (mounted) setState(() { _items = items; _loadedAt = DateTime.now(); });
    } catch (_) {
      if (mounted) setState(() => _error = 'Não foi possível carregar os comprovantes.');
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !mounted) return;
    setState(() { _busy = true; _error = null; });
    try {
      await action();
      widget.onChanged?.call();
      await _load();
    } on ReceiptException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Sem resposta do servidor. Confira a conexão e tente de novo.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open(Receipt receipt) async {
    // Os links valem por 10 minutos; perto disso, busca novos.
    if (DateTime.now().difference(_loadedAt).inMinutes >= 9) {
      await _load();
      final fresh = _items?.where((r) => r.id == receipt.id).firstOrNull;
      if (!mounted || fresh == null) return;
      receipt = fresh;
    }
    if (receipt.isPdf) {
      final opened = await launchUrl(Uri.parse(receipt.url), mode: LaunchMode.externalApplication);
      if (!opened && mounted) setState(() => _error = 'Não foi possível abrir o PDF.');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: SafeArea(child: Stack(children: [
          Positioned.fill(child: InteractiveViewer(maxScale: 6, child: Image.network(
            receipt.url, fit: BoxFit.contain, semanticLabel: receipt.fileName,
            loadingBuilder: (_, child, progress) => progress == null
                ? child : const Center(child: CircularProgressIndicator()),
            errorBuilder: (_, __, ___) => const Center(child: Text(
                'Não foi possível abrir a imagem.', style: TextStyle(color: Colors.white))),
          ))),
          Positioned(top: 4, right: 4, child: IconButton(
            tooltip: 'Fechar', icon: const Icon(Icons.close, color: Colors.white),
            onPressed: () => Navigator.pop(ctx))),
        ])),
      ),
    );
  }

  Future<void> _delete(Receipt receipt) async {
    final ok = await confirmSheet(context,
        title: 'Apagar comprovante',
        body: '"${receipt.fileName}" será apagado de vez.', confirmLabel: 'Apagar');
    if (ok == true && mounted) await _run(() => DB.deleteReceipt(receipt.id));
  }

  @override
  Widget build(BuildContext context) {
    final items = _items ?? const <Receipt>[];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('COMPROVANTES', style: TextStyle(fontSize: 11, color: kMuted, letterSpacing: 0.6)),
      const SizedBox(height: 6),
      for (final r in items)
        ListTile(
          dense: true, contentPadding: EdgeInsets.zero,
          leading: Icon(r.isPdf ? Icons.picture_as_pdf_outlined : Icons.image_outlined, color: kPurple),
          title: Text(r.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(r.sizeLabel, style: TextStyle(fontSize: 11, color: kMuted)),
          trailing: IconButton(
            tooltip: 'Apagar comprovante',
            icon: const Icon(Icons.delete_outline, color: kRed, size: 20),
            onPressed: _busy ? null : () => _delete(r)),
          onTap: _busy ? null : () => _open(r),
        ),
      if (items.length < _maxPerExpense)
        ReceiptPickButtons(
          enabled: !_busy,
          onPicked: (file) => _run(() => DB.uploadReceipt(widget.transactionId, file)),
          onError: (message) { if (mounted) setState(() => _error = message); },
        )
      else
        Text('Limite de $_maxPerExpense comprovantes por despesa.',
            style: TextStyle(fontSize: 12, color: kMuted)),
      if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
      if (_error != null)
        Padding(padding: const EdgeInsets.only(top: 6),
            child: Text(_error!, style: const TextStyle(color: kRed, fontSize: 12))),
      const SizedBox(height: 4),
      Text('JPG, PNG ou PDF, até 5 MB.', style: TextStyle(fontSize: 11, color: kMuted)),
    ]);
  }
}
