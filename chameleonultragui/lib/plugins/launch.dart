import 'dart:convert';

import 'plugin.dart';

/// A request to run an installed plugin, parsed from
/// `chameleonultra://plugin/run?id=<id>&repo=<url>&input=<text>`
/// (`cugui://` works too, like every other deep link).
///
/// `id` matches a marketplace listing ID or a local plugin ID. Listing IDs are
/// only unique per repository, so `repo` (the marketplace repository URL)
/// picks one when several installed plugins share the ID. `input` is optional
/// UTF-8 text (max [maxInputBytes]) the plugin reads with
/// `chameleon.launch.input()`.
/// Links never run code on their own: the GUI always asks first.
class PluginLaunch {
  static const maxInputBytes = 64 * 1024;

  final String id;
  final String? repository;
  final String? input;

  const PluginLaunch(this.id, this.input, {this.repository});

  /// Returns null when [uri] is not a plugin launch link.
  /// Throws [FormatException] when it is one but is malformed.
  /// The caller has already checked the scheme.
  static PluginLaunch? parse(Uri uri) {
    if (uri.host.toLowerCase() != 'plugin') return null;
    if (uri.path != '/run') throw const FormatException('Unknown plugin link');
    final id = uri.queryParameters['id']?.trim() ?? '';
    if (id.isEmpty) throw const FormatException('Missing plugin id');
    final repository = uri.queryParameters['repo']?.trim();
    final input = uri.queryParameters['input'];
    if (input != null && utf8.encode(input).length > maxInputBytes) {
      throw const FormatException('Plugin link input is too long');
    }
    return PluginLaunch(
      id,
      input,
      repository: repository == null || repository.isEmpty ? null : repository,
    );
  }

  /// Marketplace plugins match their listing ID (and [repository] when
  /// given), local ones their own ID. Throws [FormatException] when several
  /// installed plugins match, instead of guessing by saved order.
  Plugin? find(Iterable<Plugin> plugins) {
    final matches = plugins.where((plugin) {
      final source = plugin.source;
      if (source != null && source.id == id) {
        return repository == null ||
            _sameRepository(source.repository, repository!);
      }
      return repository == null && plugin.id == id;
    }).toList();
    if (matches.length > 1) {
      throw const FormatException(
        'Several installed plugins use this id; add repo= to the link',
      );
    }
    return matches.firstOrNull;
  }

  /// Scheme and host are case-insensitive; the path is not, since Git
  /// servers may treat `/Tools` and `/tools` as different repositories.
  static bool _sameRepository(String a, String b) {
    String norm(String url) {
      final uri = Uri.tryParse(url.trim());
      if (uri == null) return url.trim();
      final path = uri.path
          .replaceFirst(RegExp(r'/+$'), '')
          .replaceFirst(RegExp(r'\.git$'), '');
      return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}'
          '${uri.hasPort ? ':${uri.port}' : ''}$path';
    }

    return norm(a) == norm(b);
  }
}
