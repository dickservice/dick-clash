use super::{
    evaluate, evaluate_within, Context, EvalOptions, Runtime, Value, MEMORY_LIMIT, STACK_SIZE,
    TIMEOUT,
};
use rquickjs::promise::PromiseState;
use serde_json::{json, Value as Json};
use std::time::{Duration, Instant};

const CONFIG: &str = r#"{"mode":"rule","proxy-providers":{}}"#;
const NULL_ROOT: &str = r#"["flclash-js",1,["null"]]"#;

#[derive(Debug, PartialEq)]
enum ProjectedMapOutcome {
    Accepted,
    RejectedNonMap,
}

// Only the two transport roots used here are projected; this is not a Dart runner.
fn project_current_adapter_map_outcome(output: &str) -> ProjectedMapOutcome {
    let envelope: Json = serde_json::from_str(output).unwrap();
    assert_eq!(envelope.as_array().unwrap().len(), 3);
    assert_eq!(envelope[0], "flclash-js");
    assert_eq!(envelope[1], 1);
    match envelope[2][0].as_str().unwrap() {
        "null" => {
            assert_eq!(envelope[2], json!(["null"]));
            ProjectedMapOutcome::RejectedNonMap
        }
        "map-def" => ProjectedMapOutcome::Accepted,
        tag => panic!("unprojected root tag: {tag}"),
    }
}

fn assert_unpumped_promise_state(script: &str, expected: PromiseState, queued_jobs: bool) {
    let runtime = Runtime::new().unwrap();
    runtime.set_max_stack_size(STACK_SIZE);
    runtime.set_memory_limit(MEMORY_LIMIT);
    let deadline = Instant::now() + TIMEOUT;
    runtime.set_interrupt_handler(Some(Box::new(move || Instant::now() >= deadline)));
    let context = Context::full(&runtime).unwrap();
    context.with(|ctx| {
        let mut options = EvalOptions::default();
        options.strict = false;
        let result: Value = ctx
            .eval_with_options(
                format!("      {script}\n      main({CONFIG})\n    "),
                options,
            )
            .unwrap();
        assert_eq!(result.as_promise().unwrap().state(), expected, "{script}");
    });
    assert_eq!(runtime.is_job_pending(), queued_jobs, "{script}");
}

fn assert_promise_reaches_map_rejection(script: &str, state: PromiseState, queued_jobs: bool) {
    assert_unpumped_promise_state(script, state, queued_jobs);
    let output =
        evaluate(script, CONFIG).expect("Promise root is not a synchronous evaluation error");
    assert_eq!(output, NULL_ROOT, "{script}");
    assert_eq!(
        project_current_adapter_map_outcome(&output),
        ProjectedMapOutcome::RejectedNonMap,
        "{script}",
    );
}

#[test]
fn root_promise_resolve_and_async_return_reject_at_the_outer_map_boundary() {
    for script in [
        "function main(c) { return Promise.resolve(c); }",
        "async function main(c) { c.mode = 'global'; return c; }",
    ] {
        assert_promise_reaches_map_rejection(script, PromiseState::Resolved, false);
    }
}

#[test]
fn root_promise_reject_and_async_throw_are_not_synchronous_evaluator_errors() {
    for script in [
        "function main() { return Promise.reject(new Error('root rejection')); }",
        "async function main() { throw new Error('async root rejection'); }",
    ] {
        assert_promise_reaches_map_rejection(script, PromiseState::Rejected, false);
    }
}

#[test]
fn root_promise_pending_without_jobs_rejects_without_waiting_or_would_block() {
    assert_promise_reaches_map_rejection(
        "function main() { return new Promise(() => {}); }",
        PromiseState::Pending,
        false,
    );
}

#[test]
fn root_promise_queued_resolution_is_not_awaited_into_a_configuration_map() {
    for script in [
        "function main(c) { return Promise.resolve().then(() => c); }",
        "async function main(c) { await Promise.resolve(); return c; }",
    ] {
        assert_promise_reaches_map_rejection(script, PromiseState::Pending, true);
    }
}

#[test]
fn root_promise_queued_rejection_is_not_promoted_to_an_evaluator_error() {
    for script in [
        "function main() { return Promise.resolve().then(() => { throw new Error('queued rejection'); }); }",
        "async function main() { await Promise.resolve(); throw new Error('queued async rejection'); }",
    ] {
        assert_promise_reaches_map_rejection(script, PromiseState::Pending, true);
    }
}

#[test]
fn root_promise_executor_still_runs_synchronously_before_the_map_rejection() {
    assert_promise_reaches_map_rejection(
        "function main() { return new Promise(() => { throw new Error('executor rejection'); }); }",
        PromiseState::Rejected,
        false,
    );

    let error = evaluate(
        "function main() { return new Promise(() => {}); } throw new Error('synchronous source error');",
        CONFIG,
    )
    .unwrap_err();
    assert!(error.contains("synchronous source error"), "{error}");
}

#[test]
fn root_promise_does_not_execute_queued_callback_code_before_map_rejection() {
    let output = evaluate_within(
        "function main() { return Promise.resolve().then(() => { while (true) {} }); }",
        CONFIG,
        Duration::from_millis(100),
    )
    .expect("queued callback must not execute, time out, or become an evaluation error");
    assert_eq!(output, NULL_ROOT);
    assert_eq!(
        project_current_adapter_map_outcome(&output),
        ProjectedMapOutcome::RejectedNonMap,
    );
}

#[test]
fn root_promise_controls_accept_synchronous_maps_including_an_empty_map() {
    for script in [
        "function main(c) { return c; }",
        "function main() { return {}; }",
    ] {
        let output = evaluate(script, CONFIG).unwrap();
        assert_ne!(output, NULL_ROOT);
        assert_eq!(
            project_current_adapter_map_outcome(&output),
            ProjectedMapOutcome::Accepted,
        );
    }
}

#[test]
fn root_promise_controls_snapshot_synchronous_maps_without_running_queued_jobs() {
    let output = evaluate(
        "function main() { const result = {phase: 'synchronous'}; Promise.resolve().then(() => { result.phase = 'queued'; }); return result; }",
        CONFIG,
    )
    .unwrap();
    assert_eq!(
        serde_json::from_str::<Json>(&output).unwrap(),
        json!([
            "flclash-js",
            1,
            ["map-def", [0, [["phase", ["string", "synchronous"]]]]]
        ]),
    );
    assert_eq!(
        project_current_adapter_map_outcome(&output),
        ProjectedMapOutcome::Accepted,
    );
}

#[test]
fn root_promise_controls_keep_a_synchronous_main_throw_on_the_error_path() {
    let error = evaluate(
        "function main() { throw new Error('synchronous main error'); }",
        CONFIG,
    )
    .unwrap_err();
    assert!(error.contains("synchronous main error"), "{error}");
}

#[test]
fn root_promise_projection_is_anchored_to_the_current_caller_and_decoder_source() {
    let caller = include_str!("../../../../../lib/common/javascript.dart");
    let awaited_evaluator = caller.find("result = await evaluator(").unwrap();
    let decode = caller.find("final decoded = input.native").unwrap();
    let native_decode = caller
        .find("? decodeJavaScriptTransport(input.result)")
        .unwrap();
    let map_guard = caller.find("if (decoded is! Map) {").unwrap();
    let rejection = caller
        .find("'script did not return a configuration object'")
        .unwrap();
    let copy = caller
        .find("return Map<String, dynamic>.from(decoded);")
        .unwrap();
    assert!(awaited_evaluator < decode && decode < native_decode && native_decode < map_guard);
    assert!(map_guard < rejection && rejection < copy);
    assert!(!caller[decode..].contains("await"));
    assert_eq!(
        caller[decode..].split_whitespace().collect::<Vec<_>>(),
        r#"final decoded = input.native
            ? decodeJavaScriptTransport(input.result)
            : json.decode(input.result);
          if (decoded is! Map) {
            throw const MessageException(
              'script did not return a configuration object',
            );
          }
          return Map<String, dynamic>.from(decoded);
        }"#
        .split_whitespace()
        .collect::<Vec<_>>(),
    );

    assert!(caller.contains("native: identical(evaluator, _nativeScriptEvaluator)"));
    assert!(caller.contains("return compute(_outboundsOf, ("));

    let decoder = include_str!("../../../../../lib/common/javascript_transport.dart");
    let null_branch = decoder.split("if (tag == 'null') {").nth(1).unwrap();
    assert!(null_branch
        .starts_with("\n      if (value.length != 1) invalid();\n      return null;\n    }"));
    assert!(decoder.contains("case 'map-def':"));
    assert!(decoder.contains("final result = <dynamic, dynamic>{};"));
    assert!(decoder.contains("return node(envelope[2], 0);"));
}
