# Abyssal Engine

Núcleo **desacoplado** de la app: Dart puro (sin Flutter, sin `dart:ui`). Toda la red, el parsing, la mezcla del feed, el almacenamiento offline y la telemetría viven aquí; los widgets solo **leen** un feed ya hecho y **llaman** a métodos del motor.

```
lib/engine/
├── models/       abyssal_item.dart · source_descriptor.dart
├── adapters/     source_adapter.dart (interfaz + registro dinámico)
│                 json_listing_adapter · atom_youtube_adapter · rss_adapter
│                 html_comics_adapter · dynamic_extractor_adapter (+ extractor_spec)
├── resolver/     media_resolver.dart · embed_rules.dart
├── stream/       flat_stream_mixer.dart · preference_model.dart
├── storage/      offline_vault_manager.dart
├── telemetry/    session_tracker.dart
├── core/         http_gateway · network · clock · diagnostics · hash · text_utils
└── abyssal_engine.dart   ← fachada: lo único que necesita la UI
lib/engine.dart            ← barril: `import 'package:abyssal/engine.dart';`
lib/bridge/                ← pegamento Flutter (connectivity_plus, path_provider, Log de la app)
```

## Flujo
```
URL pegada ─► AdapterRegistry.detect ─► SourceDescriptor (adaptador + endpoint)
refreshAll ─► AdapterRegistry.fetch (en paralelo) ─► List<AbyssalItem> ─► OfflineVaultManager.decorate
           ─► FlatStreamMixer.ingest (pozo) ─► ensureAhead ─► feed plano (solo-añadir)
UI.onVisible(i) ─► SessionTracker + FlatStreamMixer.updateCursor + MediaResolver.enrich (próximos 4)
```

## Módulos

### `models/abyssal_item.dart` — un único modelo
`AbyssalItem` normaliza cualquier contenido. Campos clave: `format` (`video16x9`, `video9x16`, `comicChapter`, `gallery`, `textPost`), `aspectRatio` (ancho/alto; 16:9 ≈ 1.778, 9:16 ≈ 0.5625, cómic ≈ 0.70), `thumbnail`, `video` (directo / HLS / embed / página), `pages` (secuencia **ordenada** de imágenes), `offline` (`onlineOnly`, `wifiCached`, `vaulted`) y `affinity` (0‥1, 0.5 = neutra). El `id` es un FNV-1a de 64 bits sobre `(fuente|url)`: estable entre plataformas y versiones.

### `adapters/` — conectores
`SourceAdapter` = `match(url)` (barato, solo mira la URL) + `configure(url)` (resuelve feed/canal/endpoint) + `fetch(source)`. `AdapterRegistry` es **dinámico**: `register / unregister` en caliente, `detect(texto)` prueba por confianza y se queda con el primero que devuelve items reales; `fetch` nunca lanza y reporta a telemetría.

| Conector | id | Qué cubre |
|---|---|---|
| JSON | `json` | Reddit (listing/galería/vídeo), Bluesky, Mastodon, Lemmy (v3→v4), Hacker News, JSON genérico |
| Atom/YouTube | `atom_youtube` | Canales (`@handle`, `/channel`, `/c`), listas, vídeos y Shorts (9:16) |
| RSS | `rss` | RSS 2.0 / Atom / RDF / JSON Feed + autodescubrimiento en cualquier web |
| HTML/Cómics | `html_comics` | Página de capítulo (páginas ordenadas), serie (un item por capítulo), rejilla de tarjetas con puerta de calidad |
| Dinámico | `dynamic` | Recetas **declarativas** (`ExtractorSpec`) en caliente |

**Extractor dinámico controlado:** sin código arbitrario. Selectores CSS (`h2 a@href`, `img@data-src || img@src`) o rutas JSON (`data.items[*].url`), `allowHosts` obligatorio (se bloquea la consulta y se descartan URLs fuera de la lista), tope de items (≤200) y de bytes (≤5 MB), validación de la receta (`validate()`).

> **Reddit:** desde mayo de 2026 el `.json` anónimo da 403 y el RSS cerró el 13/11/2026. El perfil `reddit` se conserva para endpoints compatibles (OAuth vía `params.headers`, espejos).

### `resolver/media_resolver.dart`
- **Miniaturas limpias:** descarta iconos/logos/avatares/anuncios, sube resolución (Pinterest `/736x/`, WordPress sin `-150x150`, YouTube `hqdefault`, Imgur).
- **Secuencias ordenadas:** recoge imágenes (lazy-load `data-src`, `srcset` más grande), elige el contenedor más profundo que concentre ≥75 % de las imágenes, respeta el orden del DOM salvo numeración clara en los nombres.
- **Reproducción mínima en sitio:** `planFor(item)` → `PlaybackPlan` (`direct`, `hls`, `embedHtml`, `page`) con cabeceras `Referer`, HTML del iframe y `baseUrl` (evita el error 153 de YouTube). La UI solo ejecuta el plan.
- `enrich(item)`: mira dentro del enlace (og:video, `<video>`, JSON-LD, iframes conocidos, `twitter:player`).
- `EmbedRules`: YouTube, TikTok, Vimeo, Dailymotion, Streamable, Pornhub (embeds oficiales). Un sitio nuevo = una regla.

### `stream/flat_stream_mixer.dart`
Feed **plano**, sin categorías. Pozo de candidatos → entrega ponderada sin reemplazo:
`peso = pesoFuente × (0.5 + 1.5·afinidad) × frescura × (visto ? 0.12 : 1) × diversidad`.
Diversidad: penaliza repetir fuente (×0.30 seguida, ×0.65 reciente) y formato. Las preferencias (`PreferenceModel`) se aprenden **solo en local** de like/skip/vault/dwell y se persisten.

**Online → Offline sin reiniciar el scroll:** la lista entregada es *solo-añadir*. Al perder la red solo se añade un `MarkerEntry('Buceando...')` al final y, a partir de ahí, solo se entregan items con copia local (`wifiCached`/`vaulted`); si se agotan, se **reciclan** los ya vistos (con `occurrence` en la clave) y al final un único marcador de fin. Al volver la red: marcador "Volviendo a la superficie". `updateItem` cambia datos en su sitio (misma posición y misma `key`). Cuando el pozo baja de `lowWater` emite `RefillRequest` (con enfriamiento).

### `storage/offline_vault_manager.dart`
- **Caché Wi-Fi** (efímera): solo con `NetworkState.wifi`, miniatura + primeras N páginas, tope de tamaño con expulsión LRU, máximo por recurso.
- **Bóveda** (permanente): descarga completa de miniatura, **todas** las páginas y vídeo directo (mp4/webm). HLS/embed no se descargan (se avisa). Estados `complete / partial / failed`; reintentable. Reutiliza lo ya cacheado.
- **Exportar/importar `.json`:** solo metadatos (sin rutas del dispositivo); importar no duplica ids; `rehydrate` vuelve a descargar los binarios.
- Escrituras serializadas y atómicas (`.tmp` + rename); descargas por streaming con `.part`.

### `telemetry/session_tracker.dart`
Todo local. **Profundidad** = máximo índice alcanzado; **odómetro** Planeta (<60) → Órbita (<200) → Espacio (configurable); **descanso**: aviso tras N min de uso *activo* (la inactividad no cuenta; una pausa larga cuenta como descanso; `snoozeRest`); **diagnóstico por conector** (consultas, % éxito, items, bytes, ms, errores de parseo, último error, últimos 50 registros) y `diagnosticsText()`.

## Cómo extenderlo
- **Nuevo conector:** `class MiAdapter extends SourceAdapter` → `registry.register(MiAdapter())`.
- **Nuevo sitio de vídeo:** una regla en `EmbedRules.forUrl`.
- **Sitio concreto sin código:** `engine.addExtractorSpec(ExtractorSpec(...))`.

## Conectar la UI (siguiente paso)
Las pantallas actuales siguen usando `lib/services/engine.dart` (versión anterior). Para migrar: `final host = await EngineHost.create();` y construir el `PageView` con `host.entries` (ver el ejemplo en `lib/bridge/engine_host.dart`). `ItemEntry` → tarjeta según `item.format` y `engine.playbackFor(item)`; `MarkerEntry` → separador con `label`.

## Pruebas
`make test` → 99 tests (modelos, adaptadores con muestras reales de RSS/Atom/Reddit/Bluesky/Mastodon/Lemmy/HN/cómics, resolver, mezclador incl. transición Online→Offline, bóveda y caché con disco real, telemetría con reloj falso, integración de la fachada y el cliente HTTP contra un servidor local). Verificado con `xml` 6.5 y 7.2.

**No verificado en este entorno:** `lib/bridge/*` (necesita Flutter + Android) y las pantallas. Se compilan al hacer `make run`.
