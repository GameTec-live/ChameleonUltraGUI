import 'dart:convert';

import 'package:http/http.dart' as http;

/// Whether [latest] is built on top of [installed] in [repository]. False for
/// modified, newer and unknown builds, or if GitHub can't be asked.
Future<bool> isOlderCommit(
  String installed,
  String latest,
  String repository,
) async {
  if (!RegExp(r'^[0-9a-f]{7,40}$').hasMatch(installed)) {
    return false;
  }

  try {
    // Only the first page lists every changed file, so ask for the second one
    final response = await http.get(
      Uri.parse(
        "https://api.github.com/repos/$repository/compare/$installed...$latest?per_page=1&page=2",
      ),
    );
    return switch (json.decode(response.body)) {
      {'status': 'ahead'} => true,
      _ => false,
    };
  } catch (_) {
    return false;
  }
}
