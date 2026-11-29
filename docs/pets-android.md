# Pets on Android

Hermes Desktop shows an animated mascot ("pet") that reacts to agent activity.
Ares renders the same pet from the gateway's `pet.*` JSON-RPC family — there is
no HTTP/OpenAI endpoint for pets, and the pet state itself is computed on the
client.

## Gateway surface

The methods used here are served by Hermes' interactive sidecar over `/api/ws`,
not by the gateway's session authority. They are therefore capability-gated:
`PetsGatewayClient` probes with `pet.info.meta` and treats `-32601` as "this
gateway has no pets". A domain error still proves the family exists.

| Method | Use in Ares |
| --- | --- |
| `pet.info.meta` | cheap probe; revision/scale/active slug |
| `pet.info` | spritesheet bytes + frame geometry; `knownRevision` makes bytes send-once |
| `pet.gallery`, `pet.thumb` | petdex picker and previews |
| `pet.select`, `pet.remove`, `pet.disable`, `pet.scale` | picker actions |
| `pet.changed` event | refresh when the pet changes on another surface |

The gateway's activity → animation mapping is seven states (`idle`, `waiting`,
`review`, `run`, `wave`, `jump`, `failed`). `NgPets` derives them from the
socket events Ares already receives and returns to `idle` after a short timer.

## Caching

A spritesheet is several megabytes and may take seconds to produce. Three
layers keep the page responsive:

1. `NgJsonCache` (SharedPreferences) holds metadata, geometry and the gallery
   with a TTL. A stale entry is still used when the gateway is slow or offline.
2. `PetSpriteCache` (disk, `path_provider`) stores spritesheet bytes under a
   filename containing `spritesheetRevision`, plus gallery thumbnails. A new
   revision can never be confused with an old one; old revisions are pruned.
3. `pet.info(knownRevision: ...)` lets the gateway omit unchanged bytes, so a
   refresh after a scale change is a metadata-only call.

Cache failures are always misses: the page falls back to the gateway rather
than depending on a healthy cache.

## Files

- `lib/core/models/hermes_pet.dart` — gateway DTOs and sheet geometry helpers
- `lib/core/services/pets_gateway_client.dart` — RPC family client
- `lib/core/services/pet_sprite_cache.dart` — disk cache
- `lib/core/widgets/hermes_pet_sprite.dart` — animated spritesheet renderer
- `lib/nextgen/data/ng_pets.dart` — per-gateway controller and cache orchestration
- `lib/nextgen/ui/pets_page.dart` — management page, reachable from the right sidebar
