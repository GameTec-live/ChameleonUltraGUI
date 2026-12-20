import 'package:chameleonultragui/plugins/launch.dart';
import 'package:chameleonultragui/plugins/plugin.dart';
import 'package:flutter_test/flutter_test.dart';

Plugin _plugin(String name, {String? id, PluginSource? source}) =>
    Plugin(id: id, name: name, code: 'return', source: source);

void main() {
  test('parses id, repo and input', () {
    final launch = PluginLaunch.parse(
      Uri.parse(
        'chameleonultra://plugin/run?id=demo&repo=https%3A%2F%2Fgithub.com%2Fa%2Fb&input=hi',
      ),
    )!;
    expect(launch.id, 'demo');
    expect(launch.repository, 'https://github.com/a/b');
    expect(launch.input, 'hi');
  });

  test('ignores other links and rejects malformed ones', () {
    expect(PluginLaunch.parse(Uri.parse('chameleonultra://slots')), isNull);
    expect(
      () => PluginLaunch.parse(Uri.parse('cugui://plugin/run')),
      throwsFormatException,
    );
  });

  test('limits input by UTF-8 bytes, not characters', () {
    final ascii = 'a' * PluginLaunch.maxInputBytes;
    expect(
      PluginLaunch.parse(
        Uri(
          scheme: 'chameleonultra',
          host: 'plugin',
          path: '/run',
          queryParameters: {'id': 'x', 'input': ascii},
        ),
      ),
      isNotNull,
    );
    final wide = '€' * (PluginLaunch.maxInputBytes ~/ 3 + 1); // 3 bytes each
    expect(
      () => PluginLaunch.parse(
        Uri(
          scheme: 'chameleonultra',
          host: 'plugin',
          path: '/run',
          queryParameters: {'id': 'x', 'input': wide},
        ),
      ),
      throwsFormatException,
    );
  });

  group('find', () {
    final a = _plugin(
      'A',
      source: (
        repository: 'https://github.com/one/repo',
        id: 'demo',
        version: '1',
      ),
    );
    final b = _plugin(
      'B',
      source: (
        repository: 'https://github.com/two/repo',
        id: 'demo',
        version: '1',
      ),
    );
    final local = _plugin('Local', id: 'local-id');

    test('matches a unique listing id or local id', () {
      expect(const PluginLaunch('demo', null).find([a, local]), a);
      expect(const PluginLaunch('local-id', null).find([a, local]), local);
      expect(const PluginLaunch('missing', null).find([a, local]), isNull);
    });

    test('rejects ambiguous listing ids without repo', () {
      expect(
        () => const PluginLaunch('demo', null).find([a, b]),
        throwsFormatException,
      );
    });

    test('repo picks the right plugin, tolerating .git and trailing slash', () {
      expect(
        const PluginLaunch(
          'demo',
          null,
          repository: 'https://github.com/two/repo.git/',
        ).find([a, b]),
        b,
      );
      expect(
        const PluginLaunch(
          'demo',
          null,
          repository: 'https://github.com/x/y',
        ).find([a, b]),
        isNull,
      );
    });

    test('repo path keeps its case; scheme and host do not', () {
      final upper = _plugin(
        'Upper',
        source: (
          repository: 'https://git.example.com/Tools',
          id: 'demo',
          version: '1',
        ),
      );
      final lower = _plugin(
        'Lower',
        source: (
          repository: 'https://git.example.com/tools',
          id: 'demo',
          version: '1',
        ),
      );
      expect(
        const PluginLaunch(
          'demo',
          null,
          repository: 'HTTPS://Git.Example.com/tools',
        ).find([upper, lower]),
        lower,
      );
      expect(
        const PluginLaunch(
          'demo',
          null,
          repository: 'https://git.example.com/Tools.git',
        ).find([upper, lower]),
        upper,
      );
    });
  });
}
