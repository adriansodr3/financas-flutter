import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../theme.dart';

/// Widget de seleção de categoria com botão inline para criar nova.
/// Retorna a categoria selecionada via [onChanged].
class CategorySelector extends StatefulWidget {
  final String type; // 'income' | 'expense'
  final Category? initial;
  final String? initialId;
  final bool autoSelectFirst;
  final ValueChanged<Category?> onChanged;

  const CategorySelector({
    super.key,
    required this.type,
    required this.onChanged,
    this.initial,
    this.initialId,
    this.autoSelectFirst = true,
  });

  @override
  State<CategorySelector> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<CategorySelector> {
  List<Category> _cats = [];
  Category? _sel;
  int _loadRevision = 0;
  bool _loading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _sel = widget.initial;
    _load();
  }

  @override
  void didUpdateWidget(covariant CategorySelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.type == widget.type) return;
    _cats = [];
    _sel = widget.initial?.type == widget.type ? widget.initial : null;
    _loading = true;
    _loadError = null;
    _load();
  }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    final type = widget.type;
    try {
      final cats = await DB.getCategories(type: type);
      if (!mounted || revision != _loadRevision) return;
      Category? selected;
      final selectedId = _sel?.id ?? widget.initialId;
      for (final category in cats) {
        if (category.id == selectedId) {
          selected = category;
          break;
        }
      }
      if (selected == null && widget.autoSelectFirst && cats.isNotEmpty) {
        selected = cats.first;
      }
      setState(() {
        _cats = cats;
        _sel = selected;
        _loading = false;
        _loadError = null;
      });
      if (widget.autoSelectFirst) widget.onChanged(selected);
    } catch (_) {
      if (!mounted || revision != _loadRevision) return;
      setState(() {
        _loading = false;
        _loadError = 'Não foi possível carregar as categorias.';
      });
    }
  }

  Future<void> _createNew() async {
    final type = widget.type;
    String? errorText;
    bool saving = false;
    String selIcon = 'more_horiz';
    final nameCtrl = TextEditingController();
    final icons = <String, IconData>{
      'home': Icons.home_outlined,
      'restaurant': Icons.restaurant_outlined,
      'directions_car': Icons.directions_car_outlined,
      'favorite': Icons.favorite_outline,
      'school': Icons.school_outlined,
      'celebration': Icons.celebration_outlined,
      'receipt_long': Icons.receipt_long_outlined,
      'work': Icons.work_outline,
      'computer': Icons.computer_outlined,
      'checkroom': Icons.checkroom_outlined,
      'attach_money': Icons.attach_money,
      'trending_up': Icons.trending_up,
      'fitness_center': Icons.fitness_center_outlined,
      'music_note': Icons.music_note_outlined,
      'local_cafe': Icons.local_cafe_outlined,
      'sports_bar': Icons.sports_bar_outlined,
      'local_pharmacy': Icons.local_pharmacy_outlined,
      'flight': Icons.flight_outlined,
      'smartphone': Icons.smartphone_outlined,
      'pets': Icons.pets_outlined,
      'fastfood': Icons.fastfood_outlined,
      'card_giftcard': Icons.card_giftcard_outlined,
      'lightbulb': Icons.lightbulb_outline,
      'more_horiz': Icons.more_horiz,
    };

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(child: Text('Nova Categoria',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                IconButton(icon: const Icon(Icons.close, color: kMuted), onPressed: () => Navigator.pop(ctx)),
              ]),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: 'Nome da categoria',
                  errorText: errorText,
                ),
              ),
              const SizedBox(height: 12),
              const Text('Icone', style: TextStyle(fontSize: 12, color: kMuted)),
              const SizedBox(height: 8),
              SizedBox(
                height: 160,
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 6, crossAxisSpacing: 6, mainAxisSpacing: 6),
                  itemCount: icons.length,
                  itemBuilder: (_, i) {
                    final key = icons.keys.elementAt(i);
                    final ico = icons[key]!;
                    final sel = selIcon == key;
                    return GestureDetector(
                      onTap: () => setSt(() => selIcon = key),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        decoration: BoxDecoration(
                          color: sel ? kPurple.withOpacity(0.2) : kCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: sel ? kPurple : kBorder),
                        ),
                        child: Icon(ico, color: sel ? kPurple : kMuted, size: 20),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: saving ? null : () async {
                    final name = nameCtrl.text.trim();
                    if (name.isEmpty) {
                      setSt(() => errorText = 'Informe o nome da categoria.');
                      return;
                    }
                    if (_cats.any((c) => c.name.toLowerCase() == name.toLowerCase())) {
                      setSt(() => errorText = 'Já existe uma categoria com esse nome.');
                      return;
                    }

                    setSt(() { saving = true; errorText = null; });
                    try {
                      await DB.createCategory(name, type, selIcon);
                    } catch (_) {
                      if (ctx.mounted) setSt(() {
                        errorText = 'Não foi possível criar. Confira se o nome já existe e tente novamente.';
                        saving = false;
                      });
                      return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (!mounted || widget.type != type) return;
                    await _load();
                    if (!mounted || widget.type != type) return;
                    for (final category in _cats) {
                      if (category.name == name) {
                        setState(() => _sel = category);
                        widget.onChanged(category);
                        break;
                      }
                    }
                  },
                  child: Text(saving ? 'Criando...' : 'Criar Categoria'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.type == 'income' ? kGreen : kRed;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Categoria', style: TextStyle(fontSize: 12, color: kMuted)),
      const SizedBox(height: 6),
      if (_loading) const LinearProgressIndicator(),
      if (_loadError != null)
        Row(
          children: [
            Expanded(child: Text(_loadError!)),
            TextButton(
              onPressed: () {
                setState(() { _loading = true; _loadError = null; });
                _load();
              },
              child: const Text('Tentar novamente'),
            ),
          ],
        ),
      SizedBox(
        height: 40,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: {
              ...ScrollConfiguration.of(context).dragDevices,
              PointerDeviceKind.mouse,
            },
          ),
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              // Botão criar nova categoria
              GestureDetector(
                onTap: _createNew,
                child: Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: kPurple.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: kPurple.withOpacity(0.5), style: BorderStyle.solid),
                  ),
                  child: const Row(children: [
                    Icon(Icons.add, size: 14, color: kPurple),
                    SizedBox(width: 4),
                    Text('Nova', style: TextStyle(fontSize: 12, color: kPurple)),
                  ]),
                ),
              ),
              // Categorias existentes
              ..._cats.map((c) {
                final sel = _sel?.id == c.id;
                return GestureDetector(
                  onTap: () => setState(() { _sel = c; widget.onChanged(c); }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: sel ? color.withOpacity(0.15) : kCard,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: sel ? color : kBorder, width: sel ? 1.5 : 1),
                    ),
                    child: Text(c.name,
                        style: TextStyle(fontSize: 12,
                            color: sel ? color : kMuted,
                            fontWeight: sel ? FontWeight.w600 : FontWeight.normal)),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    ]);
  }
}
