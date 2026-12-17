// ignore_for_file: constant_identifier_names

import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:dart_mappable/dart_mappable.dart';
import 'package:dart_style/dart_style.dart';
import 'package:equatable/equatable.dart';
import 'package:path/path.dart' as path;
import 'package:recase/recase.dart';

part 'types.mapper.dart';

final deepEqual = DeepCollectionEquality.unordered();
final formatter = DartFormatter(
  languageVersion: DartFormatter.latestLanguageVersion,
);

const _generatedCodeImport =
    "import 'package:convex_dart/convex_dart_for_generated_code.dart';";

String _dartString(String value) => jsonEncode(value).replaceAll(r'$', r'\$');

String _fileSegment(String name) {
  final segment = name.snakeCase.replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
  if (!RegExp(r'[a-z0-9]').hasMatch(segment)) {
    throw FormatException('Cannot generate a Dart filename for $name');
  }
  return segment;
}

class ClientBuildContext {
  final Map<String, String> outputs = {};
  final Set<JsLiteral> literals = {};
  // ignore: library_private_types_in_public_api
  final Set<_LiteralsUnion> enums = {};
  final Set<String> tables = {};
  ClientBuildContext();
}

class FunctionBuildContext {
  final StringBuffer headerBuffer = StringBuffer();
  final StringBuffer functionBuffer = StringBuffer();
  final StringBuffer typedefBuffer = StringBuffer();
  final TempNameAllocator tempNames = TempNameAllocator();
  final Set<String> tables = {};
  bool usesLiterals = false;

  final ClientBuildContext clientContext;
  FunctionBuildContext(this.clientContext);

  void resetTempNames() {
    tempNames.reset();
  }
}

class TempNameAllocator {
  int _next = 0;

  String next() {
    return "value${_next++}";
  }

  void reset() {
    _next = 0;
  }
}

/// A simple wrapper around a function spec that provides some helper utilities
/// for importing the function in other generated files.
class BuiltFunctionSpec {
  final int index;
  final FunctionSpec function;
  BuiltFunctionSpec({required this.index, required this.function});

  /// The parts of the path to the function
  List<String> get parts => function.moduleParts;

  /// Relative path to the function from the root of the generated files
  String get importPath => "functions/${function.pathParts.join("/")}";
  String get prefix => 'fn_${_fileSegment(function.functionName)}_$index';
  // The names of the function that are in this file
  List<String> get functionNames => [
    function.functionName,
    if (function.functionType == "Query") "${function.functionName}Stream",
  ];
  String? get streamFunctionName => function.functionType == "Query"
      ? "${function.functionName}Stream"
      : null;
}

@MappableClass()
class FunctionsSpec with FunctionsSpecMappable {
  final String url;
  final List<BaseFunctionSpec> functions;

  FunctionsSpec(this.url, this.functions);

  Future<void> build(
    ClientBuildContext context, {
    required bool publicSerialize,
  }) async {
    final validFunctionSpecs = <BuiltFunctionSpec>[];

    // Create the functions
    for (final (index, function)
        in functions.whereType<FunctionSpec>().indexed) {
      if (function.visibility.kind == VisibilityType.internal) {
        continue;
      }
      try {
        // Build the function
        final functionContext = FunctionBuildContext(context);
        function.build(functionContext, publicSerialize: publicSerialize);
        // Combine the code
        final code =
            "${functionContext.headerBuffer}"
            "\n${functionContext.functionBuffer}"
            "\n${functionContext.typedefBuffer}";
        // Add the code to the context
        final filePath = path.joinAll(["functions", ...function.pathParts]);
        if (context.outputs.containsKey(filePath)) {
          throw StateError('Multiple functions generate $filePath');
        }
        context.outputs[filePath] = code;

        validFunctionSpecs.add(
          BuiltFunctionSpec(index: index, function: function),
        );
      } catch (error, stackTrace) {
        Error.throwWithStackTrace(
          StateError(
            'Failed to generate ${function.convexFunctionIdentifier}: $error',
          ),
          stackTrace,
        );
      }
    }

    final httpFunctions = functions.whereType<HttpFunctionSpec>().where(
      (function) => function.method != HttpMethod.OPTIONS,
    );

    // Create the client.dart file
    buildClient(context, httpFunctions, validFunctionSpecs);
    // Create the schema.dart file
    _buildSchema(context);
    // Create the literals.dart file
    _buildLiterals(context);
    // Format the code
    for (final entry in context.outputs.entries) {
      context.outputs[entry.key] = formatter.format(
        entry.value,
        uri: entry.key,
      );
    }
  }

  void _buildSchema(ClientBuildContext context) {
    final schemaBuffer = StringBuffer();
    if (context.tables.isNotEmpty) {
      schemaBuffer.writeln(_generatedCodeImport);
    }
    for (final tableName in context.tables) {
      final typeName = '${tableName.pascalCase}Id';
      schemaBuffer.writeln("""
class const $typeName(@override final String name) implements TableId {
  static const String tableName = ${_dartString(tableName)};

  @override
  bool operator ==(Object other) => other is $typeName && name == other.name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}
""");
    }
    context.outputs[path.join("schema.dart")] = schemaBuffer.toString();
  }

  void buildClient(
    ClientBuildContext context,
    Iterable<HttpFunctionSpec> httpFunctions,
    Iterable<BuiltFunctionSpec> builtFunctionSpecs,
  ) {
    final httpMethods = httpFunctions
        .map((function) => function.build())
        .join('\n');
    final functionImports = builtFunctionSpecs
        .sortedBy((spec) => spec.importPath)
        .map(
          (spec) =>
              "import '${spec.importPath}' as ${spec.prefix} show ${spec.functionNames.join(', ')};",
        );

    final tree = TreeNode();
    for (final spec in builtFunctionSpecs) {
      var root = tree;
      for (final part in spec.parts) {
        final node = root.children.putIfAbsent(part.camelCase, TreeNode.new);
        if (node is! TreeNode) {
          throw StateError(
            "Unable to build API: A function cannot have the same name as a folder. Found both a folder and a function named '$part'. Example conflict: 'api/foo/anotherQuery1.dart' (folder) and 'api/foo.dart' (file).",
          );
        }
        root = node;
      }
      final name = spec.function.functionName;
      if (root.children.containsKey(name)) {
        throw StateError(
          'Duplicate Dart API member $name in ${spec.parts.join('/')}',
        );
      }
      root.children[name] = LeafNode(spec);
    }

    // Create the client.dart file
    context.outputs[path.join("client.dart")] =
        """
import 'dart:async';
${httpFunctions.any((function) => function.acceptsBody) ? "import 'dart:convert';" : ''}

import 'package:convex_dart/convex_dart_for_generated_code.dart' as internal;
${httpFunctions.isNotEmpty ? "import 'package:http/http.dart' as http;" : ''}

${functionImports.join('\n')}

class ConvexClient {
  /// Initializes the ConvexClient singleton instance. Calling this method more than once will have no effect.
  /// 
  /// [logging] turns on diagnostic output from the native Rust client—WebSocket
  /// reconnects, subscriptions, auth, and other SDK internals. This is not the
  /// same as function logs in the Convex dashboard; those stay on the server.
  /// When enabled, messages go to the platform log: Logcat on Android (tag
  /// `ConvexMobile`), Xcode Console / os_log on iOS, and stderr on desktop.
  /// 
  /// [onStateChange] is a callback that will be called when the WebSocket state changes.
  static Future<void> init({required bool logging, FutureOr<void> Function(internal.WebSocketState)? onStateChange}) async {
    await internal.InternalConvexClient.init(
      deploymentUrl: ${_dartString(url)},
      logging: logging,
      onStateChange: onStateChange,
    );
  }

  /// Set auth for use when calling Convex functions.
  ///
  /// Set it with a token that you get from your auth provider via their login
  /// flow. If `None` is passed as the token, then auth is unset (logging
  /// out).
  ///
  /// Internally this wraps the static token in a trivial callback and the
  /// same token is re-sent on websocket reconnect.
  ///
  /// Prefer [setAuthCallback] - it will allow fetching a
  /// fresh token after a websocket reconnect. That's important because
  /// the original token might have expired while the socket was
  /// disconnected.
  Future<void> setAuth({required String? token}) async {
    await internal.InternalConvexClient.instance.setAuth(token: token);
  }

  /// Set an auth token fetcher callback for use when calling Convex
  /// functions.
  ///
  /// The callback is invoked immediately (with `force_refresh=false`) and
  /// again on every websocket reconnect (with `force_refresh=true`),
  /// allowing dynamic token refresh.
  ///
  /// Pass [null] to clear the callback and log out.
  Future<void> setAuthCallback({
    required FutureOr<String> Function(bool)? fetcher,
  }) async {
    await internal.InternalConvexClient.instance.setAuthCallback(
      fetcher: fetcher,
    );
  }

  static const String httpUrl = ${_dartString(url.replaceAll(RegExp(r'\.cloud$'), '.site'))};

  $httpMethods

}


${tree.children.isNotEmpty ? "const api = ${tree.build()};" : ""}
    """;
  }

  void _buildLiterals(ClientBuildContext context) {
    final literalsBuffer = StringBuffer();
    if (context.enums.isNotEmpty || context.literals.isNotEmpty) {
      literalsBuffer.writeln(_generatedCodeImport);
    }

    for (final $enum in context.enums) {
      literalsBuffer.writeln($enum.enumCode(context));
    }
    final literalNames = <String>{};
    for (final literal in context.literals) {
      if (!literalNames.add(literal.literalTypeName)) {
        throw StateError(
          'Multiple Convex literals generate ${literal.literalTypeName}',
        );
      }
      literalsBuffer.writeln(literal._literalCode);
    }
    context.outputs[path.join("literals.dart")] = literalsBuffer.toString();
  }
}

sealed class BaseNode {}

class TreeNode extends BaseNode {
  final children = <String, BaseNode>{};
  TreeNode();

  String build() {
    final buffer = StringBuffer("(\n");
    for (final child in children.entries) {
      switch (child.value) {
        case TreeNode treeNode:
          buffer.write("${child.key}: ${treeNode.build()},\n");

        case LeafNode(:final function):
          buffer.write(
            "${function.function.functionName}: ${function.prefix}.${function.function.functionName},\n",
          );
          if (function.streamFunctionName != null) {
            buffer.write(
              "${function.streamFunctionName}:  ${function.prefix}.${function.streamFunctionName},\n",
            );
          }
      }
    }
    buffer.write(")");
    return buffer.toString();
  }
}

class LeafNode extends BaseNode {
  final BuiltFunctionSpec function;
  LeafNode(this.function);
}

@MappableEnum(mode: ValuesMode.named)
enum VisibilityType {
  @MappableValue('public')
  public,
  @MappableValue('internal')
  internal,
}

@MappableClass()
class Visibility with VisibilityMappable {
  final VisibilityType kind;
  const Visibility(this.kind);
}

class EmptyObjectToAnyHook extends MappingHook {
  const EmptyObjectToAnyHook();
  @override
  dynamic afterDecode(dynamic value) {
    if (value == null) {
      return JsAny("any");
    }
    if (value is JsObject && value.value.isEmpty) {
      return JsAny("any");
    }
    return value;
  }
}

@MappableEnum(mode: ValuesMode.named)
enum HttpMethod {
  @MappableValue('GET')
  GET,
  @MappableValue('POST')
  POST,
  @MappableValue('PUT')
  PUT,
  @MappableValue('DELETE')
  DELETE,
  @MappableValue('OPTIONS')
  OPTIONS,
  @MappableValue('PATCH')
  PATCH,
}

@MappableClass()
sealed class BaseFunctionSpec with BaseFunctionSpecMappable {
  final String functionType;
  const BaseFunctionSpec(this.functionType);
}

@MappableClass(discriminatorValue: HttpFunctionSpec.checkType)
class HttpFunctionSpec extends BaseFunctionSpec with HttpFunctionSpecMappable {
  final HttpMethod method;
  final String path;
  const HttpFunctionSpec(super.functionType, this.method, this.path);
  static bool checkType(dynamic value) {
    return value is Map && value['functionType'] == 'HttpAction';
  }

  bool get acceptsBody =>
      method != HttpMethod.GET && method != HttpMethod.OPTIONS;

  String build() {
    if (method == HttpMethod.OPTIONS) {
      throw StateError("OPTIONS requests are not supported");
    }
    final hasSuffix = path.endsWith('*');
    final route = hasSuffix ? path.substring(0, path.length - 1) : path;
    final verb = method.name.toLowerCase();
    final methodName = verb + stringToDart(path).pascalCase;
    final quotedRoute = _dartString(route);
    final escapedRoute = quotedRoute.substring(1, quotedRoute.length - 1);
    return '''
static Future<http.Response> $methodName({
  Map<String, String>? headers,
  ${hasSuffix ? "String suffix = ''," : ''}
  ${acceptsBody ? 'Object? body, Encoding? encoding,' : ''}
}) {
  final uri = Uri.parse("\$httpUrl$escapedRoute${hasSuffix ? r'$suffix' : ''}");
  return http.$verb(uri, headers: headers, ${acceptsBody ? 'body: body, encoding: encoding,' : ''});
}
''';
  }
}

@MappableClass(discriminatorValue: FunctionSpec.checkType)
class FunctionSpec extends BaseFunctionSpec with FunctionSpecMappable {
  @MappableField(hook: EmptyObjectToAnyHook())
  final JsType args;
  @MappableField(hook: EmptyObjectToAnyHook())
  final JsType returns;
  final String identifier;
  final Visibility visibility;

  const FunctionSpec(
    this.args,
    this.identifier,
    this.visibility,
    super.functionType, [
    this.returns = const JsAny("any"),
  ]);

  static bool checkType(dynamic value) {
    return value is Map && value['functionType'] != 'HttpAction';
  }

  List<String> get moduleParts =>
      convexFunctionIdentifier.split(':').first.split('/');

  List<String> get pathParts => [
    ...moduleParts.map(_fileSegment),
    '${_fileSegment(functionName)}.dart',
  ];

  String get functionName {
    return identifier.split(":").last;
  }

  String get convexFunctionIdentifier {
    // folder/file.ts:fnName
    // remove the .ts
    return identifier.replaceAll(RegExp(r"\.[^.:\s]+(?=:)"), "");
  }

  // The name of the typedef for the arguments
  // e.g. "MyFunctionArgs or void"
  String? get argsTypeName {
    switch (args) {
      case JsAny():
        return null;
      case JsObject():
        return "${functionName.pascalCase}Args";
      default:
        throw UnimplementedError(
          "Unsupported argument type: ${args.type} for the function $functionName.",
        );
    }
  }

  String get returnsTypeName => "${functionName.pascalCase}Response";

  void build(FunctionBuildContext context, {required bool publicSerialize}) {
    final serializeMethodName = publicSerialize ? "serialize" : "_serialize";
    final deserializeMethodName = publicSerialize
        ? "deserialize"
        : "_deserialize";

    final importPathPrefix = List.generate(
      pathParts.length,
      (index) => "..",
    ).join("/");

    context.headerBuffer.writeln(_generatedCodeImport);

    switch (args) {
      case JsAny():
        break;
      case JsObject obj:
        context.typedefBuffer.write(
          "typedef $argsTypeName = ${obj.dartType(context)};",
        );
      default:
        throw ArgumentError(
          'Function arguments must be either JsAny (for dynamic/any type) or JsObject (for structured object types). '
          'Found: ${args.type} for the function $functionName.',
        );
    }

    final JsObject returnsObject = switch (returns) {
      JsObject obj => obj,
      _ => JsObject({"body": JsField(returns, false)}, "object"),
    };
    context.typedefBuffer.write(
      "typedef $returnsTypeName = ${returnsObject.dartType(context)};",
    );

    final operationType = switch (functionType) {
      "Query" => "query",
      "Mutation" => "mutation",
      "Action" => "action",
      _ => throw UnimplementedError("Unsupported function type: $functionType"),
    };

    context.functionBuffer.writeln('''
Future<$returnsTypeName> $functionName(${argsTypeName != null ? "$argsTypeName args" : ""}) async {
  ${switch (argsTypeName) {
      String() => "final serializedArgs = $serializeMethodName(args);",
      null => "final serializedArgs = $serializeMethodName(null);",
    }}
  final response = await InternalConvexClient.instance.$operationType(name: ${_dartString(convexFunctionIdentifier)}, args: serializedArgs);
  return $deserializeMethodName(response);
}
''');

    if (functionType == "Query") {
      context.functionBuffer.writeln("""
Stream<$returnsTypeName> ${functionName}Stream(${argsTypeName != null ? "$argsTypeName args" : ""}) {
 ${switch (argsTypeName) {
        String() => "final serializedArgs = $serializeMethodName(args);",
        null => "final serializedArgs = $serializeMethodName(null);",
      }}
  return InternalConvexClient.instance.stream(
    name: ${_dartString(convexFunctionIdentifier)},
    args: serializedArgs,
    decodeResult: $deserializeMethodName,
  );
}
""");
    }

    context.resetTempNames();
    final serializeCode = switch (args) {
      JsObject object => object.serializeFields(context, 'args'),
      _ => 'const {}',
    };

    context.resetTempNames();
    String deserializeCode = returns.deserialize(
      context,
      "value",
      nullable: false,
    );
    if (returns is! JsObject) {
      deserializeCode = "(body: $deserializeCode)";
    }

    context.functionBuffer.writeln("""
@pragma("vm:prefer-inline")
ConvexArgs $serializeMethodName(${argsTypeName ?? "void"} args) {
  return $serializeCode;
}

""");
    context.functionBuffer.writeln("""
@pragma("vm:prefer-inline")
$returnsTypeName $deserializeMethodName(ConvexValue map) {
  ${returns is JsNull ? '' : 'final Object? value = decodeValue(map);'}
  return $deserializeCode;
}
""");

    if (context.tables.isNotEmpty || context.usesLiterals) {
      context.headerBuffer.writeln();
      if (context.usesLiterals) {
        context.headerBuffer.writeln(
          "import '$importPathPrefix/literals.dart';",
        );
      }
      if (context.tables.isNotEmpty) {
        context.headerBuffer.writeln("import '$importPathPrefix/schema.dart';");
      }
    }
  }
}

@MappableClass()
class JsField with JsFieldMappable {
  final JsType fieldType;
  final bool optional;
  const JsField(this.fieldType, this.optional);
  String dartType(FunctionBuildContext context) {
    String type = fieldType.dartType(context);
    if (optional) {
      type = "Optional<$type>";
    }
    return type;
  }
}

@MappableClass(discriminatorKey: 'type')
sealed class JsType with JsTypeMappable {
  final String type;

  const JsType(this.type);
  String dartType(FunctionBuildContext context);
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  });
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  });
}

@MappableClass(discriminatorValue: 'any')
class JsAny extends JsType with JsAnyMappable {
  const JsAny(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'Object?';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => name;
}

@MappableClass(discriminatorValue: 'boolean')
class JsBoolean extends JsType with JsBooleanMappable {
  const JsBoolean(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'bool';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    return "($name as bool$suffix)";
  }
}

@MappableClass(discriminatorValue: 'string')
class JsString extends JsType with JsStringMappable {
  const JsString(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'String';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    return "($name as String$suffix)";
  }
}

@MappableClass(discriminatorValue: 'number')
class JsNumber extends JsType with JsNumberMappable {
  const JsNumber(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'double';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    return "($name as double$suffix)";
  }
}

@MappableClass(discriminatorValue: 'null')
class JsNull extends JsType with JsNullMappable {
  const JsNull(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'void';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => 'const ConvexValue.null_()';
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    return "null";
  }
}

@MappableClass(discriminatorValue: 'bigint')
class JsBigInt extends JsType with JsBigIntMappable {
  const JsBigInt(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'int';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    return "($name as int$suffix)";
  }
}

@MappableClass(discriminatorValue: 'bytes')
class JsBytes extends JsType with JsBytesMappable {
  const JsBytes(super.type);
  @override
  String dartType(FunctionBuildContext context) => 'Uint8ListWithEquality';
  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    return "($name as Uint8ListWithEquality$suffix)";
  }
}

@MappableClass(discriminatorValue: 'literal')
class JsLiteral extends JsType with JsLiteralMappable {
  final dynamic value;
  const JsLiteral(this.value, super.type);

  String get literalIdentifier {
    final name = switch (value) {
      int value => value.toDouble().toString(),
      _ => value.toString(),
    };
    final identifier = name
        .replaceAll(RegExp(r'[.-]'), '_')
        .replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '');
    return '\$$identifier';
  }

  String get literalTypeName {
    if (value is num) {
      final number = literalValueCode
          .replaceAll('-', 'Minus')
          .replaceAll('+', 'Plus')
          .replaceAll('.', 'Point');
      return '\$Number$number';
    }
    final identifier = literalIdentifier;
    return identifier.contains('_') ? identifier.pascalCase : identifier;
  }

  // Convex JSON numeric literals describe float64 values.
  String get literalValueCode => switch (value) {
    String value => _dartString(value),
    int value => value.toDouble().toString(),
    double() || bool() || null => value.toString(),
    _ => throw UnsupportedError(
      'Unsupported Convex literal: ${value.runtimeType}',
    ),
  };

  String get literalValueType => switch (value) {
    String() => 'String',
    int() || double() => 'double',
    bool() => 'bool',
    null => 'Null',
    _ => throw UnsupportedError(
      'Unsupported Convex literal: ${value.runtimeType}',
    ),
  };

  // The code of the literal class
  String get _literalCode {
    return """

class $literalTypeName implements Literal<$literalValueType> {
  const $literalTypeName();
  const $literalTypeName.validate(Object? value)
    : assert(value == $literalValueCode, r"Value mismatch for $literalTypeName");
  
  @override
  $literalValueType get value => $literalValueCode;

  @override
  bool operator ==(Object other) => other is $literalTypeName;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => ${_dartString('$literalTypeName($value)')};
}
""";
  }

  @override
  String dartType(FunctionBuildContext context) {
    context.clientContext.literals.add(this);
    context.usesLiterals = true;
    return literalTypeName;
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) => "encodeValue($name)";
  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    if (nullable) {
      return "$name == null ? null : $literalTypeName.validate($name)";
    }
    // While we really don't have to, it would be nice to catch any mismatches between
    // the type returned by the backend and the value we expect.
    return "$literalTypeName.validate($name)";
  }
}

sealed class _BaseUnion {
  // Does this union contain a JsNull.
  final bool nullable;
  _BaseUnion({required this.nullable});

  String dartType(FunctionBuildContext context);
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  });
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  });
}

// A union of a single type, this is really just a wrapper around a built in type
class _WrapperUnion extends _BaseUnion {
  final JsType wrappedType;
  _WrapperUnion({required super.nullable, required this.wrappedType});

  @override
  String dartType(FunctionBuildContext context) {
    final type = wrappedType.dartType(context);
    return nullable && !type.endsWith('?') ? '$type?' : type;
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    nullable = nullable || this.nullable;
    return wrappedType.serialize(context, name, nullable: nullable);
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    nullable = nullable || this.nullable;
    return wrappedType.deserialize(context, name, nullable: nullable);
  }
}

// A union of literals, we will use an enhanced enum for this
class _LiteralsUnion extends _BaseUnion with Equatable {
  final Set<JsLiteral> literals;
  _LiteralsUnion({required super.nullable, required this.literals});

  @override
  // Nullable Literal Unions have the same underlying type
  // as non-nullable Literal Unions, we implement the null possibility
  // at the serialization level
  List<Object?> get props => [literals];

  @override
  String dartType(FunctionBuildContext context) {
    context.clientContext.enums.add(this);
    context.usesLiterals = true;
    return "${_registeredName(context)}${nullable ? "?" : ""}";
  }

  String _registeredName(FunctionBuildContext context) =>
      (context.clientContext.enums.lookup(this) ?? this).enumName;

  String get enumName {
    return literals.map((e) => e.literalIdentifier.pascalCase).join("");
  }

  String enumCode(ClientBuildContext context) {
    for (final literal in literals) {
      context.literals.add(literal);
    }
    final enumBuffer = StringBuffer("enum $enumName {");
    for (final literal in literals) {
      enumBuffer.writeln(
        "${literal.literalIdentifier}Member(${literal.literalTypeName}()),",
      );
    }
    enumBuffer.writeln(";");
    // Dart const maps cannot use double keys.
    final storage = literals.any((literal) => literal.value is num)
        ? 'final'
        : 'const';
    enumBuffer.writeln("""
const $enumName(this.value);
final Literal<Object?> value;

static $storage _values = <Object?, $enumName>{""");

    for (final literal in literals) {
      enumBuffer.write(
        "${literal.literalValueCode} : ${literal.literalIdentifier}Member,",
      );
    }

    enumBuffer.writeln("};");
    enumBuffer.writeln("""
static $enumName fromValue(Object? value) {
  return _values[value] ?? (throw FormatException(r"Invalid value for $enumName", value));
}
""");
    enumBuffer.writeln("}");

    return enumBuffer.toString();
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    nullable = nullable || this.nullable;
    final dot = nullable ? "?." : ".";
    return "encodeValue($name${dot}value)";
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final enumName = _registeredName(context);
    if (this.nullable || nullable) {
      return "$name == null ? null : $enumName.fromValue($name)";
    } else {
      return "$enumName.fromValue($name)";
    }
  }
}

// A union of assorted objects, we will use Union#<> for this
class _ObjectsUnion extends _BaseUnion {
  final Iterable<JsType> types;
  _ObjectsUnion({required super.nullable, required this.types});

  @override
  String dartType(FunctionBuildContext context) {
    final type =
        "Union${types.length}<${types.map((e) => e.dartType(context)).join(', ')}>";
    return "$type${nullable ? "?" : ""}";
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    nullable = nullable || this.nullable;

    final List<String> ons = [];
    for (final type in types) {
      final argName = context.tempNames.next();
      ons.add(
        "($argName) => ${type.serialize(context, argName, nullable: false)}",
      );
    }
    final dot = nullable ? "?." : ".";

    final encoded = '$name${dot}split<ConvexValue>(${ons.join(', ')})';
    return nullable ? '($encoded ?? const ConvexValue.null_())' : encoded;
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final unionType =
        "Union${types.length}<${types.map((e) => e.dartType(context)).join(', ')}>";
    final valueName = context.tempNames.next();
    final buffer = StringBuffer('($name).then(($valueName) {');
    if (nullable || this.nullable) {
      buffer.writeln('if ($valueName == null) { return null; }');
    }
    for (final type in types) {
      buffer.writeln("""
try {
  return $unionType(${type.deserialize(context, valueName, nullable: false)});
} catch (error) {
  if (error is! TypeError && error is! FormatException) {
    rethrow;
  }
}
""");
    }
    buffer.writeln("""
throw FormatException(r"Cannot deserialize value into $unionType", $valueName);
})
""");
    return buffer.toString();
  }
}

@MappableClass(discriminatorValue: 'union')
class JsUnion extends JsType with JsUnionMappable {
  final List<JsType> value;
  const JsUnion(this.value, super.type);

  _BaseUnion _buildUnion() {
    final isNullable = value.any((e) => e is JsNull);
    final objects = value.where((e) => e is! JsNull && e is! JsLiteral);
    final literals = value.whereType<JsLiteral>();

    // A union may not contain a String type and a ConvexId type
    // We have no way to differentiate between the two
    // So we need to throw an error
    if (objects.any((e) => e is JsString) && value.any((e) => e is ConvexId)) {
      throw UnimplementedError(
        "A union may not contain a String type and a ConvexId type. If you are seeing this and are having trouble, please file an issue on GitHub.",
      );
    }
    // Ensure we don't have a union between literal and a non-literal type
    if (objects.isNotEmpty && literals.isNotEmpty) {
      throw UnimplementedError(
        "A union may not contain a literal type and a non-literal type. If you are seeing this and are having trouble, please file an issue on GitHub.",
      );
    }
    // A union of more than 9 objects is not supported (Union2..9<> only goes up to Union9)
    if (objects.length > 9) {
      throw UnimplementedError(
        "Your cannot have a union of more than 9 objects",
      );
    }
    if (objects.length == 1) {
      return _WrapperUnion(nullable: isNullable, wrappedType: objects.first);
    }
    if (objects.length > 1) {
      return _ObjectsUnion(nullable: isNullable, types: objects);
    }
    if (literals.length == 1) {
      return _WrapperUnion(nullable: isNullable, wrappedType: literals.first);
    }
    if (literals.length > 1) {
      return _LiteralsUnion(nullable: isNullable, literals: {...literals});
    }

    throw UnimplementedError("Your union most contain at least one real type");
  }

  // Whether this uses the real union type, or is only a nullable type
  bool get isRealUnion => value.where((e) => e is! JsNull).length > 1;

  @override
  String dartType(FunctionBuildContext context) {
    return _buildUnion().dartType(context);
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    return _buildUnion().serialize(context, name, nullable: nullable);
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    return _buildUnion().deserialize(context, name, nullable: nullable);
  }
}

@MappableClass(discriminatorValue: 'record')
class JsRecord extends JsType with JsRecordMappable {
  final JsType keys;
  final JsField values;
  const JsRecord(this.keys, this.values, super.type);
  @override
  String dartType(FunctionBuildContext context) {
    if (keys is! JsString) {
      throw UnimplementedError(
        "Record keys must be a string. If you are seeing this and are having trouble, please file an issue on GitHub.",
      );
    }
    return "IMap<String, ${values.dartType(context)}>";
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final entry = context.tempNames.next();
    final value = values.fieldType.serialize(
      context,
      '$entry.value',
      nullable: false,
    );
    final record = context.tempNames.next();
    final receiver = nullable ? record : name;
    final mapped =
        '{for (final $entry in $receiver.entries) $entry.key: $value}';
    return nullable
        ? 'encodeValue($name?.then(($record) => $mapped))'
        : 'encodeValue($mapped)';
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? '?' : '';
    final dot = nullable ? '?.' : '.';
    final keyArgName = context.tempNames.next();
    final valueArgName = context.tempNames.next();
    final value = values.fieldType.deserialize(
      context,
      valueArgName,
      nullable: false,
    );
    return '($name as IMap<String, Object?>$suffix)${dot}map(($keyArgName, $valueArgName) => MapEntry($keyArgName, $value))';
  }
}

@MappableClass(discriminatorValue: 'object')
class JsObject extends JsType with JsObjectMappable {
  final Map<String, JsField> value;
  const JsObject(this.value, super.type);

  String safeDartKey(String name) {
    if (name.startsWith("_")) {
      name = "\$$name";
    }
    if (_dartKeywords.contains(name)) {
      name = "\$$name";
    }
    if (name.startsWith("\$_")) {
      name = name.substring(2);
    }
    return name.camelCase;
  }

  @override
  String dartType(FunctionBuildContext context) {
    if (value.isEmpty) {
      throw UnimplementedError(
        "convex_dart does not support empty objects. If you are seeing this and are having trouble, please file an issue on GitHub.",
      );
    }
    return "({${value.entries.map((entry) => "${entry.value.dartType(context)} ${safeDartKey(entry.key)}").join(",")}})";
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    if (nullable) {
      final record = context.tempNames.next();
      return 'encodeValue($name?.then(($record) => ${serializeFields(context, record)}))';
    }
    return 'encodeValue(${serializeFields(context, name)})';
  }

  String serializeFields(FunctionBuildContext context, String record) {
    final buffer = StringBuffer('{');
    for (final entry in value.entries) {
      final key = _dartString(entry.key);
      final field = '$record.${safeDartKey(entry.key)}';
      final type = entry.value.fieldType;
      if (entry.value.optional) {
        final value = context.tempNames.next();
        buffer.write(
          'if ($field case Defined(value: final $value)) $key: ${type.serialize(context, value, nullable: false)},',
        );
      } else {
        buffer.write(
          '$key: ${type.serialize(context, field, nullable: false)},',
        );
      }
    }
    buffer.write('}');
    return buffer.toString();
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    final dot = nullable ? "?." : ".";
    final argName = context.tempNames.next();
    final buffer = StringBuffer(
      "($name as IMap<String, Object?>$suffix)${dot}then(($argName) => (",
    );
    for (final entry in value.entries) {
      final key = _dartString(entry.key);
      final field = safeDartKey(entry.key);
      final type = entry.value.fieldType;
      final decoded = type.deserialize(
        context,
        '$argName[$key]',
        nullable: false,
      );
      if (entry.value.optional) {
        final typeName = type.dartType(context);
        final constDefined = type is JsNull ? 'const ' : '';
        buffer.write(
          '$field: $argName.containsKey($key) ? ${constDefined}Defined<$typeName>($decoded) : const Undefined<$typeName>(),',
        );
      } else {
        buffer.write('$field: $decoded,');
      }
    }
    buffer.write("))");
    return buffer.toString();
  }
}

@MappableClass(discriminatorValue: 'array')
class JsArray extends JsType with JsArrayMappable {
  final JsType value;
  const JsArray(this.value, super.type);
  @override
  String dartType(FunctionBuildContext context) {
    return "IList<${value.dartType(context)}>";
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final dot = nullable ? "?." : ".";
    final argName = context.tempNames.next();
    return "encodeValue($name${dot}map(($argName) => ${value.serialize(context, argName, nullable: false)}).toIList())";
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    final suffix = nullable ? "?" : "";
    final dot = nullable ? "?." : ".";
    final argName = context.tempNames.next();
    return "($name as IList<Object?>$suffix)${dot}map(($argName) => ${value.deserialize(context, argName, nullable: false)}).toIList()";
  }
}

@MappableClass(discriminatorValue: 'id')
class ConvexId extends JsType with ConvexIdMappable {
  final String tableName;
  const ConvexId(this.tableName, super.type);

  String get typeName => "${tableName.pascalCase}Id";

  @override
  String dartType(FunctionBuildContext context) {
    context.clientContext.tables.add(tableName);
    context.tables.add(tableName);
    return typeName;
  }

  @override
  String serialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    return "encodeValue($name)";
  }

  @override
  String deserialize(
    FunctionBuildContext context,
    String name, {
    required bool nullable,
  }) {
    if (nullable) {
      return "$name == null ? null : $typeName($name as String)";
    }
    return "$typeName($name as String)";
  }
}

List<String> _dartKeywords = [
  'abstract',
  'as',
  'assert',
  'async',
  'await',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'covariant',
  'default',
  'deferred',
  'do',
  'dynamic',
  'else',
  'enum',
  'export',
  'extends',
  'extension',
  'external',
  'factory',
  'false',
  'final',
  'finally',
  'for',
  'Function',
  'get',
  'hide',
  'if',
  'implements',
  'import',
  'in',
  'interface',
  'is',
  'library',
  'mixin',
  'new',
  'null',
  'on',
  'operator',
  'part',
  'rethrow',
  'return',
  'set',
  'show',
  'static',
  'super',
  'switch',
  'sync',
  'this',
  'throw',
  'true',
  'try',
  'typedef',
  'var',
  'void',
  'while',
  'with',
  'yield',
];
String stringToDart(String value) {
  // Replace "." and "-" with "_"
  value = value.replaceAll(".", "_").replaceAll("-", "_").replaceAll(" ", "_");
  // Replace any non dart chars with $
  value = value.replaceAll(RegExp(r'[^a-zA-Z0-9_$]'), r'$');
  if (_dartKeywords.contains(value)) {
    value = "\$$value";
  }
  return value;
}
