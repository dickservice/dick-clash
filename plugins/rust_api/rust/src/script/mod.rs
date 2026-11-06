mod console;
#[allow(dead_code)]
mod owner;
#[allow(dead_code)] // Internal owner integration; lifecycle/FRB wiring is separate.
mod runtime;
#[allow(dead_code)]
mod timers;

use rquickjs::context::EvalOptions;
use rquickjs::{
    ArrayBuffer, Atom, CatchResultExt, Coerced, Context, Ctx, Filter, FromJs, Function, Runtime,
    Value,
};
use std::collections::HashMap;
use std::time::{Duration, Instant};

// A profile script is a pure transform that finishes in milliseconds. Anything
// still running after this is a loop the user cannot otherwise escape, since
// the evaluation blocks the profile from being applied.
const TIMEOUT: Duration = Duration::from_secs(10);
// QuickJS grows its heap on demand; the ceiling only has to be out of reach of
// a config, which is megabytes at worst.
const MEMORY_LIMIT: usize = 256 * 1024 * 1024;
// The original Linux QuickJsRuntime2 is constructed with a 0x200000-byte
// stack-size argument (AOT getJavascriptRuntime at 0x633e58..0x633ec0).
const STACK_SIZE: usize = 0x20 * 0x10000;

pub fn evaluate(script: &str, config: &str) -> Result<String, String> {
    evaluate_within(script, config, TIMEOUT)
}

fn evaluate_within(script: &str, config: &str, timeout: Duration) -> Result<String, String> {
    let runtime = Runtime::new().map_err(|e| format!("{e}"))?;
    runtime.set_max_stack_size(STACK_SIZE);
    runtime.set_memory_limit(MEMORY_LIMIT);
    let deadline = Instant::now() + timeout;
    runtime.set_interrupt_handler(Some(Box::new(move || Instant::now() >= deadline)));

    let context = Context::full(&runtime).map_err(|e| format!("{e}"))?;
    context.with(|ctx| {
        console::install(&ctx).catch(&ctx).map_err(describe)?;
        let is_array: Function = ctx.eval("Array.isArray").catch(&ctx).map_err(describe)?;
        let _: Value = ctx
            .json_parse(config)
            .catch(&ctx)
            .map_err(|_| "profile is not valid JSON".to_owned())?;
        // Original handleEvaluate appends the invocation to the script and
        // evaluates once with GLOBAL flags, without forced strict mode.
        let source = format!("      {script}\n      main({config})\n    ");
        let mut options = EvalOptions::default();
        options.strict = false;
        let result: Value = ctx
            .eval_with_options(source, options)
            .catch(&ctx)
            .map_err(describe)?;
        // Original evaluateAsync awaits JsEvalResult, not the Future stored
        // inside its rawResult. A Promise root therefore fails the Map cast.
        if result.is_undefined() || result.is_null() || result.is_promise() {
            // Preserve the original adapter's later Map-cast failure at the
            // Dart boundary instead of silently returning the input profile.
            return Ok("[\"flclash-js\",1,[\"null\"]]".to_owned());
        }
        let tree = transport_value(
            &ctx,
            &is_array,
            result,
            &mut HashMap::new(),
            0,
            &mut 100_000,
            &mut (64 * 1024 * 1024),
        )?;
        let output = format!("[\"flclash-js\",1,{tree}]");
        if output.len() > 64 * 1024 * 1024 {
            return Err("script result exceeds transport size limit".to_owned());
        }
        Ok(output)
    })
}

// Traverse values rather than stringify user objects: the original bridge
// retains undefined properties as null and does not invoke toJSON hooks.
// Every value is tagged, including containers, so user data cannot collide
// with protocol metadata. Only ordinary containers enter the identity cache.
fn transport_value<'js>(
    ctx: &Ctx<'js>,
    array_check: &Function<'js>,
    value: Value<'js>,
    containers: &mut HashMap<Value<'js>, usize>,
    depth: usize,
    remaining: &mut usize,
    remaining_bytes: &mut usize,
) -> Result<String, String> {
    if *remaining == 0 || depth >= 256 {
        return Err("script result exceeds transport traversal limit".to_owned());
    }
    *remaining -= 1;
    // Charge conservative node overhead and payload before accumulating the
    // tree, including repeated buffers (which deliberately are not cached).
    charge_bytes(remaining_bytes, 32)?;
    // Original _jsToDart has no Symbol/BigInt tag branch; both fall through
    // to null, including values nested in objects and arrays.
    if value.is_null() || value.is_undefined() || value.is_symbol() || value.is_big_int() {
        return Ok("[\"null\"]".to_owned());
    }
    if let Some(string) = value.as_string() {
        let text = transport_string(ctx, string)?;
        charge_bytes(remaining_bytes, text.len())?;
        return Ok(format!("[\"string\",{text}]"));
    }
    if value.is_function() || value.is_promise() {
        return Err("script result contains an unsupported function or Promise".to_owned());
    }
    if let Some(number) = value.as_float() {
        // JSON.stringify normalizes -0 and integral doubles. Original FFI
        // converts float-tagged values directly to Dart double instead.
        return Ok(format!("[\"float\",\"{number:?}\"]"));
    }
    if let Some(number) = value.as_int() {
        return Ok(format!("[\"int\",{number}]"));
    }
    if let Some(boolean) = value.as_bool() {
        return Ok(format!("[\"bool\",{boolean}]"));
    }
    if let Some(object) = value.as_object() {
        if value.is_error() {
            let Coerced(message) =
                Coerced::<rquickjs::String>::from_js(ctx, value.clone())
                    .catch(ctx)
                    .map_err(describe)?;
            let message = transport_string(ctx, &message)?;
            charge_bytes(remaining_bytes, message.len())?;
            let stack: Value = object.get("stack").catch(ctx).map_err(describe)?;
            let Coerced(has_stack) = Coerced::<bool>::from_js(ctx, stack.clone())
                .catch(ctx).map_err(describe)?;
            let stack = if has_stack {
                let Coerced(text) = Coerced::<rquickjs::String>::from_js(ctx, stack)
                    .catch(ctx).map_err(describe)?;
                transport_string(ctx, &text)?
            } else {
                "null".to_owned()
            };
            charge_bytes(remaining_bytes, stack.len())?;
            return Ok(format!("[\"error\",[{message},{stack}]]"));
        }
        if let Some(buffer) = ArrayBuffer::from_value(value.clone()) {
            let bytes = buffer
                .as_bytes()
                .ok_or_else(|| "script result contains a detached buffer".to_owned())?;
            if bytes.len() > 16 * 1024 * 1024 {
                return Err("script result exceeds transport buffer limit".to_owned());
            }
            charge_bytes(remaining_bytes, bytes.len() * 2)?;
            let mut hex = String::with_capacity(bytes.len() * 2);
            for byte in bytes {
                use std::fmt::Write;
                write!(&mut hex, "{byte:02x}").unwrap();
            }
            return Ok(format!("[\"bytes\",\"{hex}\"]"));
        }
        // Failed JS_GetArrayBuffer probes raise TypeError even for ordinary
        // objects. Consume it before any subsequent getter/property work.
        let _ = ctx.catch();
        if let Some(id) = containers.get(&value) {
            return Ok(format!("[\"ref\",{id}]"));
        }
        // Retain keys so QuickJS cannot recycle object identities. Register
        // before visiting children, matching the original pointer-keyed cache.
        let id = containers.len();
        let mut parts = Vec::new();
        let is_array: bool = array_check.call((value.clone(),)).catch(ctx).map_err(describe)?;
        if is_array {
            containers.insert(value.clone(), id);
            // Array::iter uses a signed-int assertion for length. Read it
            // like the original bridge, including its deliberately ignored
            // JS_ToInt64 return code. `Coerced<i64>` is not equivalent here:
            // rquickjs maps it to JS_ToInt64Ext, which accepts BigInt, while
            // the original FFI helper calls JS_ToInt64 and leaves its output
            // at zero when that conversion raises.
            let length_value = transport_property(ctx, object.get("length"))?;
            let length = transport_array_length(ctx, &length_value);
            if length > *remaining as i64 {
                return Err("script result exceeds transport traversal limit".to_owned());
            }
            for index in 0..length.max(0) {
                let item = transport_property(ctx, object.get(index as u32))?;
                parts.push(transport_value(
                    ctx,
                    array_check,
                    item,
                    containers,
                    depth + 1,
                    remaining,
                    remaining_bytes,
                )?);
            }
        } else {
            // The original bridge passes -1 to QuickJS: string, symbol and
            // private atoms, with the enumerable-only bit. A public Atom
            // round-trip distinguishes string/array-index atoms from
            // Symbol/private atoms without reading QuickJS's tagged layout.
            // The original jsToDart converter has no Symbol branch, so those
            // latter keys become null before insertion into its dynamic Map.
            let filter = Filter::new().string().symbol().private().enum_only();
            let atoms = match object.own_keys::<Atom>(filter).collect::<rquickjs::Result<Vec<_>>>() {
                Ok(atoms) => atoms,
                Err(_) => {
                    // Original JS_GetOwnPropertyNames failure returns null
                    // before allocating or registering the converted Map.
                    let _ = ctx.catch();
                    return Ok("[\"null\"]".to_owned());
                }
            };
            containers.insert(value.clone(), id);
            for atom in atoms {
                let item = transport_property(ctx, object.get(atom.clone()))?;
                let key = transport_atom_key(ctx, &atom)?;
                charge_bytes(remaining_bytes, key.len())?;
                let item = transport_value(
                    ctx,
                    array_check,
                    item,
                    containers,
                    depth + 1,
                    remaining,
                    remaining_bytes,
                )?;
                parts.push(format!("[{key},{item}]"));
            }
        }
        let joined = parts.join(",");
        let tag = if is_array { "list-def" } else { "map-def" };
        return Ok(format!("[\"{tag}\",[{id},[{joined}]]]"));
    }
    Err("script result contains an unsupported value".to_owned())
}

fn transport_array_length<'js>(ctx: &Ctx<'js>, value: &Value<'js>) -> i64 {
    let mut length = 0_i64;
    // This is the public rquickjs-sys function, not a QuickJS tagged-value
    // inspection. The original C bridge ignores JS_ToInt64's status and
    // returns the output slot even when conversion raises (notably for
    // BigInt), so intentionally do not turn the status into a Rust error or
    // clear the pending QuickJS exception here.
    unsafe {
        let _ = rquickjs::qjs::JS_ToInt64(ctx.as_raw().as_ptr(), &mut length, value.as_raw());
    }
    length
}

fn transport_property<'js>(
    ctx: &Ctx<'js>,
    result: rquickjs::Result<Value<'js>>,
) -> Result<Value<'js>, String> {
    match result {
        // Original property reads feed JS_EXCEPTION into _jsToDart, whose
        // default tag branch returns null instead of parsing the exception.
        Err(rquickjs::Error::Exception) => {
            let _ = ctx.catch();
            Ok(Value::new_null(ctx.clone()))
        }
        other => other.catch(ctx).map_err(describe),
    }
}

fn charge_bytes(remaining: &mut usize, amount: usize) -> Result<(), String> {
    *remaining = remaining
        .checked_sub(amount)
        .ok_or_else(|| "script result exceeds transport size limit".to_owned())?;
    Ok(())
}

fn transport_string<'js>(ctx: &Ctx<'js>, value: &rquickjs::String<'js>) -> Result<String, String> {
    // Original FFI uses Utf8Pointer.toDartString without a length, so its
    // converted strings stop at the first NUL before validating UTF-8.
    // CString owns the allocation while the bounded byte slice is borrowed.
    let cstring = value.clone().to_cstring().map_err(|e| format!("{e}"))?;
    let bytes = unsafe {
        std::slice::from_raw_parts(cstring.as_ptr().cast::<u8>(), cstring.len())
    };
    let end = bytes.iter().position(|byte| *byte == 0).unwrap_or(bytes.len());
    let text = std::str::from_utf8(&bytes[..end]).map_err(|e| format!("{e}"))?;
    ctx.json_stringify(text)
        .catch(ctx)
        .map_err(describe)?
        .ok_or_else(|| "script result string could not be encoded".to_owned())?
        .to_string().map_err(|e| format!("{e}"))
}

fn transport_atom_key<'js>(ctx: &Ctx<'js>, atom: &Atom<'js>) -> Result<String, String> {
    let string = atom.to_js_string().map_err(|e| format!("{e}"))?;
    let string_atom = Atom::from_value(ctx.clone(), string.as_ref())
        .map_err(|e| format!("{e}"))?;
    if atom == &string_atom {
        transport_string(ctx, &string)
    } else {
        Ok("null".to_owned())
    }
}

fn describe(error: rquickjs::CaughtError<'_>) -> String {
    match error {
        rquickjs::CaughtError::Exception(exception) => {
            let object = exception.as_object();
            let ctx = object.ctx();
            let converted = (|| -> rquickjs::Result<String> {
                let Coerced(message) = Coerced::<rquickjs::String>::from_js(
                    ctx,
                    object.as_value().clone(),
                )?;
                let message = diagnostic_string(&message)?;
                let stack: Value = object.get("stack")?;
                let Coerced(has_stack) = Coerced::<bool>::from_js(ctx, stack.clone())?;
                if has_stack {
                    let Coerced(stack) = Coerced::<rquickjs::String>::from_js(ctx, stack)?;
                    let stack = diagnostic_string(&stack)?;
                    if !stack.is_empty() {
                        return Ok(format!("{message}\n{stack}"));
                    }
                }
                Ok(message)
            })();
            match converted {
                Ok(message) => message,
                Err(_) => {
                    let _ = ctx.catch();
                    exception.to_string()
                }
            }
        }
        other => other.to_string(),
    }
}

fn diagnostic_string(value: &rquickjs::String<'_>) -> rquickjs::Result<String> {
    let cstring = value.clone().to_cstring()?;
    let bytes = unsafe {
        std::slice::from_raw_parts(cstring.as_ptr().cast::<u8>(), cstring.len())
    };
    let end = bytes.iter().position(|byte| *byte == 0).unwrap_or(bytes.len());
    Ok(std::str::from_utf8(&bytes[..end])?.to_owned())
}

#[cfg(test)]
mod source_contract_host_tests;

#[cfg(test)]
mod root_promise_map_contract_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value as Json};

    fn run(script: &str, config: Json) -> Result<Json, String> {
        evaluate(script, &config.to_string()).map(|out| {
            let envelope: Json = serde_json::from_str(&out).unwrap();
            plain(&envelope[2])
        })
    }

    fn plain(node: &Json) -> Json {
        match node[0].as_str().unwrap() {
            "null" => Json::Null,
            "string" | "bool" | "int" => node[1].clone(),
            "float" => serde_json::from_str(node[1].as_str().unwrap()).unwrap(),
            "list-def" => Json::Array(node[1][1].as_array().unwrap().iter().map(plain).collect()),
            "map-def" => Json::Object(node[1][1].as_array().unwrap().iter().map(|entry| {
                (entry[0].as_str().unwrap().to_owned(), plain(&entry[1]))
            }).collect()),
            tag => panic!("unexpected fixture tag: {tag}"),
        }
    }

    #[test]
    fn returns_the_object_main_produced() {
        let result = run(
            "function main(config) { config.mode = 'global'; return config }",
            json!({ "mode": "rule" }),
        )
        .unwrap();

        assert_eq!(result, json!({ "mode": "global" }));
    }

    #[test]
    fn accepts_a_lexically_declared_arrow_function_entry() {
        let result = run(
            "const main = (config) => { return config; }",
            json!({ "mode": "rule" }),
        )
        .unwrap();

        assert_eq!(result, json!({ "mode": "rule" }));
    }

    #[test]
    fn encodes_a_main_that_returns_nothing_as_null() {
        let result = run("function main(config) {}", json!({ "mode": "rule" })).unwrap();

        assert_eq!(result, Json::Null);
    }

    #[test]
    fn encodes_a_main_that_returns_null_as_null() {
        let result = run("function main() { return null; }", json!({})).unwrap();

        assert_eq!(result, Json::Null);
    }

    #[test]
    fn does_not_unwrap_a_promise_main_returns() {
        let result = run(
            "async function main(config) { config.mode = 'global'; return config }",
            json!({ "mode": "rule" }),
        )
        .unwrap();

        assert_eq!(result, Json::Null);
    }

    #[test]
    fn does_not_unwrap_a_rejected_promise() {
        let result = run(
            "async function main() { throw new Error('bad profile') }",
            json!({}),
        )
        .unwrap();

        assert_eq!(result, Json::Null);
    }

    #[test]
    fn does_not_wait_for_a_promise_that_never_settles() {
        let result = run(
            "function main() { return new Promise(() => {}) }",
            json!({}),
        )
        .unwrap();

        assert_eq!(result, Json::Null);
    }

    #[test]
    fn reports_a_missing_entry_point() {
        let error = run("const value = 1", json!({})).unwrap_err();

        assert!(error.contains("main"), "{error}");
    }

    #[test]
    fn preserves_an_entry_lookup_exception() {
        let error = run(
            "Object.defineProperty(globalThis, 'main', { get() { throw new Error('entry lookup failed') } })",
            json!({}),
        )
        .unwrap_err();

        assert!(error.contains("entry lookup failed"), "{error}");
    }

    #[test]
    fn omits_non_enumerable_own_string_properties() {
        let result = run(
            "function main() { const result = {visible: 3}; Object.defineProperty(result, 'hidden', { value: 7 }); return result; }",
            json!({}),
        )
        .unwrap();

        assert_eq!(result, json!({ "visible": 3 }));
    }

    #[test]
    fn reports_the_message_and_stack_of_a_thrown_error() {
        let error = run(
            "function main() { throw new Error('bad profile') }",
            json!({}),
        )
        .unwrap_err();

        assert!(error.contains("bad profile"), "{error}");
        assert!(error.contains("main"), "{error}");
    }

    #[test]
    fn reports_a_syntax_error_with_its_location() {
        let error = run("function main( {", json!({})).unwrap_err();

        assert!(error.contains(":1:"), "{error}");
    }

    #[test]
    fn stops_a_script_that_never_finishes() {
        let started = Instant::now();
        let error = evaluate_within(
            "function main() { while (true) {} }",
            "{}",
            Duration::from_millis(100),
        )
        .unwrap_err();

        assert!(!error.is_empty());
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn console_calls_do_not_stop_a_script() {
        let result = run(
            "function main(config) { console.log('a', 1); console.error({}); return config }",
            json!({ "mode": "rule" }),
        )
        .unwrap();

        assert_eq!(result, json!({ "mode": "rule" }));
    }

    #[test]
    fn supports_the_language_features_profile_scripts_use() {
        let script = r#"
            const regions = new Map([['HK', '🇭🇰']]);
            function main(config) {
              const names = [...new Set(config.proxies.map((proxy) => proxy.name))];
              const flag = regions.get('HK') ?? '';
              return {
                ...config,
                names: names.map((name) => `${flag} ${name}`.trim()),
                first: config.proxies?.[0]?.name ?? null,
                entries: Object.fromEntries(names.map((name, index) => [name, index])),
              };
            }
        "#;

        let result = run(
            script,
            json!({ "proxies": [{ "name": "a" }, { "name": "b" }, { "name": "a" }] }),
        )
        .unwrap();

        assert_eq!(result["names"], json!(["🇭🇰 a", "🇭🇰 b"]));
        assert_eq!(result["first"], json!("a"));
        assert_eq!(result["entries"], json!({ "a": 0, "b": 1 }));
    }

    fn overwrite_fixture() -> Json {
        let script = include_str!("../../tests/fixtures/profile_script.js");
        let config = include_str!("../../tests/fixtures/profile_config.json");

        run(script, serde_json::from_str(config).unwrap()).unwrap()
    }

    #[test]
    fn runs_a_profile_overwrite_end_to_end() {
        let result = overwrite_fixture();
        let proxies = result["proxies"].as_array().unwrap();
        let groups = result["proxy-groups"].as_array().unwrap();
        let rules = result["rules"].as_array().unwrap();

        assert_eq!(proxies.len(), 10);
        assert_eq!(groups.len(), 17);
        assert_eq!(rules.len(), 12);
        assert_eq!(rules.last().unwrap(), &json!("MATCH,手动选择"));
    }

    #[test]
    fn the_overwrite_renames_nodes_and_rewrites_the_chains_through_them() {
        let result = overwrite_fixture();
        let proxies = result["proxies"].as_array().unwrap();
        let named = |name: &str| {
            proxies
                .iter()
                .find(|proxy| proxy["name"] == json!(name))
                .unwrap_or_else(|| panic!("{name} is missing"))
        };

        assert!(proxies
            .iter()
            .all(|proxy| proxy["name"] != json!("官网 https://example.com")));
        assert_eq!(named("🇬🇧 英国 01")["dialer-proxy"], json!("🇭🇰 香港 01"));
        assert_eq!(named("🏳️ 其他 02")["dialer-proxy"], json!(null));
        assert_eq!(named("🇭🇰 香港 02 | 2x")["server"], json!("hk2.example.com"));
    }

    #[test]
    fn the_overwrite_merges_dns_instead_of_replacing_it() {
        let dns = overwrite_fixture()["dns"].clone();

        assert_eq!(dns["enhanced-mode"], json!("fake-ip"));
        assert_eq!(dns["nameserver"], json!(["223.5.5.5", "119.29.29.29"]));
        assert_eq!(
            dns["nameserver-policy"]["+.example.com"],
            json!("223.5.5.5")
        );
        assert_eq!(dns["nameserver-policy"]["+.internal"], json!("system://"));
    }
}
