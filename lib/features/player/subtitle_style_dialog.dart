import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:flutter/material.dart';

import '../../core/models.dart';
import 'subtitle_caption.dart';

class SubtitleStyleDialog extends StatefulWidget {
  const SubtitleStyleDialog({
    super.key,
    required this.initialStyle,
    required this.onChanged,
  });

  final SubStyle initialStyle;
  final ValueChanged<SubStyle> onChanged;

  @override
  State<SubtitleStyleDialog> createState() => _SubtitleStyleDialogState();
}

class _SubtitleStyleDialogState extends State<SubtitleStyleDialog> {
  late SubStyle style = widget.initialStyle;

  void update(SubStyle value) {
    setState(() => style = value);
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    const colors = {
      'Beyaz': Colors.white,
      'Sarı': Colors.yellow,
      'Camgöbeği': Colors.cyanAccent,
      'Açık yeşil': Colors.lightGreenAccent,
    };
    return AlertDialog(
      title: const Text('Altyazı görünümü'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            height: 184,
            decoration: BoxDecoration(
              color: const Color(0xFF334155),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SubtitleCaption(text: 'Örnek altyazı', style: style),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            ActionChip(
              label: const Text('Varsayılan'),
              onPressed: () => update(const SubStyle()),
            ),
            ActionChip(
              label: const Text('Büyük'),
              onPressed: () => update(const SubStyle(size: 44)),
            ),
            ActionChip(
              label: const Text('Yüksek kontrast'),
              onPressed: () => update(const SubStyle(
                size: 44,
                box: true,
                backgroundOpacity: .8,
              )),
            ),
          ]),
          Wrap(spacing: 8, children: [
            for (final entry in colors.entries)
              ChoiceChip(
                label: Text(entry.key),
                selected: style.color == entry.value.value,
                onSelected: (_) => update(style.copyWith(color: entry.value.value)),
              ),
          ]),
          Wrap(spacing: 8, children: [
            for (final size in [20.0, 32.0, 44.0, 56.0])
              ChoiceChip(
                label: Text('${size.round()}'),
                selected: style.size == size,
                onSelected: (_) => update(style.copyWith(size: size)),
              ),
          ]),
          const Text('Arka plan opaklığı'),
          Slider(
            min: 0,
            max: 1,
            divisions: 10,
            label: '${(style.backgroundOpacity * 100).round()}%',
            value: style.backgroundOpacity.clamp(0, 1).toDouble(),
            onChanged: style.box
                ? (value) => update(style.copyWith(backgroundOpacity: value))
                : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Arka plan kutusu'),
            value: style.box,
            onChanged: (value) => update(style.copyWith(box: value)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Metin kenarlığı'),
            value: style.outline,
            onChanged: (value) => update(style.copyWith(outline: value)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Metin gölgesi'),
            value: style.shadow,
            onChanged: (value) => update(style.copyWith(shadow: value)),
          ),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Alt')),
              ButtonSegment(value: 1, label: Text('Orta')),
              ButtonSegment(value: 2, label: Text('Üst')),
            ],
            selected: {style.position},
            onSelectionChanged: (selection) =>
                update(style.copyWith(position: selection.first)),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Tamam'),
        ),
      ],
    );
  }
}
