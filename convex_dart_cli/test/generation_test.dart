import 'package:convex_dart_cli/src/types.dart';
import 'package:dart_style/dart_style.dart';
import 'package:test/test.dart';

void main() {
  test(
    'generates and formats a mapped spec with shared literal unions',
    () async {
      Map<String, Object?> function(String identifier) => {
        'functionType': 'Query',
        'identifier': identifier,
        'visibility': {'kind': 'public'},
        'args': {
          'type': 'object',
          'value': {
            'status': {
              'fieldType': {
                'type': 'union',
                'value': [
                  {'type': 'literal', 'value': 'open'},
                  {'type': 'literal', 'value': 'done'},
                ],
              },
              'optional': false,
            },
          },
        },
        'returns': {'type': 'string'},
      };

      final spec = FunctionsSpecMapper.fromMap({
        'url': 'https://example.convex.cloud',
        'functions': [
          function('tasks.ts:listTasks'),
          function('tasks.ts:findTasks'),
          {
            ...function('tasks.ts:internalTasks'),
            'visibility': {'kind': 'internal'},
          },
          {'functionType': 'HttpAction', 'method': 'GET', 'path': '/health'},
        ],
      });
      final context = ClientBuildContext();
      await spec.build(context, publicSerialize: true);

      final paths = context.outputs.keys.map(
        (path) => path.replaceAll('\\', '/'),
      );
      expect(
        paths,
        containsAll([
          'client.dart',
          'schema.dart',
          'literals.dart',
          'functions/tasks/list_tasks.dart',
          'functions/tasks/find_tasks.dart',
        ]),
      );
      expect(paths, isNot(contains('functions/tasks/internal_tasks.dart')));
      expect(context.outputs['client.dart'], contains('listTasksStream'));
      expect(context.outputs['client.dart'], contains(r'get$health'));
      // Equal unions decoded for different functions must share one generated enum.
      expect(
        RegExp(r'\benum\s+').allMatches(context.outputs['literals.dart']!),
        hasLength(1),
      );

      final formatter = DartFormatter(
        languageVersion: DartFormatter.latestLanguageVersion,
      );
      for (final entry in context.outputs.entries) {
        expect(
          () => formatter.format(entry.value),
          returnsNormally,
          reason: entry.key,
        );
      }
    },
  );
}
