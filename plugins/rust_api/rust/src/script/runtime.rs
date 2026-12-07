use super::timers::{TimerId, TimerPumpResult, TimerRequest, TimerResult, Timers};
use super::{console, describe, transport_value, MEMORY_LIMIT, STACK_SIZE, TIMEOUT};
use rquickjs::context::EvalOptions;
use rquickjs::function::This;
use rquickjs::{CatchResultExt, Context, Ctx, Function, Persistent, Runtime, Value};
use std::cell::Cell;
use std::collections::{BTreeMap, HashMap};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

const MAX_CALLBACKS: usize = 4096;
const MAX_PUMP_STEPS: usize = 1024;

#[derive(Clone)]
pub(super) struct Cancellation(Arc<AtomicBool>);

impl Cancellation {
    pub(super) fn cancel(&self) {
        self.0.store(true, Ordering::Release);
    }
}

#[derive(Clone, Debug)]
pub(super) struct CallbackId {
    scope: Rc<()>,
    index: u64,
}

impl CallbackId {
    pub(super) fn index(&self) -> String {
        self.index.to_string()
    }
}

#[derive(Clone, Copy)]
enum CallbackState {
    Pending(u64),
    Failed,
}

struct Callback {
    function: Persistent<Function<'static>>,
    state: CallbackState,
}

struct LiveRuntime {
    // Persistent roots must be released before their Context and Runtime.
    callbacks: BTreeMap<u64, Callback>,
    result: Option<Persistent<Value<'static>>>,
    timers: Option<Timers>,
    context: Context,
    runtime: Runtime,
}

struct Deadline(Rc<Cell<Option<Instant>>>);

impl Drop for Deadline {
    fn drop(&mut self) {
        self.0.set(None);
    }
}

#[derive(Debug)]
pub(super) struct CallbackResult {
    pub(super) id: CallbackId,
    pub(super) result: Result<(), String>,
}

#[derive(Debug)]
pub(super) struct PumpResult {
    pub(super) callbacks: Vec<CallbackResult>,
    pub(super) ready_remaining: bool,
}

// Owner-thread integration only; application lifecycle and FRB remain separate.
// Rc also forbids Send/Sync if rquickjs's parallel feature is enabled elsewhere.
pub(super) struct OwnedRuntime {
    live: Option<LiveRuntime>,
    scope: Rc<()>,
    cancelled: Arc<AtomicBool>,
    deadline: Rc<Cell<Option<Instant>>>,
    budget: Duration,
    now_ms: u64,
    next_index: Option<u64>,
}

impl OwnedRuntime {
    pub(super) fn new() -> Result<Self, String> {
        Self::within(TIMEOUT)
    }

    fn within(budget: Duration) -> Result<Self, String> {
        let runtime = Runtime::new().map_err(|error| error.to_string())?;
        runtime.set_max_stack_size(STACK_SIZE);
        runtime.set_memory_limit(MEMORY_LIMIT);
        let cancelled = Arc::new(AtomicBool::new(false));
        let deadline = Rc::new(Cell::new(None::<Instant>));
        let signal = cancelled.clone();
        let clock = deadline.clone();
        runtime.set_interrupt_handler(Some(Box::new(move || {
            signal.load(Ordering::Acquire) || clock.get().is_some_and(|end| Instant::now() >= end)
        })));
        let context = Context::full(&runtime).map_err(|error| error.to_string())?;
        let mut owner = Self {
            live: Some(LiveRuntime {
                callbacks: BTreeMap::new(),
                result: None,
                timers: None,
                context,
                runtime,
            }),
            scope: Rc::new(()),
            cancelled,
            deadline,
            budget,
            now_ms: 0,
            next_index: Some(0),
        };
        owner.with_context(|ctx| console::install(&ctx).catch(&ctx).map_err(describe))?;
        Ok(owner)
    }

    pub(super) fn cancellation(&self) -> Cancellation {
        Cancellation(self.cancelled.clone())
    }

    pub(super) fn install_timers(&mut self) -> Result<(), String> {
        self.ensure_active()?;
        if self.live.as_ref().unwrap().timers.is_some() {
            return Ok(());
        }
        let now_ms = self.now_ms;
        match self.with_context(|ctx| Timers::install(&ctx, now_ms).catch(&ctx).map_err(describe)) {
            Ok(timers) => {
                self.live.as_mut().unwrap().timers = Some(timers);
                Ok(())
            }
            Err(error) => {
                self.dispose();
                Err(error)
            }
        }
    }

    fn timers(&self) -> Result<&Timers, String> {
        self.live
            .as_ref()
            .and_then(|live| live.timers.as_ref())
            .ok_or_else(|| "script runtime timers are not installed".to_owned())
    }

    pub(super) fn advance_timer_clock(&mut self, now_ms: u64) -> Result<(), String> {
        self.ensure_active()?;
        self.timers()?.advance_clock(now_ms)?;
        self.now_ms = now_ms;
        Ok(())
    }

    pub(super) fn take_timer_requests(
        &mut self,
        limit: usize,
    ) -> Result<Vec<TimerRequest>, String> {
        self.ensure_active()?;
        Self::check_pump_limit(limit)?;
        Ok(self.timers()?.take_requests(limit))
    }

    pub(super) fn queue_timer_event(&mut self, id: &TimerId, now_ms: u64) -> Result<bool, String> {
        self.ensure_active()?;
        let queued = self.timers()?.queue_event(id, now_ms)?;
        if queued {
            self.now_ms = now_ms;
        }
        Ok(queued)
    }

    pub(super) fn pump_timer_events(&mut self, limit: usize) -> Result<TimerPumpResult, String> {
        self.ensure_active()?;
        Self::check_pump_limit(limit)?;
        self.timers()?;
        let _deadline = self.arm_deadline();
        let mut callbacks = Vec::new();
        for _ in 0..limit {
            let Some((id, value)) = self.timers()?.next_event() else {
                break;
            };
            let result = self.with_context(move |ctx| Timers::invoke(&ctx, value));
            self.ensure_active()?;
            let failed = result.is_err();
            self.timers()?.retire(&id, !failed);
            callbacks.push(TimerResult { id, result });
            if failed {
                break;
            }
        }
        Ok(TimerPumpResult {
            callbacks,
            ready_remaining: self.timers()?.ready(),
        })
    }

    pub(super) fn cancel_timer(&mut self, id: &TimerId) -> Result<bool, String> {
        self.ensure_active()?;
        self.timers()?.cancel(id)
    }

    pub(super) fn retained_timers(&mut self) -> Result<usize, String> {
        self.ensure_active()?;
        Ok(self.timers()?.retained())
    }

    pub(super) fn release_failed_timers(&mut self, limit: usize) -> Result<usize, String> {
        self.ensure_active()?;
        Self::check_pump_limit(limit)?;
        Ok(self.timers()?.release_failed(limit))
    }

    fn ensure_active(&mut self) -> Result<(), String> {
        if self.cancelled.load(Ordering::Acquire) {
            self.dispose();
            return Err("script runtime cancelled".to_owned());
        }
        if self.live.is_none() {
            return Err("script runtime disposed".to_owned());
        }
        Ok(())
    }

    fn arm_deadline(&self) -> Deadline {
        // A pump has one shared execution budget, not one budget per callback.
        if self.deadline.get().is_none() {
            self.deadline.set(Some(Instant::now() + self.budget));
        }
        Deadline(self.deadline.clone())
    }

    fn with_context<R>(
        &mut self,
        operation: impl for<'js> FnOnce(Ctx<'js>) -> Result<R, String>,
    ) -> Result<R, String> {
        if self.cancelled.load(Ordering::Acquire) {
            // A queued operation may capture roots that must precede teardown.
            drop(operation);
            self.dispose();
            return Err("script runtime cancelled".to_owned());
        }
        if self.live.is_none() {
            return Err("script runtime disposed".to_owned());
        }
        let inherited = self.deadline.get().is_some();
        let deadline = if inherited {
            None
        } else {
            Some(self.arm_deadline())
        };
        let result = self.live.as_ref().unwrap().context.with(operation);
        drop(deadline);
        if self.cancelled.load(Ordering::Acquire) {
            // R can be a freshly rooted callback; drop it before the runtime.
            drop(result);
            self.dispose();
            return Err("script runtime cancelled".to_owned());
        }
        result
    }

    pub(super) fn evaluate(&mut self, source: &str) -> Result<String, String> {
        self.with_context(|ctx| {
            let is_array: Function = ctx.eval("Array.isArray").catch(&ctx).map_err(describe)?;
            let mut options = EvalOptions::default();
            options.strict = false;
            let result: Value = ctx
                .eval_with_options(source, options)
                .catch(&ctx)
                .map_err(describe)?;
            if result.is_undefined() || result.is_null() || result.is_promise() {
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

    pub(super) fn evaluate_rooted(&mut self, source: &str) -> Result<String, String> {
        self.ensure_active()?;
        self.live.as_mut().unwrap().result.take();
        let (output, result) = self.with_context(|ctx| {
            let is_array: Function = ctx.eval("Array.isArray").catch(&ctx).map_err(describe)?;
            let mut options = EvalOptions::default();
            options.strict = false;
            let result: Value = ctx
                .eval_with_options(source, options)
                .catch(&ctx)
                .map_err(describe)?;
            if result.is_undefined() || result.is_null() || result.is_promise() {
                return Ok(("[\"flclash-js\",1,[\"null\"]]".to_owned(), None));
            }
            let rooted = Persistent::save(&ctx, result.clone());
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
            Ok((output, Some(rooted)))
        })?;
        self.live.as_mut().unwrap().result = result;
        Ok(output)
    }

    pub(super) fn snapshot(&mut self) -> Result<String, String> {
        self.ensure_active()?;
        let Some(result) = self.live.as_ref().unwrap().result.as_ref().cloned() else {
            return Ok("[\"flclash-js\",1,[\"null\"]]".to_owned());
        };
        self.with_context(move |ctx| {
            let result = result.restore(&ctx).catch(&ctx).map_err(describe)?;
            let is_array: Function = ctx.eval("Array.isArray").catch(&ctx).map_err(describe)?;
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

    pub(super) fn schedule_callback(
        &mut self,
        expression: &str,
        timeout_ms: i64,
    ) -> Result<CallbackId, String> {
        self.ensure_active()?;
        let delay = u64::try_from(timeout_ms)
            .map_err(|_| "negative timer delays require an explicit host policy".to_owned())?;
        let due = self
            .now_ms
            .checked_add(delay)
            .ok_or_else(|| "timer deadline overflow".to_owned())?;
        let index = self
            .next_index
            .ok_or_else(|| "callback IDs exhausted".to_owned())?;
        if self.live.as_ref().unwrap().callbacks.len() >= MAX_CALLBACKS {
            return Err("script runtime callback limit exceeded".to_owned());
        }
        let function = self.with_context(|ctx| {
            let mut options = EvalOptions::default();
            options.strict = false;
            let function: Function = ctx
                .eval_with_options(expression, options)
                .catch(&ctx)
                .map_err(describe)?;
            Ok(Persistent::save(&ctx, function))
        })?;
        self.live.as_mut().unwrap().callbacks.insert(
            index,
            Callback {
                function,
                state: CallbackState::Pending(due),
            },
        );
        self.next_index = index.checked_add(1);
        Ok(CallbackId {
            scope: self.scope.clone(),
            index,
        })
    }

    pub(super) fn cancel_callback(&mut self, id: &CallbackId) -> Result<bool, String> {
        self.ensure_active()?;
        if !Rc::ptr_eq(&self.scope, &id.scope) {
            return Err("callback belongs to a different runtime".to_owned());
        }
        Ok(self
            .live
            .as_mut()
            .unwrap()
            .callbacks
            .remove(&id.index)
            .is_some())
    }

    pub(super) fn retained_callbacks(&mut self) -> Result<usize, String> {
        self.ensure_active()?;
        Ok(self.live.as_ref().unwrap().callbacks.len())
    }

    pub(super) fn next_deadline_ms(&mut self) -> Result<Option<u64>, String> {
        self.ensure_active()?;
        Ok(self
            .live
            .as_ref()
            .unwrap()
            .callbacks
            .values()
            .filter_map(|callback| match callback.state {
                CallbackState::Pending(due) => Some(due),
                CallbackState::Failed => None,
            })
            .min())
    }

    pub(super) fn pump(&mut self, now_ms: u64, limit: usize) -> Result<PumpResult, String> {
        self.ensure_active()?;
        Self::check_pump_limit(limit)?;
        if now_ms < self.now_ms {
            return Err("logical timer clock cannot move backwards".to_owned());
        }
        if let Some(timers) = &self.live.as_ref().unwrap().timers {
            timers.advance_clock(now_ms)?;
        }
        self.now_ms = now_ms;
        let _deadline = self.arm_deadline();
        let mut callbacks = Vec::new();
        for _ in 0..limit {
            let next = self
                .live
                .as_ref()
                .unwrap()
                .callbacks
                .iter()
                .filter_map(|(&index, callback)| match callback.state {
                    CallbackState::Pending(due) if due <= now_ms => Some((due, index)),
                    _ => None,
                })
                .min();
            let Some((_, index)) = next else { break };
            let function = self.live.as_ref().unwrap().callbacks[&index]
                .function
                .clone();
            let result = self.with_context(move |ctx| {
                let function = function.restore(&ctx).catch(&ctx).map_err(describe)?;
                let call: Function = function.get("call").catch(&ctx).map_err(describe)?;
                call.call::<_, Value>((This(function),))
                    .catch(&ctx)
                    .map_err(describe)?;
                Ok(())
            });
            self.ensure_active()?;
            let failed = result.is_err();
            let live = self.live.as_mut().unwrap();
            if failed {
                // AOT deletes after .call(); throw cleanup/retry is not established.
                live.callbacks.get_mut(&index).unwrap().state = CallbackState::Failed;
            } else {
                live.callbacks.remove(&index);
            }
            callbacks.push(CallbackResult {
                id: CallbackId {
                    scope: self.scope.clone(),
                    index,
                },
                result,
            });
            if failed {
                break;
            }
        }
        let ready_remaining = self.next_deadline_ms()?.is_some_and(|due| due <= now_ms);
        Ok(PumpResult {
            callbacks,
            ready_remaining,
        })
    }

    pub(super) fn pump_jobs(&mut self, limit: usize) -> Result<usize, String> {
        self.ensure_active()?;
        Self::check_pump_limit(limit)?;
        let _deadline = self.arm_deadline();
        let mut executed = 0;
        for _ in 0..limit {
            let result = self
                .live
                .as_ref()
                .unwrap()
                .runtime
                .execute_pending_job()
                .map_err(|error| {
                    error.0.with(|ctx| {
                        describe(rquickjs::CaughtError::from_error(
                            &ctx,
                            rquickjs::Error::Exception,
                        ))
                    })
                });
            self.ensure_active()?;
            if !result? {
                break;
            }
            executed += 1;
        }
        Ok(executed)
    }

    fn check_pump_limit(limit: usize) -> Result<(), String> {
        if limit > MAX_PUMP_STEPS {
            return Err("script runtime pump step limit exceeded".to_owned());
        }
        Ok(())
    }

    pub(super) fn dispose(&mut self) {
        self.deadline.set(None);
        self.live.take();
    }
}

impl Drop for OwnedRuntime {
    fn drop(&mut self) {
        self.dispose();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value as Json};

    fn scalar(owner: &mut OwnedRuntime, source: &str) -> Json {
        let output: Json = serde_json::from_str(&owner.evaluate(source).unwrap()).unwrap();
        output[2].clone()
    }

    #[test]
    fn retained_closure_reenters_same_lexical_context_after_return_and_gc() {
        let mut owner = OwnedRuntime::new().unwrap();
        assert_eq!(scalar(&mut owner, "let count = 2; const make = (() => { let n = 5; return () => { count += ++n; }; })(); count"), json!(["int", 2]));
        let id = owner.schedule_callback("make", 25).unwrap();
        owner.live.as_ref().unwrap().runtime.run_gc();
        assert!(owner.pump(24, 10).unwrap().callbacks.is_empty());
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 2]));
        let fired = owner.pump(25, 10).unwrap();
        assert_eq!(fired.callbacks[0].id.index(), id.index());
        assert!(fired.callbacks[0].result.is_ok());
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 8]));
        assert_eq!(owner.retained_callbacks().unwrap(), 0);
        assert!(owner.pump(100, 10).unwrap().callbacks.is_empty());
    }

    #[test]
    fn zero_delay_requires_pump_and_callback_receives_no_arguments_or_receiver() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.evaluate("let result = 'waiting'; 0").unwrap();
        owner.schedule_callback("(function () { 'use strict'; result = this === undefined && arguments.length === 0; })", 0).unwrap();
        assert_eq!(scalar(&mut owner, "result"), json!(["string", "waiting"]));
        assert!(owner.pump(0, 0).unwrap().ready_remaining);
        assert!(owner.pump(0, 1).unwrap().callbacks[0].result.is_ok());
        assert_eq!(scalar(&mut owner, "result"), json!(["bool", true]));
    }

    #[test]
    fn explicit_logical_milliseconds_and_ties_are_deterministic_and_bounded() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.evaluate("let order = ''; 0").unwrap();
        let late = owner.schedule_callback("() => order += 'c'", 30).unwrap();
        let first = owner.schedule_callback("() => order += 'a'", 10).unwrap();
        let second = owner.schedule_callback("() => order += 'b'", 10).unwrap();
        assert_eq!(
            (late.index(), first.index(), second.index()),
            ("0".into(), "1".into(), "2".into())
        );
        assert_eq!(owner.next_deadline_ms().unwrap(), Some(10));
        let one = owner.pump(30, 1).unwrap();
        assert_eq!(one.callbacks.len(), 1);
        assert!(one.ready_remaining);
        assert_eq!(scalar(&mut owner, "order"), json!(["string", "a"]));
        assert_eq!(owner.pump(30, 2).unwrap().callbacks.len(), 2);
        assert_eq!(scalar(&mut owner, "order"), json!(["string", "abc"]));
        assert!(owner.pump(29, 1).unwrap_err().contains("backwards"));
    }

    #[test]
    fn cancellation_is_idempotent_scope_checked_and_never_reuses_ids() {
        let mut left = OwnedRuntime::new().unwrap();
        let mut right = OwnedRuntime::new().unwrap();
        left.evaluate("let count = 0; 0").unwrap();
        right.evaluate("let count = 50; 0").unwrap();
        let a = left.schedule_callback("() => count++", 1).unwrap();
        let b = right.schedule_callback("() => count++", 1).unwrap();
        assert_eq!((a.index(), b.index()), ("0".into(), "0".into()));
        assert!(left
            .cancel_callback(&b)
            .unwrap_err()
            .contains("different runtime"));
        assert!(left.cancel_callback(&a).unwrap());
        assert!(!left.cancel_callback(&a).unwrap());
        let next = left.schedule_callback("() => count++", 1).unwrap();
        assert_eq!(next.index(), "1");
        left.pump(1, 10).unwrap();
        assert_eq!(scalar(&mut left, "count"), json!(["int", 1]));
        assert_eq!(scalar(&mut right, "count"), json!(["int", 50]));
        right.pump(1, 10).unwrap();
        assert_eq!(scalar(&mut right, "count"), json!(["int", 51]));
        assert!(!left.cancel_callback(&next).unwrap());
    }

    #[test]
    fn callback_throw_is_reported_once_and_root_retained_until_explicit_release() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.evaluate("let count = 0; 0").unwrap();
        let bad = owner
            .schedule_callback("() => { count++; throw new Error('timer fixture'); }", 0)
            .unwrap();
        owner.schedule_callback("() => count += 10", 0).unwrap();
        let report = owner.pump(0, 10).unwrap();
        assert_eq!(report.callbacks.len(), 1);
        assert!(report.callbacks[0]
            .result
            .as_ref()
            .unwrap_err()
            .contains("timer fixture"));
        assert!(report.ready_remaining);
        assert_eq!(owner.retained_callbacks().unwrap(), 2);
        assert_eq!(owner.pump(0, 10).unwrap().callbacks.len(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 11]));
        assert_eq!(owner.next_deadline_ms().unwrap(), None);
        assert_eq!(owner.retained_callbacks().unwrap(), 1);
        assert!(owner.cancel_callback(&bad).unwrap());
        assert_eq!(owner.retained_callbacks().unwrap(), 0);
    }

    #[test]
    fn disposal_with_roots_and_jobs_is_terminal_and_repeatable() {
        for _ in 0..16 {
            let mut owner = OwnedRuntime::new().unwrap();
            owner
                .evaluate("let count = 0; Promise.resolve().then(() => count++); 0")
                .unwrap();
            let id = owner.schedule_callback("() => count++", 0).unwrap();
            owner.dispose();
            owner.dispose();
            assert!(owner.live.is_none());
            assert!(owner.evaluate("1").unwrap_err().contains("disposed"));
            assert!(owner
                .schedule_callback("() => {}", 0)
                .unwrap_err()
                .contains("disposed"));
            assert!(owner.pump(10, 10).unwrap_err().contains("disposed"));
            assert!(owner.pump_jobs(10).unwrap_err().contains("disposed"));
            assert!(owner.cancel_callback(&id).unwrap_err().contains("disposed"));
        }
    }

    #[test]
    fn cancellation_interrupts_running_js_without_sharing_quickjs_handles() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.schedule_callback("() => {}", 0).unwrap();
        let signal = owner.cancellation();
        let worker = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(25));
            signal.cancel();
        });
        let started = Instant::now();
        assert!(owner
            .evaluate("while (true) {}")
            .unwrap_err()
            .contains("cancelled"));
        worker.join().unwrap();
        assert!(started.elapsed() < Duration::from_secs(3));
        assert!(owner.live.is_none());
        assert!(owner.pump(1, 1).unwrap_err().contains("cancelled"));
    }

    #[test]
    fn cancellation_before_context_entry_releases_captured_roots_before_runtime() {
        let mut owner = OwnedRuntime::new().unwrap();
        let id = owner.schedule_callback("() => {}", 0).unwrap();
        let root = owner.live.as_ref().unwrap().callbacks[&id.index]
            .function
            .clone();
        owner.cancellation().cancel();
        let result = owner.with_context(move |_| {
            drop(root);
            Ok(())
        });
        assert!(result.unwrap_err().contains("cancelled"));
        assert!(owner.live.is_none());
    }

    #[test]
    fn cancellation_after_context_work_releases_new_roots_before_runtime() {
        let mut owner = OwnedRuntime::new().unwrap();
        let signal = owner.cancellation();
        let result = owner.with_context(move |ctx| {
            let function: Function = ctx.eval("() => {}").catch(&ctx).map_err(describe)?;
            let root = Persistent::save(&ctx, function);
            signal.cancel();
            Ok(root)
        });
        assert!(result.unwrap_err().contains("cancelled"));
        assert!(owner.live.is_none());
    }

    #[test]
    fn cancellation_before_entry_prevents_callback_or_job_execution() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner
            .schedule_callback("() => { throw new Error('must not execute'); }", 0)
            .unwrap();
        owner.cancellation().cancel();
        assert!(owner.pump(0, 10).unwrap_err().contains("cancelled"));
        assert!(owner.live.is_none());
        assert!(owner.pump_jobs(10).unwrap_err().contains("cancelled"));
    }

    #[test]
    fn promise_jobs_only_run_through_an_explicit_bounded_job_pump() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner
            .evaluate("let count = 0; Promise.resolve().then(() => count++).then(() => count++); 0")
            .unwrap();
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 0]));
        assert!(owner.pump(0, 10).unwrap().callbacks.is_empty());
        assert_eq!(owner.pump_jobs(1).unwrap(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 1]));
        assert_eq!(owner.pump_jobs(10).unwrap(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 2]));
        assert_eq!(scalar(&mut owner, "Promise.resolve(7)"), json!(["null"]));
    }

    #[test]
    fn evaluation_and_timer_and_job_loops_have_execution_deadlines() {
        let mut owner = OwnedRuntime::within(Duration::from_millis(30)).unwrap();
        let started = Instant::now();
        assert!(!owner.evaluate("while (true) {}").unwrap_err().is_empty());
        owner
            .schedule_callback("() => { while (true) {} }", 0)
            .unwrap();
        assert!(owner.pump(0, 1).unwrap().callbacks[0].result.is_err());
        owner
            .evaluate("Promise.resolve().then(() => { while (true) {} }); 0")
            .unwrap();
        assert!(owner.pump_jobs(1).unwrap_err().contains("interrupted"));
        assert!(started.elapsed() < Duration::from_secs(3));
        assert_eq!(scalar(&mut owner, "1 + 2"), json!(["int", 3]));
    }

    #[test]
    fn rejects_unknown_negative_delays_overflow_and_unbounded_pumps_without_running_source() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.evaluate("let touched = false; 0").unwrap();
        assert!(owner
            .schedule_callback("(touched = true, () => {})", -1)
            .unwrap_err()
            .contains("host policy"));
        assert!(owner.schedule_callback("42", 0).is_err());
        assert_eq!(owner.retained_callbacks().unwrap(), 0);
        assert!(owner.pump(1, MAX_PUMP_STEPS + 1).is_err());
        assert_eq!(owner.now_ms, 0);
        assert!(owner.pump_jobs(MAX_PUMP_STEPS + 1).is_err());
        owner.pump(u64::MAX, 0).unwrap();
        assert!(owner
            .schedule_callback("(touched = true, () => {})", 1)
            .unwrap_err()
            .contains("overflow"));
        assert_eq!(scalar(&mut owner, "touched"), json!(["bool", false]));
        owner.next_index = None;
        assert!(owner
            .schedule_callback("() => {}", 0)
            .unwrap_err()
            .contains("exhausted"));
    }

    #[test]
    fn roots_are_bounded_and_no_browser_timer_or_transport_is_advertised() {
        let mut owner = OwnedRuntime::new().unwrap();
        assert_eq!(scalar(&mut owner, "[typeof setTimeout, typeof clearTimeout, typeof fetch, typeof XMLHttpRequest].join(',')"), json!(["string", "undefined,undefined,undefined,undefined"]));
        for _ in 0..MAX_CALLBACKS {
            owner.schedule_callback("() => {}", 0).unwrap();
        }
        assert!(owner
            .schedule_callback("() => {}", 0)
            .unwrap_err()
            .contains("callback limit"));
        assert_eq!(owner.retained_callbacks().unwrap(), MAX_CALLBACKS);
        owner.dispose();
    }

    #[test]
    fn js_timer_registration_routes_milliseconds_and_retains_same_context_after_return_and_gc() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner.advance_timer_clock(100).unwrap();
        assert_eq!(
            scalar(
                &mut owner,
                r#"
            let total = 2;
            let seen;
            const result = (() => {
                let lexical = 5;
                return setTimeout(function() {
                    'use strict';
                    total += ++lexical;
                    seen = this === undefined && arguments.length === 0;
                }, 25, 'not forwarded');
            })();
            typeof result
        "#
            ),
            json!(["string", "undefined"])
        );
        let mut requests = owner.take_timer_requests(1).unwrap();
        let request = requests.pop().unwrap();
        assert_eq!(request.channel, "SetTimeout");
        assert_eq!(request.id.index(), "0");
        assert_eq!((request.timeout_ms, request.deadline_ms), (25, 125));
        assert!(owner.take_timer_requests(10).unwrap().is_empty());
        owner.live.as_ref().unwrap().runtime.run_gc();
        assert!(owner.pump_timer_events(10).unwrap().callbacks.is_empty());
        assert!(owner
            .queue_timer_event(&request.id, 124)
            .unwrap_err()
            .contains("before"));
        assert_eq!(scalar(&mut owner, "total"), json!(["int", 2]));
        assert!(owner.queue_timer_event(&request.id, 125).unwrap());
        assert!(!owner.queue_timer_event(&request.id, 125).unwrap());
        assert!(owner.pump_timer_events(0).unwrap().ready_remaining);
        let fired = owner.pump_timer_events(1).unwrap();
        assert_eq!(fired.callbacks[0].id.index(), "0");
        assert!(fired.callbacks[0].result.is_ok());
        assert!(!fired.ready_remaining);
        assert_eq!(scalar(&mut owner, "total"), json!(["int", 8]));
        assert_eq!(scalar(&mut owner, "seen"), json!(["bool", true]));
        assert_eq!(owner.retained_timers().unwrap(), 0);
        assert!(!owner.queue_timer_event(&request.id, 126).unwrap());
        assert!(owner.pump_timer_events(10).unwrap().callbacks.is_empty());
    }

    #[test]
    fn js_timer_events_are_fifo_step_bounded_and_nested_timers_require_host_delivery() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let order = '';
            setTimeout(() => { order += 'a'; setTimeout(() => order += 'c', 0); }, 10);
            setTimeout(() => order += 'b', 10);
            0
        "#,
            )
            .unwrap();
        let requests = owner.take_timer_requests(2).unwrap();
        assert!(owner.queue_timer_event(&requests[1].id, 10).unwrap());
        assert!(owner.queue_timer_event(&requests[0].id, 10).unwrap());
        let first = owner.pump_timer_events(1).unwrap();
        assert_eq!(first.callbacks[0].id.index(), "1");
        assert!(first.ready_remaining);
        let second = owner.pump_timer_events(10).unwrap();
        assert_eq!(second.callbacks.len(), 1);
        assert_eq!(scalar(&mut owner, "order"), json!(["string", "ba"]));
        let nested = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(nested.id.index(), "2");
        assert_eq!((nested.timeout_ms, nested.deadline_ms), (0, 10));
        assert!(owner.pump_timer_events(10).unwrap().callbacks.is_empty());
        owner.queue_timer_event(&nested.id, 10).unwrap();
        assert!(owner.pump_timer_events(1).unwrap().callbacks[0]
            .result
            .is_ok());
        assert_eq!(scalar(&mut owner, "order"), json!(["string", "bac"]));
        assert_eq!(owner.retained_timers().unwrap(), 0);
    }

    #[test]
    fn js_timer_host_cancellation_is_scoped_terminal_and_removes_queued_events() {
        let mut left = OwnedRuntime::new().unwrap();
        let mut right = OwnedRuntime::new().unwrap();
        left.install_timers().unwrap();
        right.install_timers().unwrap();
        left.evaluate(
            "let count = 0; setTimeout(() => count++, 0); setTimeout(() => count++, 0); 0",
        )
        .unwrap();
        right.evaluate("setTimeout(() => {}, 0); 0").unwrap();
        let left_requests = left.take_timer_requests(2).unwrap();
        let right_request = right.take_timer_requests(1).unwrap().pop().unwrap();
        assert!(left
            .queue_timer_event(&right_request.id, 0)
            .unwrap_err()
            .contains("different runtime"));
        assert!(left
            .cancel_timer(&right_request.id)
            .unwrap_err()
            .contains("different runtime"));
        left.queue_timer_event(&left_requests[0].id, 0).unwrap();
        assert!(left.cancel_timer(&left_requests[0].id).unwrap());
        assert!(!left.cancel_timer(&left_requests[0].id).unwrap());
        assert!(left.cancel_timer(&left_requests[1].id).unwrap());
        assert!(left.pump_timer_events(10).unwrap().callbacks.is_empty());
        assert_eq!(scalar(&mut left, "count"), json!(["int", 0]));
        left.evaluate("setTimeout(() => count++, 0); 0").unwrap();
        let next = left.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(next.id.index(), "2");
        assert!(!left.queue_timer_event(&left_requests[0].id, 0).unwrap());
        left.dispose();
        assert!(left
            .queue_timer_event(&next.id, 0)
            .unwrap_err()
            .contains("disposed"));
        assert!(left
            .cancel_timer(&next.id)
            .unwrap_err()
            .contains("disposed"));
        assert!(left.install_timers().unwrap_err().contains("disposed"));
        let mut replacement = OwnedRuntime::new().unwrap();
        replacement.install_timers().unwrap();
        assert!(replacement
            .queue_timer_event(&next.id, 0)
            .unwrap_err()
            .contains("different runtime"));
    }

    #[test]
    fn js_timer_throw_is_reported_once_retained_then_explicitly_released() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let count = 0;
            setTimeout(() => { count++; throw new Error('JS timer fixture'); }, 0);
            setTimeout(() => count += 10, 0);
            0
        "#,
            )
            .unwrap();
        let requests = owner.take_timer_requests(2).unwrap();
        for request in &requests {
            owner.queue_timer_event(&request.id, 0).unwrap();
        }
        let first = owner.pump_timer_events(10).unwrap();
        assert_eq!(first.callbacks.len(), 1);
        assert!(first.callbacks[0]
            .result
            .as_ref()
            .unwrap_err()
            .contains("JS timer fixture"));
        assert!(first.ready_remaining);
        assert_eq!(owner.retained_timers().unwrap(), 2);
        assert!(!owner.queue_timer_event(&requests[0].id, 0).unwrap());
        assert_eq!(owner.pump_timer_events(10).unwrap().callbacks.len(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 11]));
        assert_eq!(owner.release_failed_timers(0).unwrap(), 0);
        assert_eq!(owner.release_failed_timers(1).unwrap(), 1);
        assert_eq!(owner.retained_timers().unwrap(), 0);
        assert!(!owner.cancel_timer(&requests[0].id).unwrap());
    }

    #[test]
    fn js_timer_nullish_and_json_nonfinite_delays_follow_the_evidenced_null_default_only() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let count = 0;
            for (const delay of [undefined, null, NaN, Infinity, -Infinity, -0]) {
                setTimeout(() => count++, delay);
            }
            0
        "#,
            )
            .unwrap();
        let requests = owner.take_timer_requests(10).unwrap();
        assert_eq!(requests.len(), 6);
        for request in &requests {
            assert_eq!((request.timeout_ms, request.deadline_ms), (0, 0));
            owner.queue_timer_event(&request.id, 0).unwrap();
        }
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 0]));
        assert_eq!(owner.pump_timer_events(10).unwrap().callbacks.len(), 6);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 6]));
        assert_eq!(owner.retained_timers().unwrap(), 0);
    }

    #[test]
    fn js_timer_negative_delays_become_zero_but_malformed_and_inexact_delays_are_rejected() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        assert_eq!(
            scalar(
                &mut owner,
                r#"
            let touched = 0;
            let returns = true;
            setTimeout(() => touched++, -1);
            for (const delay of ['5', true, 0.25, {}, [], 9007199254740992]) {
                returns = returns && setTimeout(() => touched++, delay) === undefined;
            }
            setTimeout(() => touched++, 1n);
            setTimeout(() => touched++, {toJSON() { throw new Error('delay fixture'); }});
            returns
        "#
            ),
            json!(["bool", true])
        );
        let requests = owner.take_timer_requests(10).unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!((requests[0].timeout_ms, requests[0].deadline_ms), (0, 0));
        assert_eq!(owner.retained_timers().unwrap(), 9);
        assert!(owner.pump_timer_events(10).unwrap().callbacks.is_empty());
        assert_eq!(scalar(&mut owner, "touched"), json!(["int", 0]));
        owner.queue_timer_event(&requests[0].id, 0).unwrap();
        assert_eq!(owner.pump_timer_events(10).unwrap().callbacks.len(), 1);
        assert_eq!(scalar(&mut owner, "touched"), json!(["int", 1]));
        assert_eq!(owner.retained_timers().unwrap(), 8);
        assert_eq!(owner.release_failed_timers(4).unwrap(), 4);
        assert_eq!(owner.release_failed_timers(10).unwrap(), 4);
        owner.evaluate("setTimeout(() => touched++, 1); 0").unwrap();
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(request.id.index(), "9");
        assert_eq!((request.timeout_ms, request.deadline_ms), (1, 1));
        assert!(owner.cancel_timer(&request.id).unwrap());
    }

    #[test]
    fn js_timer_nonfunctions_and_custom_call_use_the_evidenced_call_expression() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let count = 0;
            setTimeout(42, 0);
            setTimeout('count += 1000', 0);
            setTimeout(null, 0);
            setTimeout({call() { count += 3; }}, 0);
            const callback = () => count += 100;
            callback.call = function() { count += 5; };
            setTimeout(callback, 0);
            0
        "#,
            )
            .unwrap();
        let requests = owner.take_timer_requests(10).unwrap();
        assert_eq!(requests.len(), 5);
        for request in &requests {
            owner.queue_timer_event(&request.id, 0).unwrap();
        }
        for _ in 0..3 {
            let report = owner.pump_timer_events(10).unwrap();
            assert_eq!(report.callbacks.len(), 1);
            assert!(report.callbacks[0].result.is_err());
            assert!(report.ready_remaining);
        }
        let report = owner.pump_timer_events(10).unwrap();
        assert_eq!(report.callbacks.len(), 2);
        assert!(report
            .callbacks
            .iter()
            .all(|callback| callback.result.is_ok()));
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 8]));
        assert_eq!(owner.retained_timers().unwrap(), 3);
        assert_eq!(owner.release_failed_timers(10).unwrap(), 3);
    }

    #[test]
    fn js_timer_routing_is_real_and_preserves_console_without_advertising_other_apis() {
        let mut owner = OwnedRuntime::new().unwrap();
        assert!(owner
            .take_timer_requests(1)
            .unwrap_err()
            .contains("not installed"));
        assert!(owner
            .advance_timer_clock(1)
            .unwrap_err()
            .contains("not installed"));
        owner.install_timers().unwrap();
        assert_eq!(scalar(&mut owner, "[typeof setTimeout, typeof clearTimeout, typeof fetch, typeof XMLHttpRequest].join(',')"), json!(["string", "function,undefined,undefined,undefined"]));
        assert_eq!(
            scalar(
                &mut owner,
                "typeof sendMessage('ConsoleLog', '[\"log\",\"timer fixture\"]')"
            ),
            json!(["string", "undefined"])
        );
        assert!(owner
            .evaluate("sendMessage('SetTimeout', 'not json')")
            .is_err());
        assert!(owner.evaluate("sendMessage('SetTimeout', '{}')").is_err());
        assert!(owner
            .evaluate("sendMessage('SetTimeout', '{\"timeoutIndex\":\"0\",\"timeout\":0}')")
            .unwrap_err()
            .contains("absent"));
        assert!(owner
            .evaluate("sendMessage('SetTimeout', 7)")
            .unwrap_err()
            .contains("string arguments"));
        assert!(owner
            .evaluate("sendMessage('SetTimeout', ' '.repeat(16385))")
            .unwrap_err()
            .contains("message limit"));
        assert_eq!(
            scalar(&mut owner, "typeof sendMessage('UnknownFixture', '{}')"),
            json!(["string", "undefined"])
        );
        owner.evaluate(r#"
            let routed = '';
            const real = sendMessage;
            sendMessage = function(channel, message) { routed = channel + ':' + message; return real(channel, message); };
            setTimeout(() => {}, 7);
            0
        "#).unwrap();
        assert_eq!(
            scalar(&mut owner, "routed"),
            json!([
                "string",
                "SetTimeout:{\"timeoutIndex\":\"0\",\"timeout\":7}"
            ])
        );
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert!(owner
            .evaluate("sendMessage('SetTimeout', '{\"timeoutIndex\":\"0\",\"timeout\":7}')")
            .unwrap_err()
            .contains("already routed"));
        owner.install_timers().unwrap();
        owner.evaluate("setTimeout(() => {}, 1); 0").unwrap();
        assert_eq!(owner.take_timer_requests(1).unwrap()[0].id.index(), "1");
        assert!(owner.cancel_timer(&request.id).unwrap());
    }

    #[test]
    fn js_timer_clock_and_limits_reject_without_reordering_or_running_callbacks() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner.advance_timer_clock(50).unwrap();
        owner
            .evaluate("let count = 0; setTimeout(() => count++, 0); 0")
            .unwrap();
        assert!(owner
            .take_timer_requests(MAX_PUMP_STEPS + 1)
            .unwrap_err()
            .contains("step limit"));
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(request.deadline_ms, 50);
        assert!(owner
            .advance_timer_clock(49)
            .unwrap_err()
            .contains("backwards"));
        assert!(owner
            .queue_timer_event(&request.id, 49)
            .unwrap_err()
            .contains("backwards"));
        assert!(owner.queue_timer_event(&request.id, 50).unwrap());
        assert!(owner
            .pump_timer_events(MAX_PUMP_STEPS + 1)
            .unwrap_err()
            .contains("step limit"));
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 0]));
        assert_eq!(owner.pump_timer_events(1).unwrap().callbacks.len(), 1);
        owner.advance_timer_clock(u64::MAX).unwrap();
        owner.evaluate("setTimeout(() => count++, 1); 0").unwrap();
        assert!(owner.take_timer_requests(1).unwrap().is_empty());
        assert_eq!(owner.release_failed_timers(1).unwrap(), 1);
        owner.evaluate("setTimeout(() => count++, 0); 0").unwrap();
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(request.deadline_ms, u64::MAX);
        owner.queue_timer_event(&request.id, u64::MAX).unwrap();
        assert_eq!(owner.pump_timer_events(1).unwrap().callbacks.len(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 2]));
    }

    #[test]
    fn js_timer_requests_and_events_are_root_bounded_and_cancellation_frees_capacity() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate("for (let i = 0; i < 4097; i++) setTimeout(() => {}, 0); 0")
            .unwrap();
        assert_eq!(owner.retained_timers().unwrap(), 4096);
        let mut ids = Vec::new();
        for _ in 0..4 {
            let requests = owner.take_timer_requests(MAX_PUMP_STEPS).unwrap();
            assert_eq!(requests.len(), MAX_PUMP_STEPS);
            for request in requests {
                assert!(owner.queue_timer_event(&request.id, 0).unwrap());
                assert!(!owner.queue_timer_event(&request.id, 0).unwrap());
                ids.push(request.id);
            }
        }
        assert!(owner.take_timer_requests(1).unwrap().is_empty());
        assert!(owner.cancel_timer(&ids[0]).unwrap());
        owner.evaluate("setTimeout(() => {}, 0); 0").unwrap();
        let next = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(next.id.index(), "4096");
        assert_eq!(owner.retained_timers().unwrap(), 4096);
        owner.queue_timer_event(&next.id, 0).unwrap();
        for _ in 0..4 {
            assert_eq!(
                owner
                    .pump_timer_events(MAX_PUMP_STEPS)
                    .unwrap()
                    .callbacks
                    .len(),
                MAX_PUMP_STEPS
            );
        }
        assert_eq!(owner.retained_timers().unwrap(), 0);
        assert!(!owner.pump_timer_events(1).unwrap().ready_remaining);
    }

    #[test]
    fn js_timer_cancel_and_dispose_release_registry_roots_before_context_teardown() {
        for _ in 0..8 {
            let mut owner = OwnedRuntime::new().unwrap();
            owner.install_timers().unwrap();
            owner
                .evaluate(
                    r#"
                setTimeout(() => {}, 0);
                setTimeout(() => {}, -1);
                setTimeout(() => { throw new Error('retained failure'); }, 0);
                Promise.resolve().then(() => setTimeout(() => {}, 0));
                0
            "#,
                )
                .unwrap();
            let requests = owner.take_timer_requests(3).unwrap();
            owner.queue_timer_event(&requests[2].id, 0).unwrap();
            assert!(owner.pump_timer_events(1).unwrap().callbacks[0]
                .result
                .is_err());
            owner.queue_timer_event(&requests[0].id, 0).unwrap();
            owner.dispose();
            owner.dispose();
            assert!(owner.live.is_none());
            assert!(owner.pump_timer_events(1).unwrap_err().contains("disposed"));
            assert!(owner.retained_timers().unwrap_err().contains("disposed"));
        }
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner.evaluate("setTimeout(() => {}, 0); 0").unwrap();
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        owner.queue_timer_event(&request.id, 0).unwrap();
        let (_, root) = owner.timers().unwrap().next_event().unwrap();
        owner.cancellation().cancel();
        let result = owner.with_context(move |ctx| Timers::invoke(&ctx, root));
        assert!(result.unwrap_err().contains("cancelled"));
        assert!(owner.live.is_none());
        let mut owner = OwnedRuntime::new().unwrap();
        let signal = owner.cancellation();
        let result = owner.with_context(move |ctx| {
            let timers = Timers::install(&ctx, 0).catch(&ctx).map_err(describe)?;
            let _: Value = ctx
                .eval("setTimeout(() => {}, 0)")
                .catch(&ctx)
                .map_err(describe)?;
            assert_eq!(timers.retained(), 1);
            signal.cancel();
            Ok(timers)
        });
        assert!(matches!(result, Err(error) if error.contains("cancelled")));
        assert!(owner.live.is_none());
    }

    #[test]
    fn js_timer_cancellation_interrupts_running_callback_without_cross_thread_js_handles() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate("setTimeout(() => { while (true) {} }, 0); 0")
            .unwrap();
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        owner.queue_timer_event(&request.id, 0).unwrap();
        let signal = owner.cancellation();
        let worker = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(25));
            signal.cancel();
        });
        assert!(owner
            .pump_timer_events(1)
            .unwrap_err()
            .contains("cancelled"));
        worker.join().unwrap();
        assert!(owner.live.is_none());
        assert!(owner
            .queue_timer_event(&request.id, 0)
            .unwrap_err()
            .contains("cancelled"));
    }

    #[test]
    fn js_timer_callbacks_share_a_bounded_deadline_and_jobs_stay_explicit() {
        let mut owner = OwnedRuntime::within(Duration::from_millis(30)).unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let count = 0;
            setTimeout(() => { Promise.resolve().then(() => count++); }, 0);
            setTimeout(() => { while (true) {} }, 0);
            0
        "#,
            )
            .unwrap();
        let requests = owner.take_timer_requests(2).unwrap();
        for request in &requests {
            owner.queue_timer_event(&request.id, 0).unwrap();
        }
        let started = Instant::now();
        let report = owner.pump_timer_events(2).unwrap();
        assert_eq!(report.callbacks.len(), 2);
        assert!(report.callbacks[0].result.is_ok());
        assert!(report.callbacks[1]
            .result
            .as_ref()
            .unwrap_err()
            .contains("interrupted"));
        assert!(started.elapsed() < Duration::from_secs(3));
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 0]));
        assert_eq!(owner.pump_jobs(1).unwrap(), 1);
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 1]));
        assert_eq!(owner.release_failed_timers(1).unwrap(), 1);
        assert_eq!(scalar(&mut owner, "Promise.resolve(7)"), json!(["null"]));
    }

    #[test]
    fn js_timer_installation_is_explicit_and_existing_one_shot_api_remains_unchanged() {
        let mut owner = OwnedRuntime::new().unwrap();
        assert_eq!(
            scalar(&mut owner, "typeof setTimeout"),
            json!(["string", "undefined"])
        );
        owner.install_timers().unwrap();
        assert_eq!(
            scalar(&mut owner, "typeof setTimeout"),
            json!(["string", "function"])
        );
        let output: Json = serde_json::from_str(&super::super::evaluate(
            "function main(config) { config.timer = typeof setTimeout; config.clear = typeof clearTimeout; return config; }",
            "{}",
        ).unwrap()).unwrap();
        assert_eq!(
            output[2],
            json!([
                "map-def",
                [
                    0,
                    [
                        ["timer", ["string", "undefined"]],
                        ["clear", ["string", "undefined"]]
                    ]
                ]
            ])
        );
    }

    #[test]
    fn js_timer_partial_install_failure_disposes_without_root_or_owner_cycles() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner
            .evaluate(
                r#"
            Object.defineProperty(globalThis, 'setTimeout', {set(value) {
                value(() => {}, 0);
                throw new Error('installation fixture');
            }});
            0
        "#,
            )
            .unwrap();
        assert!(owner
            .install_timers()
            .unwrap_err()
            .contains("installation fixture"));
        assert!(owner.live.is_none());
        assert!(owner.evaluate("1").unwrap_err().contains("disposed"));
        owner.dispose();
    }

    #[test]
    fn js_timer_json_fields_are_own_data_not_inherited_getters_or_executable_messages() {
        let mut owner = OwnedRuntime::new().unwrap();
        owner.install_timers().unwrap();
        owner
            .evaluate(
                r#"
            let count = 0;
            let inherited = 0;
            Object.defineProperty(Object.prototype, 'timeout', {
                get() { inherited++; return 1000; }, configurable: true,
            });
            setTimeout(() => count++);
            0
        "#,
            )
            .unwrap();
        let request = owner.take_timer_requests(1).unwrap().pop().unwrap();
        assert_eq!(request.timeout_ms, 0);
        assert_eq!(scalar(&mut owner, "inherited"), json!(["int", 0]));
        assert!(owner.evaluate(r#"sendMessage('SetTimeout', '{"timeoutIndex":"0); count += 1000; //","timeout":0}')"#).is_err());
        assert!(owner
            .evaluate(r#"sendMessage('SetTimeout', '{"timeoutIndex":"00","timeout":0}')"#)
            .is_err());
        owner.queue_timer_event(&request.id, 0).unwrap();
        assert!(owner.pump_timer_events(1).unwrap().callbacks[0]
            .result
            .is_ok());
        assert_eq!(scalar(&mut owner, "count"), json!(["int", 1]));
        assert_eq!(scalar(&mut owner, "inherited"), json!(["int", 0]));
    }
}
