import 'dart:async';
import 'dart:convert';

import '../../l10n/app_strings.dart';

/// Events yielded by [parseSnapshotJsonStream] for one top-level JSON
/// object: scalar values arrive whole, array elements arrive one by one.
sealed class SnapshotJsonEvent {
  const SnapshotJsonEvent();
}

class SnapshotJsonScalar extends SnapshotJsonEvent {
  const SnapshotJsonScalar(this.key, this.value);

  final String key;
  final Object? value;
}

class SnapshotJsonArrayStart extends SnapshotJsonEvent {
  const SnapshotJsonArrayStart(this.key);

  final String key;
}

class SnapshotJsonElement extends SnapshotJsonEvent {
  const SnapshotJsonElement(this.key, this.value);

  final String key;
  final Object? value;
}

class SnapshotJsonArrayEnd extends SnapshotJsonEvent {
  const SnapshotJsonArrayEnd(this.key);

  final String key;
}

FormatException _corrupt() =>
    FormatException(AppStrings.tr('Backup inválido.'));

/// Incrementally parses a single JSON object from a byte stream, yielding
/// each top-level scalar and each top-level array element as soon as it is
/// complete. Only one element (plus undecodable tail) is held in memory at
/// a time, so a whole-vault document can be restored without materializing
/// the full decoded object tree.
///
/// Elements are decoded with [jsonDecode]; malformed or truncated input
/// surfaces as a [FormatException].
Stream<SnapshotJsonEvent> parseSnapshotJsonStream(
  Stream<List<int>> bytes,
) async* {
  final parser = _SnapshotJsonParser();
  await for (final chunk in utf8.decoder.bind(bytes)) {
    parser.feed(chunk);
    yield* parser.drain();
  }
  parser.finish();
  yield* parser.drain();
}

enum _State { rootStart, keyOrEnd, colon, valueStart, arrayElements, done }

class _SnapshotJsonParser {
  String _buffer = '';
  int _pos = 0;
  bool _eof = false;
  _State _state = _State.rootStart;
  String _key = '';
  String _arrayKey = '';

  void feed(String chunk) {
    if (_pos > 65536) {
      _buffer = _buffer.substring(_pos);
      _pos = 0;
    }
    _buffer += chunk;
  }

  void finish() {
    _eof = true;
  }

  bool get _atEnd => _pos >= _buffer.length;

  int _skipWhitespace(int from) {
    var i = from;
    while (i < _buffer.length) {
      final c = _buffer[i];
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
        i++;
      } else {
        break;
      }
    }
    return i;
  }

  /// End index (exclusive) of the JSON string starting at [start], or null
  /// when more input is needed.
  int? _scanString(int start) {
    var i = start + 1;
    while (i < _buffer.length) {
      final c = _buffer[i];
      if (c == '\\') {
        i += 2;
        continue;
      }
      if (c == '"') {
        return i + 1;
      }
      i++;
    }
    return null;
  }

  /// End index of a balanced object/array starting at [start], or null when
  /// more input is needed.
  int? _scanBalanced(int start) {
    var depth = 0;
    var i = start;
    while (i < _buffer.length) {
      final c = _buffer[i];
      if (c == '"') {
        final end = _scanString(i);
        if (end == null) {
          return null;
        }
        i = end;
        continue;
      }
      if (c == '{' || c == '[') {
        depth++;
      } else if (c == '}' || c == ']') {
        depth--;
        if (depth == 0) {
          return i + 1;
        }
        if (depth < 0) {
          throw _corrupt();
        }
      }
      i++;
    }
    return null;
  }

  /// End index of a literal (number/true/false/null) or string/composite
  /// value starting at [start], or null when more input is needed.
  int? _scanValue(int start) {
    final c = _buffer[start];
    if (c == '"') {
      return _scanString(start);
    }
    if (c == '{' || c == '[') {
      return _scanBalanced(start);
    }
    var i = start;
    while (i < _buffer.length) {
      final ch = _buffer[i];
      if (ch == ',' ||
          ch == '}' ||
          ch == ']' ||
          ch == ' ' ||
          ch == '\t' ||
          ch == '\n' ||
          ch == '\r') {
        break;
      }
      i++;
    }
    if (i == _buffer.length && !_eof) {
      return null;
    }
    if (i == start) {
      throw _corrupt();
    }
    return i;
  }

  Object? _decodeToken(int start, int end) {
    try {
      return jsonDecode(_buffer.substring(start, end));
    } on FormatException {
      throw _corrupt();
    }
  }

  Stream<SnapshotJsonEvent> drain() async* {
    while (true) {
      switch (_state) {
        case _State.rootStart:
          _pos = _skipWhitespace(_pos);
          if (_atEnd) {
            if (_eof) throw _corrupt();
            return;
          }
          if (_buffer[_pos] != '{') {
            throw _corrupt();
          }
          _pos++;
          _state = _State.keyOrEnd;
        case _State.keyOrEnd:
          _pos = _skipWhitespace(_pos);
          if (_atEnd) {
            if (_eof) throw _corrupt();
            return;
          }
          final c = _buffer[_pos];
          if (c == '}') {
            _pos++;
            _state = _State.done;
          } else if (c == ',') {
            _pos++;
          } else if (c == '"') {
            final end = _scanString(_pos);
            if (end == null) {
              if (_eof) throw _corrupt();
              return;
            }
            final decoded = _decodeToken(_pos, end);
            if (decoded is! String) {
              throw _corrupt();
            }
            _key = decoded;
            _pos = end;
            _state = _State.colon;
          } else {
            throw _corrupt();
          }
        case _State.colon:
          _pos = _skipWhitespace(_pos);
          if (_atEnd) {
            if (_eof) throw _corrupt();
            return;
          }
          if (_buffer[_pos] != ':') {
            throw _corrupt();
          }
          _pos++;
          _state = _State.valueStart;
        case _State.valueStart:
          _pos = _skipWhitespace(_pos);
          if (_atEnd) {
            if (_eof) throw _corrupt();
            return;
          }
          if (_buffer[_pos] == '[') {
            _pos++;
            _arrayKey = _key;
            _state = _State.arrayElements;
            yield SnapshotJsonArrayStart(_arrayKey);
          } else {
            final end = _scanValue(_pos);
            if (end == null) {
              if (_eof) throw _corrupt();
              return;
            }
            final value = _decodeToken(_pos, end);
            _pos = end;
            _state = _State.keyOrEnd;
            yield SnapshotJsonScalar(_key, value);
          }
        case _State.arrayElements:
          _pos = _skipWhitespace(_pos);
          if (_atEnd) {
            if (_eof) throw _corrupt();
            return;
          }
          final c = _buffer[_pos];
          if (c == ']') {
            _pos++;
            _state = _State.keyOrEnd;
            yield SnapshotJsonArrayEnd(_arrayKey);
          } else if (c == ',') {
            _pos++;
          } else {
            final end = _scanValue(_pos);
            if (end == null) {
              if (_eof) throw _corrupt();
              return;
            }
            final value = _decodeToken(_pos, end);
            _pos = end;
            yield SnapshotJsonElement(_arrayKey, value);
          }
        case _State.done:
          _pos = _skipWhitespace(_pos);
          if (!_atEnd) {
            throw _corrupt();
          }
          if (!_eof) {
            return;
          }
          return;
      }
    }
  }
}
