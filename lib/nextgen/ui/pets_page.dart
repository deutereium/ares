// Pets management: live mascot preview, on/off and size, plus the gateway's
// petdex gallery. Everything is driven by one NgPets authority so cached bytes
// paint before the gateway finishes loading them.
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/models/hermes_pet.dart';
import '../../core/services/ws_client.dart';
import '../../core/widgets/hermes_pet_sprite.dart';
import '../data/ng_pets.dart';
import '../data/nextgen_gateway.dart';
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
  NgPets? _pets;
  NextGenGateway? _gateway;
  final TextEditingController _search = TextEditingController();
  double? _localScale;
  String _query = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = NgScope.of(context);
    if (_pets != null && identical(_gateway, scope.gateway)) return;
    _gateway = scope.gateway;
    // Shared with the gateway: reopening Pets keeps the loaded sheet instead
    // of rebuilding the controller (and re-reading it) from scratch.
    final pets = scope.gateway.pets(scope.prefs);
    _pets = pets;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_pets, pets)) pets.load();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e is JsonRpcError ? e.message : '$e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final pets = _pets!;
    return NgPage(
      title: ngL.ng_pets,
      actions: [
        IconButton(
          onPressed: () => pets.load(),
          icon: const Icon(Icons.refresh_outlined),
          tooltip: ngL.ng_pets_retry,
        ),
      ],
      body: AnimatedBuilder(
        animation: pets,
        builder: (context, _) {
          if (!pets.supported && !pets.loading && pets.meta == null) {
            return NgEmpty(
              icon: Icons.pets_outlined,
              title: ngL.ng_pets_unavailable,
              action: FilledButton.tonal(
                onPressed: () => pets.load(),
                child: Text(ngL.ng_pets_retry),
              ),
            );
          }
          return _content(c, pets);
        },
      ),
    );
  }

  Widget _content(NgColors c, NgPets pets) {
    final all = pets.gallery?.pets ?? const <HermesPetGalleryEntry>[];
    // Pinned pets are the user's favourites: keep them at the top without
    // disturbing the gateway's order inside each group.
    final ordered = <HermesPetGalleryEntry>[
      for (final entry in all)
        if (pets.isFavourite(entry.slug)) entry,
      for (final entry in all)
        if (!pets.isFavourite(entry.slug)) entry,
    ];
    final query = _query.trim().toLowerCase();
    final visible = query.isEmpty
        ? ordered
        : [
            for (final entry in ordered)
              if (entry.slug.toLowerCase().contains(query) ||
                  entry.displayName.toLowerCase().contains(query))
                entry,
          ];
    // A wide window gets a desktop layout: preview and controls in a side
    // rail, the catalog as a grid. Phones keep the original single column.
    if (MediaQuery.sizeOf(context).width >= 1000) {
      return _desktopBody(c, pets, visible, all);
    }
    final header = <Widget>[
      _preview(pets),
      const SizedBox(height: 12),
      _controls(c, pets),
      NgSectionLabel(
        ngL.ng_pets_gallery_hint,
        trailing: pets.usingCache
            ? NgPill(ngL.ng_pets_cached, tone: NgTone.neutral)
            : null,
      ),
      if (all.isNotEmpty) _searchField(c),
      if (all.isEmpty)
        NgEmpty(
          icon: Icons.pets_outlined,
          title: ngL.ng_pets_no_pets,
          body: pets.galleryLoading || pets.loading
              ? ngL.ng_pets_loading
              : null,
        )
      else if (visible.isEmpty)
        NgEmpty(icon: Icons.search_off, title: ngL.no_matches),
    ];
    // A builder list keeps the full petdex catalog lazy: only visible rows
    // request a (gateway-side, expensive) thumbnail.
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      itemCount: header.length + visible.length,
      itemBuilder: (context, index) {
        if (index < header.length) return header[index];
        final entry = visible[index - header.length];
        return _PetTile(
          key: ValueKey('ng-pet-${entry.slug}'),
          entry: entry,
          active: entry.slug == pets.gallery?.active,
          favourite: pets.isFavourite(entry.slug),
          thumb: pets.thumbFor(entry),
          onPreview: () => pets.loadThumb(entry),
          onToggleFavourite: () => pets.toggleFavourite(entry.slug),
          onAdopt: () => _act(() => pets.adopt(entry.slug)),
          onRemove: entry.installed
              ? () => _act(() => pets.remove(entry.slug))
              : null,
        );
      },
    );
  }

  Widget _desktopBody(
    NgColors c,
    NgPets pets,
    List<HermesPetGalleryEntry> visible,
    List<HermesPetGalleryEntry> all,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 320,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _preview(pets),
              const SizedBox(height: 12),
              _controls(c, pets),
            ],
          ),
        ),
        Container(width: 1, color: c.stroke),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                NgSectionLabel(
                  ngL.ng_pets_gallery_hint,
                  trailing: pets.usingCache
                      ? NgPill(ngL.ng_pets_cached, tone: NgTone.neutral)
                      : null,
                ),
                if (all.isNotEmpty) _searchField(c),
                Expanded(
                  child: all.isEmpty
                      ? NgEmpty(
                          icon: Icons.pets_outlined,
                          title: ngL.ng_pets_no_pets,
                          body: pets.galleryLoading || pets.loading
                              ? ngL.ng_pets_loading
                              : null,
                        )
                      : visible.isEmpty
                      ? NgEmpty(icon: Icons.search_off, title: ngL.no_matches)
                      : GridView.builder(
                          padding: const EdgeInsets.only(bottom: 24),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 420,
                                mainAxisExtent: 148,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                              ),
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final entry = visible[index];
                            return _PetTile(
                              key: ValueKey('ng-pet-${entry.slug}'),
                              entry: entry,
                              grid: true,
                              active: entry.slug == pets.gallery?.active,
                              favourite: pets.isFavourite(entry.slug),
                              thumb: pets.thumbFor(entry),
                              onPreview: () => pets.loadThumb(entry),
                              onToggleFavourite: () =>
                                  pets.toggleFavourite(entry.slug),
                              onAdopt: () => _act(() => pets.adopt(entry.slug)),
                              onRemove: entry.installed
                                  ? () => _act(() => pets.remove(entry.slug))
                                  : null,
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _preview(NgPets pets) {
    final sprite = pets.hasSprite;
    return NgCard(
      child: SizedBox(
        height: 200,
        child: Center(
          child: sprite
              ? Semantics(
                  label: ngL.ng_pets,
                  child: HermesPetSprite(
                    key: ValueKey(pets.info?.spritesheetRevision ?? 'pet'),
                    info: pets.info!,
                    bytes: pets.sheetBytes!,
                    state: pets.state,
                  ),
                )
              : pets.loading || pets.sheetLoading
              ? const CircularProgressIndicator()
              : NgEmpty(icon: Icons.pets_outlined, title: ngL.ng_pets_subtitle),
        ),
      ),
    );
  }

  Widget _controls(NgColors c, NgPets pets) {
    final enabled = pets.enabled;
    final scale =
        (_localScale ??
                pets.info?.scale ??
                pets.meta?.scale ??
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
                ? (_) => _act(pets.hide)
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
                    _act(() => pets.setScale(value));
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

  Widget _searchField(NgColors c) {
    return Padding(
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
    );
  }

  String _activeSlug(NgPets pets) {
    final gallery = pets.gallery;
    final entries = gallery?.pets ?? const <HermesPetGalleryEntry>[];
    final active = gallery?.active ?? '';
    // Prefer an installed pet so enabling never waits on a download. The
    // configured slug still wins when it is the one already on disk.
    if (active.isNotEmpty) {
      for (final entry in entries) {
        if (entry.slug == active && entry.installed) return active;
      }
    }
    for (final entry in entries) {
      if (entry.installed) return entry.slug;
    }
    return active;
  }

  Future<void> _showActive() async {
    final pets = _pets!;
    var slug = _activeSlug(pets);
    if (slug.isEmpty) {
      await pets.loadGallery();
      slug = _activeSlug(pets);
    }
    if (slug.isNotEmpty) await pets.adopt(slug);
  }
}

class _PetTile extends StatefulWidget {
  const _PetTile({
    super.key,
    required this.entry,
    required this.active,
    required this.favourite,
    required this.thumb,
    required this.onPreview,
    required this.onToggleFavourite,
    required this.onAdopt,
    required this.onRemove,
    this.grid = false,
  });

  final HermesPetGalleryEntry entry;
  final bool active;
  final bool favourite;
  final bool grid;
  final Uint8List? thumb;
  final VoidCallback onPreview;
  final VoidCallback onToggleFavourite;
  final VoidCallback onAdopt;
  final VoidCallback? onRemove;

  @override
  State<_PetTile> createState() => _PetTileState();
}

class _PetTileState extends State<_PetTile> {
  @override
  void initState() {
    super.initState();
    widget.onPreview();
  }

  @override
  void didUpdateWidget(covariant _PetTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.slug != widget.entry.slug) widget.onPreview();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final entry = widget.entry;
    final thumb = widget.thumb;
    final active = widget.active;
    return NgCard(
      padding: widget.grid
          ? const EdgeInsets.fromLTRB(12, 10, 8, 10)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: widget.grid
          ? _gridContent(c, entry, thumb, active)
          : ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: thumb != null
                      ? Image.memory(thumb, fit: BoxFit.cover)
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
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: ValueKey('ng-pet-favourite-${entry.slug}'),
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onToggleFavourite,
                    icon: Icon(
                      widget.favourite ? Icons.star : Icons.star_border,
                      color: widget.favourite ? c.warning : c.text3,
                    ),
                    tooltip: widget.favourite ? ngL.ng_starred : ngL.ng_pin,
                  ),
                  if (active)
                    Icon(Icons.check_circle, color: c.success)
                  else ...[
                    if (widget.onRemove != null)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.onRemove,
                        icon: const Icon(Icons.delete_outline),
                        tooltip: ngL.ng_pets_remove,
                      ),
                    FilledButton.tonal(
                      onPressed: widget.onAdopt,
                      child: Text(ngL.ng_pets_adopt),
                    ),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _gridContent(
    NgColors c,
    HermesPetGalleryEntry entry,
    Uint8List? thumb,
    bool active,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 48,
                height: 48,
                child: thumb != null
                    ? Image.memory(thumb, fit: BoxFit.cover)
                    : Container(
                        color: c.well,
                        child: Icon(Icons.pets_outlined, color: c.text3),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    entry.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.label.copyWith(color: c.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    active ? ngL.ng_pets_active : entry.slug,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.caption.copyWith(color: c.text3),
                  ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('ng-pet-favourite-${entry.slug}'),
              visualDensity: VisualDensity.compact,
              onPressed: widget.onToggleFavourite,
              icon: Icon(
                widget.favourite ? Icons.star : Icons.star_border,
                size: 18,
                color: widget.favourite ? c.warning : c.text3,
              ),
              tooltip: widget.favourite ? ngL.ng_starred : ngL.ng_pin,
            ),
          ],
        ),
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (active)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle, size: 16, color: c.success),
                  const SizedBox(width: 6),
                  Text(
                    ngL.ng_pets_active,
                    style: NgType.caption.copyWith(color: c.success),
                  ),
                ],
              )
            else ...[
              if (widget.onRemove != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onRemove,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  tooltip: ngL.ng_pets_remove,
                ),
              FilledButton.tonal(
                onPressed: widget.onAdopt,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: Text(ngL.ng_pets_adopt),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
