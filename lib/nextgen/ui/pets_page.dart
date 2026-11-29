// Pets management: live mascot preview, on/off and size, plus the gateway's
// petdex gallery. Everything is driven by one NgPets authority so cached bytes
// paint before the gateway finishes loading them.
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/models/hermes_pet.dart';
import '../../core/widgets/hermes_pet_sprite.dart';
import '../data/ng_pets.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';
import 'nextgen_scope.dart';
import 'widgets.dart';

class NgPetsPage extends StatefulWidget {
  const NgPetsPage({super.key});

  @override
  State<NgPetsPage> createState() => _NgPetsPageState();
}

class _NgPetsPageState extends State<NgPetsPage> {
  late final NgPets _pets;
  final TextEditingController _search = TextEditingController();
  double? _localScale;
  String _query = '';

  @override
  void initState() {
    super.initState();
    final scope = NgScope.of(context);
    _pets = NgPets(scope.gateway, scope.prefs);
    WidgetsBinding.instance.addPostFrameCallback((_) => _pets.load());
  }

  @override
  void dispose() {
    _search.dispose();
    _pets.dispose();
    super.dispose();
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return NgPage(
      title: ngL.ng_pets,
      actions: [
        IconButton(
          onPressed: () => _pets.load(),
          icon: const Icon(Icons.refresh_outlined),
          tooltip: ngL.ng_pets_retry,
        ),
      ],
      body: AnimatedBuilder(
        animation: _pets,
        builder: (context, _) {
          if (!_pets.supported && !_pets.loading && _pets.meta == null) {
            return NgEmpty(
              icon: Icons.pets_outlined,
              title: ngL.ng_pets_unavailable,
              action: FilledButton.tonal(
                onPressed: () => _pets.load(),
                child: Text(ngL.ng_pets_retry),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              _preview(),
              const SizedBox(height: 12),
              _controls(c),
              NgSectionLabel(
                ngL.ng_pets_gallery_hint,
                trailing: _pets.usingCache
                    ? NgPill(ngL.ng_pets_cached, tone: NgTone.neutral)
                    : null,
              ),
              _gallery(),
            ],
          );
        },
      ),
    );
  }

  Widget _preview() {
    final sprite = _pets.hasSprite;
    return NgCard(
      child: SizedBox(
        height: 200,
        child: Center(
          child: sprite
              ? Semantics(
                  label: ngL.ng_pets,
                  child: HermesPetSprite(
                    key: ValueKey(_pets.info?.spritesheetRevision ?? 'pet'),
                    info: _pets.info!,
                    bytes: _pets.sheetBytes!,
                    state: _pets.state,
                  ),
                )
              : _pets.loading || _pets.sheetLoading
              ? const CircularProgressIndicator()
              : NgEmpty(icon: Icons.pets_outlined, title: ngL.ng_pets_subtitle),
        ),
      ),
    );
  }

  Widget _controls(NgColors c) {
    final enabled = _pets.enabled;
    final scale =
        (_localScale ??
                _pets.info?.scale ??
                _pets.meta?.scale ??
                HermesPetInfo.defaultScale)
            .clamp(0.1, 3.0)
            .toDouble();
    return NgCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: enabled,
            onChanged: enabled
                ? (_) => _act(_pets.hide)
                : (_) => _act(_showActive),
            title: Text(ngL.ng_pets_show, style: NgType.body),
            subtitle: Text(
              enabled ? ngL.ng_pets_active : ngL.ng_pets_subtitle,
              style: NgType.caption.copyWith(color: c.text3),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(ngL.ng_pets_scale, style: NgType.body),
              const SizedBox(width: 12),
              Expanded(
                child: Slider(
                  min: 0.1,
                  max: 3.0,
                  value: scale,
                  onChanged: (value) => setState(() => _localScale = value),
                  onChangeEnd: (value) {
                    _localScale = null;
                    _act(() => _pets.setScale(value));
                  },
                ),
              ),
              Text(
                '${(scale * 100).round()}%',
                style: NgType.caption.copyWith(color: c.text3),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showActive() async {
    final gallery = _pets.gallery;
    var slug = gallery?.active ?? '';
    if (slug.isEmpty) {
      for (final entry in gallery?.pets ?? const <HermesPetGalleryEntry>[]) {
        if (entry.installed) {
          slug = entry.slug;
          break;
        }
      }
    }
    if (slug.isNotEmpty) await _pets.adopt(slug);
  }

  Widget _gallery() {
    final all = _pets.gallery?.pets ?? const <HermesPetGalleryEntry>[];
    if (all.isEmpty) {
      return NgEmpty(
        icon: Icons.pets_outlined,
        title: ngL.ng_pets_no_pets,
        body: _pets.galleryLoading || _pets.loading
            ? ngL.ng_pets_loading
            : null,
      );
    }
    final query = _query.trim().toLowerCase();
    final pets = query.isEmpty
        ? all
        : [
            for (final entry in all)
              if (entry.slug.toLowerCase().contains(query) ||
                  entry.displayName.toLowerCase().contains(query))
                entry,
          ];
    final c = NgColors.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TextField(
            controller: _search,
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: c.input,
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () {
                        _search.clear();
                        setState(() => _query = '');
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
              hintText: ngL.ng_search,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(NgRadii.full),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        if (pets.isEmpty)
          NgEmpty(icon: Icons.search_off, title: ngL.no_matches)
        else
          for (final entry in pets)
            _PetTile(
              entry: entry,
              active: entry.slug == _pets.gallery?.active,
              thumb: _pets.thumbFor(entry),
              onPreview: () => _pets.loadThumb(entry),
              onAdopt: () => _act(() => _pets.adopt(entry.slug)),
              onRemove: entry.installed
                  ? () => _act(() => _pets.remove(entry.slug))
                  : null,
            ),
      ],
    );
  }
}

class _PetTile extends StatelessWidget {
  const _PetTile({
    required this.entry,
    required this.active,
    required this.thumb,
    required this.onPreview,
    required this.onAdopt,
    required this.onRemove,
  });

  final HermesPetGalleryEntry entry;
  final bool active;
  final Uint8List? thumb;
  final VoidCallback onPreview;
  final VoidCallback onAdopt;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    // Asking here is safe: NgPets de-duplicates in-flight thumbnail requests.
    onPreview();
    return NgCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 44,
            height: 44,
            child: thumb != null
                ? Image.memory(thumb!, fit: BoxFit.cover)
                : Container(
                    color: c.well,
                    child: Icon(Icons.pets_outlined, color: c.text3),
                  ),
          ),
        ),
        title: Text(entry.displayName, style: NgType.body),
        subtitle: Text(
          active ? ngL.ng_pets_active : entry.slug,
          style: NgType.caption.copyWith(color: c.text3),
        ),
        trailing: active
            ? Icon(Icons.check_circle, color: c.success)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (onRemove != null)
                    IconButton(
                      onPressed: onRemove,
                      icon: const Icon(Icons.delete_outline),
                      tooltip: ngL.ng_pets_remove,
                    ),
                  FilledButton.tonal(
                    onPressed: onAdopt,
                    child: Text(ngL.ng_pets_adopt),
                  ),
                ],
              ),
      ),
    );
  }
}
