use rquickjs::{Ctx, Function, Object, Result};

/// Scripts written for other clients log while they work. Without a `console`
/// the first such call aborts the whole profile, so provide one.
pub fn install(ctx: &Ctx<'_>) -> Result<()> {
    let sink = Function::new(ctx.clone(), |line: String| {
        // The original ConsoleLog Dart callback ends in dart:core print(),
        // which writes stdout rather than stderr.
        println!("{line}");
    })?;
    // Keep sendMessage public and dynamically resolved by console methods. The
    // original bridge lets scripts replace it and routes ConsoleLog through a
    // synchronous host callback; serialization failures must propagate.
    let factory: Function = ctx.eval(r#"
        (function(sink) {
          const nativeJsonParse = JSON.parse;
          const nativeBigInt = BigInt;
          const nativeNumber = Number;
          const nativeString = String;
          const nativeReflectApply = Reflect.apply;
          const nativeStringIndexOf = String.prototype.indexOf;
          const nativeStringSlice = String.prototype.slice;
          const nativeObjectCreate = Object.create;
          const nativeObjectDefineProperty = Object.defineProperty;
          const nativeObjectKeys = Object.keys;
          const nativeArrayIsArray = Array.isArray;
          const jsonObjectMarker = Symbol('dartJsonObject');
          const jsonNumberMarker = Symbol('dartJsonNumber');

          function isDigit(ch) {
            return ch !== undefined && ch >= '0' && ch <= '9';
          }

          function isPlainIntegerText(text) {
            let start = text[0] === '-' ? 1 : 0;
            if (start === text.length) return false;
            for (let i = start; i < text.length; i++) {
              if (!isDigit(text[i])) return false;
            }
            return true;
          }

          function cStringArgument(text) {
            const nul = nativeReflectApply(nativeStringIndexOf, text, ['\u0000']);
            return nul < 0 ? text : nativeReflectApply(nativeStringSlice, text, [0, nul]);
          }

          // The original host callback uses Dart jsonDecode, rather than the
          // JavaScript JSON.parse result. A small parser keeps the two
          // observable details that JS objects/numbers would otherwise lose:
          // JSON object insertion order (including integer-looking keys), and
          // the source number token used to choose Dart int versus double.
          function parseMessage(text) {
            let index = 0;
            function fail() { throw new Error('Invalid JSON message'); }
            function skipSpace() {
              while (index < text.length &&
                  (text[index] === ' ' || text[index] === '\n' ||
                   text[index] === '\r' || text[index] === '\t')) index++;
            }
            function parseString() {
              const start = index;
              if (text[index++] !== '"') fail();
              while (index < text.length) {
                const ch = text[index++];
                if (ch === '\\') {
                  if (index >= text.length) fail();
                  index++;
                } else if (ch === '"') {
                  // Invalid escapes/control characters fail inside the native
                  // string decoder. The original Dart FormatException crosses
                  // JSInvokable as an ordinary JS Error, not SyntaxError.
                  try {
                    return nativeJsonParse(nativeReflectApply(nativeStringSlice, text, [start, index]));
                  } catch (_) {
                    fail();
                  }
                }
              }
              fail();
            }
            function makeNumber(raw) {
              const integerToken = nativeReflectApply(nativeStringIndexOf, raw, ['.']) < 0 &&
                nativeReflectApply(nativeStringIndexOf, raw, ['e']) < 0 &&
                nativeReflectApply(nativeStringIndexOf, raw, ['E']) < 0;
              if (integerToken) {
                const integer = nativeBigInt(raw);
                const min = nativeBigInt('-9223372036854775808');
                const max = nativeBigInt('9223372036854775807');
                if (integer >= min && integer <= max) {
                  return { [jsonNumberMarker]: true, integer: nativeString(integer) };
                }
              }
              return { [jsonNumberMarker]: true, number: nativeNumber(raw), raw };
            }
            function parseNumber() {
              const start = index;
              if (text[index] === '-') index++;
              if (text[index] === '0') {
                index++;
              } else if (isDigit(text[index]) && text[index] !== '0') {
                while (isDigit(text[index])) index++;
              } else {
                fail();
              }
              if (text[index] === '.') {
                index++;
                if (!isDigit(text[index])) fail();
                while (isDigit(text[index])) index++;
              }
              if (text[index] === 'e' || text[index] === 'E') {
                index++;
                if (text[index] === '+' || text[index] === '-') index++;
                if (!isDigit(text[index])) fail();
                while (isDigit(text[index])) index++;
              }
              return makeNumber(nativeReflectApply(nativeStringSlice, text, [start, index]));
            }
            function makeObject(entries) {
              const object = nativeObjectCreate(null);
              nativeObjectDefineProperty(object, jsonObjectMarker, {value: entries});
              return object;
            }
            function parseValue() {
              skipSpace();
              const ch = text[index];
              if (ch === '"') return parseString();
              if (ch === '[') {
                index++;
                const array = [];
                skipSpace();
                if (text[index] === ']') { index++; return array; }
                while (true) {
                  array[array.length] = parseValue();
                  skipSpace();
                  if (text[index] === ']') { index++; return array; }
                  if (text[index++] !== ',') fail();
                }
              }
              if (ch === '{') {
                index++;
                const entries = [];
                skipSpace();
                if (text[index] === '}') { index++; return makeObject(entries); }
                while (true) {
                  skipSpace();
                  const key = parseString();
                  skipSpace();
                  if (text[index++] !== ':') fail();
                  const value = parseValue();
                  let replaced = false;
                  for (let i = 0; i < entries.length; i++) {
                    if (entries[i][0] === key) {
                      entries[i][1] = value;
                      replaced = true;
                      break;
                    }
                  }
                  if (!replaced) entries[entries.length] = [key, value];
                  skipSpace();
                  if (text[index] === '}') { index++; return makeObject(entries); }
                  if (text[index++] !== ',') fail();
                }
              }
              if (nativeReflectApply(nativeStringSlice, text, [index, index + 4]) === 'true') { index += 4; return true; }
              if (nativeReflectApply(nativeStringSlice, text, [index, index + 5]) === 'false') { index += 5; return false; }
              if (nativeReflectApply(nativeStringSlice, text, [index, index + 4]) === 'null') { index += 4; return null; }
              if (ch === '-' || isDigit(ch)) return parseNumber();
              fail();
            }
            const result = parseValue();
            skipSpace();
            if (index !== text.length) fail();
            return result;
          }

          function dartString(value) {
            if (value === null) return 'null';
            if (value && value[jsonNumberMarker]) {
              if (value.integer !== undefined) return value.integer;
              const number = value.number;
              let text = nativeString(number);
              if (number === 0 && value.raw[0] === '-') return '-0.0';
              if (nativeReflectApply(nativeStringIndexOf, text, ['e']) < 0 &&
                  nativeReflectApply(nativeStringIndexOf, text, ['E']) < 0 &&
                  isPlainIntegerText(text)) text += '.0';
              return text;
            }
            if (value && value[jsonObjectMarker]) {
              const entries = value[jsonObjectMarker];
              let output = '{';
              for (let i = 0; i < entries.length; i++) {
                if (i > 0) output += ', ';
                output += entries[i][0] + ': ' + dartString(entries[i][1]);
              }
              return output + '}';
            }
            if (nativeArrayIsArray(value)) {
              let output = '[';
              for (let i = 0; i < value.length; i++) {
                if (i > 0) output += ', ';
                output += dartString(value[i]);
              }
              return output + ']';
            }
            if (typeof value === 'object') {
              const keys = nativeObjectKeys(value);
              let output = '{';
              for (let i = 0; i < keys.length; i++) {
                if (i > 0) output += ', ';
                output += keys[i] + ': ' + dartString(value[keys[i]]);
              }
              return output + '}';
            }
            return nativeString(value);
          }
          globalThis.sendMessage = function(channel, message) {
            // The original Dart bridge callback is typed as
            // (String channel, String message). Its JSInvokable wrapper
            // rejects other argument types before channel dispatch.
            if (typeof channel !== 'string' || typeof message !== 'string') {
              // The original typed Dart callback raises a Dart type error,
              // which the native callback wrapper converts to an ordinary JS
              // Error before returning it to the script.
              throw new Error('sendMessage expects string arguments');
            }
            // _jsToDart converts JS strings through a lengthless CString
            // helper, so embedded NUL bytes are discarded before the typed
            // Dart channel callback sees either argument.
            channel = cStringArgument(channel);
            message = cStringArgument(message);
            if (channel !== 'ConsoleLog') {
              sink('No channel ' + channel + ' registered');
              // The original Dart bridge's implicit null return is converted
              // by _dartToJs to JS undefined, not JS null.
              return undefined;
            }
            const values = parseMessage(message);
            // Dart's ConsoleLog callback immediately calls removeAt(0) on
            // the decoded value. A non-List (or an empty List) therefore
            // throws before anything is printed; do not silently format it as
            // an empty message.
            if (!nativeArrayIsArray(values) || values.length === 0) {
              throw new Error('ConsoleLog message must be a non-empty JSON array');
            }
            let output = '';
            for (let i = 1; i < values.length; i++) {
              if (i > 1) output += ' ';
              output += dartString(values[i]);
            }
            sink(output);
            // Keep the same Dart-null -> JS-undefined boundary for registered
            // channel callbacks.
            return undefined;
          };
          globalThis.console = {
            log: function() { sendMessage('ConsoleLog', JSON.stringify(['log', ...arguments])); },
            warn: function() { sendMessage('ConsoleLog', JSON.stringify(['info', ...arguments])); },
            error: function() { sendMessage('ConsoleLog', JSON.stringify(['error', ...arguments])); }
          };
          return globalThis.console;
        })
    "#)?;
    let console: Object = factory.call((sink,))?;
    ctx.globals().set("console", console)
}
