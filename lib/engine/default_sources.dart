import 'package:abyssal/engine/models/source_descriptor.dart';

/// Fuentes con acceso abierto que se instalan en la primera ejecución.
class DefaultSources {
  static List<SourceDescriptor> all() {
    final discover = Uri.encodeComponent('at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot');
    SourceDescriptor json(String id, String name, String url, String endpoint, String profile) => SourceDescriptor(
        id: id, adapterId: 'json', url: url, endpoint: endpoint, name: name, params: {'profile': profile});
    return [
      json('p_bsky_discover', 'Bluesky · Discover', 'https://bsky.app/profile/bsky.app/feed/whats-hot',
          'https://public.api.bsky.app/xrpc/app.bsky.feed.getFeed?feed=$discover&limit=50', 'bluesky'),
      json('p_hn', 'Hacker News', 'https://news.ycombinator.com', 'https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=40', 'hn'),
      json('p_masto_trends', 'Mastodon · Tendencias', 'https://mastodon.social/explore', 'https://mastodon.social/api/v1/trends/statuses?limit=40', 'mastodon'),
      json('p_masto_photo', 'Mastodon · #photography', 'https://mastodon.social/tags/photography',
          'https://mastodon.social/api/v1/timelines/tag/photography?limit=40', 'mastodon'),
      json('p_lemmy_all', 'Lemmy · All', 'https://lemmy.world', 'https://lemmy.world/api/v3/post/list?type_=All&sort=Hot&limit=40', 'lemmy'),
    ];
  }
}
