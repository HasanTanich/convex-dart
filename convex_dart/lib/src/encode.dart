import 'dart:typed_data';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';

import 'bytes.dart';
import 'convex_value.dart';
import 'literal.dart';
import 'schema.dart';

ConvexArgs encodeArgs(Map<String, ConvexValue> value) {
  return value;
}

ConvexValue encodeValue(Object? value) {
  return switch (value) {
    ConvexValue value => value,
    null => const ConvexValue.null_(),
    BigInt i => ConvexValue.int64(i.toInt()),
    int i => ConvexValue.int64(i),
    double d => ConvexValue.float64(d),
    bool b => ConvexValue.boolean(b),
    String s => ConvexValue.string(s),
    ByteBuffer bytes => ConvexValue.bytes(bytes.asUint8List()),
    Uint8List bytes => ConvexValue.bytes(bytes),
    Uint8ListWithEquality bytes => ConvexValue.bytes(bytes.value),
    List<dynamic> list => ConvexValue.array(list.map(encodeValue).toIList()),
    IList<dynamic> list => ConvexValue.array(list.map(encodeValue).toIList()),
    Map<String, dynamic> map => ConvexValue.object(
      map.map((k, v) => MapEntry(k, encodeValue(v))).lock,
    ),
    IMap<String, dynamic> map => ConvexValue.object(
      map.map((k, v) => MapEntry(k, encodeValue(v))),
    ),
    TableId id => ConvexValue.string(id.name),
    Literal<Object?> literal => switch (literal.value) {
      null => const ConvexValue.null_(),
      String s => ConvexValue.string(s),
      int i => ConvexValue.int64(i),
      double d => ConvexValue.float64(d),
      bool b => ConvexValue.boolean(b),
      _ => throw UnimplementedError("Unsupported literal type: $literal"),
    },
    _ => throw UnimplementedError(
      "Unsupported value type: $value, type: ${value.runtimeType}",
    ),
  };
}

dynamic decodeValue(ConvexValue value) {
  return switch (value) {
    ConvexValueNull() => null,
    ConvexValueInt64(:final value) => value,
    ConvexValueFloat64(:final value) => value,
    ConvexValueBoolean(:final value) => value,
    ConvexValueString(:final value) => value,
    ConvexValueBytes(:final value) => Uint8ListWithEquality(value),
    ConvexValueArray(:final value) => value.map(decodeValue).toIList(),
    ConvexValueObject(:final value) => value.map(
      (k, v) => MapEntry(k, decodeValue(v)),
    ),
  };
}
