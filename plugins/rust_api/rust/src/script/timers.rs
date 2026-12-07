use super::describe;
use rquickjs::{CatchResultExt, Ctx, Exception, Function, Persistent, Value};
use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::rc::Rc;

const MAX_TIMERS: usize = 4096;
const MAX_MESSAGE_BYTES: usize = 16 * 1024;
const MAX_SAFE_INTEGER: f64 = 9_007_199_254_740_991.0;

#[derive(Clone, Debug)]
pub(super) struct TimerId {
    scope: Rc<()>,
    index: u64,
}

impl TimerId {
    pub(super) fn index(&self) -> String {
        self.index.to_string()
    }
}

#[derive(Debug)]
pub(super) struct TimerRequest {
    pub(super) channel: &'static str,
    pub(super) id: TimerId,
    pub(super) timeout_ms: u64,
    pub(super) deadline_ms: u64,
}

#[derive(Debug)]
pub(super) struct TimerResult {
    pub(super) id: TimerId,
    pub(super) result: Result<(), String>,
}

#[derive(Debug)]
pub(super) struct TimerPumpResult {
    pub(super) callbacks: Vec<TimerResult>,
    pub(super) ready_remaining: bool,
}

#[derive(Clone, Copy)]
enum State {
    Registered,
    Pending { timeout_ms: u64, deadline_ms: u64 },
    Queued,
    Running,
    Failed,
}

struct Callback {
    value: Persistent<Value<'static>>,
    state: State,
}

struct Registry {
    callbacks: BTreeMap<u64, Callback>,
    requests: VecDeque<u64>,
    events: VecDeque<u64>,
    scope: Rc<()>,
    now_ms: u64,
    next_index: Option<u64>,
}

pub(super) struct Timers(Rc<RefCell<Registry>>);

impl Timers {
    pub(super) fn install(ctx: &Ctx<'_>, now_ms: u64) -> rquickjs::Result<Self> {
        let registry = Rc::new(RefCell::new(Registry {
            callbacks: BTreeMap::new(),
            requests: VecDeque::new(),
            events: VecDeque::new(),
            scope: Rc::new(()),
            now_ms,
            next_index: Some(0),
        }));
        // Native JS closures must not own the registry that roots JS values.
        let weak = Rc::downgrade(&registry);
        let retain = Function::new(ctx.clone(), move |value: Value<'_>| {
            let ctx = value.ctx().clone();
            let registry = weak
                .upgrade()
                .ok_or_else(|| Exception::throw_internal(&ctx, "timer owner disposed"))?;
            let mut registry = registry.borrow_mut();
            if registry.callbacks.len() >= MAX_TIMERS {
                return Err(Exception::throw_range(
                    &ctx,
                    "script runtime timer limit exceeded",
                ));
            }
            let index = registry
                .next_index
                .filter(|&index| index <= MAX_SAFE_INTEGER as u64)
                .ok_or_else(|| Exception::throw_range(&ctx, "timer IDs exhausted"))?;
            let value = Persistent::save(&ctx, value);
            registry.callbacks.insert(
                index,
                Callback {
                    value,
                    state: State::Registered,
                },
            );
            registry.next_index = index.checked_add(1);
            Ok(index.to_string())
        })?;
        let weak = Rc::downgrade(&registry);
        let route = Function::new(ctx.clone(), move |ctx: Ctx<'_>, message: String| {
            let registry = weak
                .upgrade()
                .ok_or_else(|| Exception::throw_internal(&ctx, "timer owner disposed"))?;
            let message = message.split('\0').next().unwrap();
            if message.len() > MAX_MESSAGE_BYTES {
                return Err(Exception::throw_range(
                    &ctx,
                    "SetTimeout message limit exceeded",
                ));
            }
            let value: Value = ctx.json_parse(message)?;
            let object = value
                .as_object()
                .ok_or_else(|| Exception::throw_type(&ctx, "SetTimeout expects a JSON object"))?;
            let mut fields: HashMap<String, Value> =
                object.props().collect::<rquickjs::Result<_>>()?;
            let index = fields
                .remove("timeoutIndex")
                .unwrap_or_else(|| Value::new_undefined(ctx.clone()));
            let index = index
                .as_string()
                .ok_or_else(|| {
                    Exception::throw_type(&ctx, "SetTimeout timeoutIndex must be a string")
                })?
                .to_string()?;
            let index = index
                .parse::<u64>()
                .ok()
                .filter(|parsed| parsed.to_string() == index)
                .ok_or_else(|| {
                    Exception::throw_type(&ctx, "SetTimeout timeoutIndex is not canonical")
                })?;
            {
                let mut registry = registry.borrow_mut();
                let callback = registry
                    .callbacks
                    .get_mut(&index)
                    .filter(|callback| matches!(callback.state, State::Registered))
                    .ok_or_else(|| {
                        Exception::throw_type(
                            &ctx,
                            "SetTimeout callback is absent or already routed",
                        )
                    })?;
                callback.state = State::Failed;
            }
            let timeout = fields
                .remove("timeout")
                .unwrap_or_else(|| Value::new_undefined(ctx.clone()));
            let timeout_ms = delay_ms(&ctx, &timeout)?;
            let mut registry = registry.borrow_mut();
            let deadline_ms = registry
                .now_ms
                .checked_add(timeout_ms)
                .ok_or_else(|| Exception::throw_range(&ctx, "timer deadline overflow"))?;
            registry.callbacks.get_mut(&index).unwrap().state = State::Pending {
                timeout_ms,
                deadline_ms,
            };
            registry.requests.push_back(index);
            Ok(())
        })?;
        let weak = Rc::downgrade(&registry);
        let fail = Function::new(ctx.clone(), move |index: String| {
            if let Some(registry) = weak.upgrade() {
                if let Ok(index) = index.parse::<u64>() {
                    if let Some(callback) = registry.borrow_mut().callbacks.get_mut(&index) {
                        if matches!(callback.state, State::Registered) {
                            callback.state = State::Failed;
                        }
                    }
                }
            }
        })?;
        let factory: Function = ctx.eval(
            r#"
            (function(retain, route, fail) {
                const previous = globalThis.sendMessage;
                globalThis.sendMessage = function(channel, message) {
                    if (typeof channel !== 'string' || typeof message !== 'string') {
                        return previous(channel, message);
                    }
                    if (channel.split('\0')[0] !== 'SetTimeout') {
                        return previous(channel, message);
                    }
                    return route(message);
                };
                globalThis.setTimeout = function(callback, timeout) {
                    let index;
                    try {
                        index = retain(callback);
                        sendMessage('SetTimeout', JSON.stringify({timeoutIndex: index, timeout}));
                    } catch (error) {
                        if (index !== undefined) fail(index);
                        console.error('ERROR HERE', error.message);
                    }
                };
            })
        "#,
        )?;
        factory.call::<_, ()>((retain, route, fail))?;
        Ok(Self(registry))
    }

    pub(super) fn advance_clock(&self, now_ms: u64) -> Result<(), String> {
        let mut registry = self.0.borrow_mut();
        if now_ms < registry.now_ms {
            return Err("logical timer clock cannot move backwards".to_owned());
        }
        registry.now_ms = now_ms;
        Ok(())
    }

    pub(super) fn take_requests(&self, limit: usize) -> Vec<TimerRequest> {
        let mut registry = self.0.borrow_mut();
        let mut requests = Vec::new();
        for _ in 0..limit {
            let Some(index) = registry.requests.pop_front() else {
                break;
            };
            if let State::Pending {
                timeout_ms,
                deadline_ms,
            } = registry.callbacks[&index].state
            {
                requests.push(TimerRequest {
                    channel: "SetTimeout",
                    id: TimerId {
                        scope: registry.scope.clone(),
                        index,
                    },
                    timeout_ms,
                    deadline_ms,
                });
            }
        }
        requests
    }

    pub(super) fn queue_event(&self, id: &TimerId, now_ms: u64) -> Result<bool, String> {
        let mut registry = self.0.borrow_mut();
        if !Rc::ptr_eq(&registry.scope, &id.scope) {
            return Err("timer belongs to a different runtime".to_owned());
        }
        if now_ms < registry.now_ms {
            return Err("logical timer clock cannot move backwards".to_owned());
        }
        let Some(callback) = registry.callbacks.get_mut(&id.index) else {
            return Ok(false);
        };
        let State::Pending { deadline_ms, .. } = callback.state else {
            return Ok(false);
        };
        if now_ms < deadline_ms {
            return Err("timer event arrived before its millisecond deadline".to_owned());
        }
        callback.state = State::Queued;
        registry.now_ms = now_ms;
        registry.requests.retain(|&index| index != id.index);
        registry.events.push_back(id.index);
        Ok(true)
    }

    pub(super) fn next_event(&self) -> Option<(TimerId, Persistent<Value<'static>>)> {
        let mut registry = self.0.borrow_mut();
        let index = registry.events.pop_front()?;
        let callback = registry.callbacks.get_mut(&index).unwrap();
        callback.state = State::Running;
        let value = callback.value.clone();
        Some((
            TimerId {
                scope: registry.scope.clone(),
                index,
            },
            value,
        ))
    }

    pub(super) fn invoke(ctx: &Ctx<'_>, value: Persistent<Value<'static>>) -> Result<(), String> {
        let value = value.restore(ctx).catch(ctx).map_err(describe)?;
        let invoke: Function = ctx
            .eval("(callback => callback.call())")
            .catch(ctx)
            .map_err(describe)?;
        invoke
            .call::<_, Value>((value,))
            .catch(ctx)
            .map_err(describe)?;
        Ok(())
    }

    pub(super) fn retire(&self, id: &TimerId, succeeded: bool) {
        let mut registry = self.0.borrow_mut();
        if succeeded {
            registry.callbacks.remove(&id.index);
        } else {
            // AOT deletes after .call(), not in a finally block.
            registry.callbacks.get_mut(&id.index).unwrap().state = State::Failed;
        }
    }

    pub(super) fn cancel(&self, id: &TimerId) -> Result<bool, String> {
        let mut registry = self.0.borrow_mut();
        if !Rc::ptr_eq(&registry.scope, &id.scope) {
            return Err("timer belongs to a different runtime".to_owned());
        }
        registry.requests.retain(|&index| index != id.index);
        registry.events.retain(|&index| index != id.index);
        Ok(registry.callbacks.remove(&id.index).is_some())
    }

    pub(super) fn retained(&self) -> usize {
        self.0.borrow().callbacks.len()
    }

    pub(super) fn release_failed(&self, limit: usize) -> usize {
        let mut registry = self.0.borrow_mut();
        let indices: Vec<_> = registry
            .callbacks
            .iter()
            .filter_map(|(&index, callback)| {
                matches!(callback.state, State::Failed).then_some(index)
            })
            .take(limit)
            .collect();
        for index in &indices {
            registry.callbacks.remove(index);
        }
        indices.len()
    }

    pub(super) fn ready(&self) -> bool {
        !self.0.borrow().events.is_empty()
    }
}

fn delay_ms(ctx: &Ctx<'_>, value: &Value<'_>) -> rquickjs::Result<u64> {
    if value.is_undefined() || value.is_null() {
        return Ok(0);
    }
    let delay = value
        .as_number()
        .filter(|delay| delay.is_finite() && delay.fract() == 0.0)
        .ok_or_else(|| {
            Exception::throw_type(ctx, "SetTimeout timeout must decode as an integer")
        })?;
    if delay < 0.0 {
        return Ok(0);
    }
    if delay > MAX_SAFE_INTEGER {
        return Err(Exception::throw_range(
            ctx,
            "timer delay exceeds the exact integer policy",
        ));
    }
    Ok(delay as u64)
}

#[cfg(test)]
mod delay_tests {
    use super::{delay_ms, Timers, MAX_TIMERS};
    use rquickjs::{Context, Runtime, Value};

    fn parse_delay(source: &str) -> Result<u64, String> {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        context.with(|ctx| {
            let value: Value = ctx.eval(source).unwrap();
            delay_ms(&ctx, &value).map_err(|error| error.to_string())
        })
    }

    #[test]
    fn host_delay_parser_edges_are_explicit() {
        assert_eq!(parse_delay("undefined").unwrap(), 0);
        assert_eq!(parse_delay("null").unwrap(), 0);
        assert_eq!(parse_delay("-1").unwrap(), 0);
        assert_eq!(parse_delay("0").unwrap(), 0);
        assert_eq!(
            parse_delay("9007199254740991").unwrap(),
            9_007_199_254_740_991
        );
        assert!(parse_delay("9007199254740992").is_err());
        assert!(parse_delay("1.5").is_err());
        assert!(parse_delay("'1'").is_err());
        assert!(parse_delay("NaN").is_err());
        assert!(parse_delay("Infinity").is_err());
    }

    #[test]
    fn timer_cancellation_is_scoped_and_idempotent() {
        let first_runtime = Runtime::new().unwrap();
        let first_context = Context::full(&first_runtime).unwrap();
        let first_timers = first_context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        first_context.with(|ctx| {
            let _: Value = ctx.eval("setTimeout(() => {}, 10)").unwrap();
        });
        let first_request = first_timers.take_requests(1).pop().unwrap();
        assert_eq!(first_timers.retained(), 1);
        assert!(first_timers.cancel(&first_request.id).unwrap());
        assert!(!first_timers.cancel(&first_request.id).unwrap());
        assert!(first_timers.take_requests(1).is_empty());
        assert!(!first_timers
            .queue_event(&first_request.id, first_request.deadline_ms)
            .unwrap());
        assert_eq!(first_timers.retained(), 0);

        let second_runtime = Runtime::new().unwrap();
        let second_context = Context::full(&second_runtime).unwrap();
        let second_timers = second_context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        assert!(second_timers.cancel(&first_request.id).is_err());
        assert_eq!(second_timers.retained(), 0);
    }

    #[test]
    fn cancellation_after_event_queueing_prevents_callback_delivery() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        context.with(|ctx| {
            let _: Value = ctx.eval("setTimeout(() => {}, 3)").unwrap();
        });
        let request = timers.take_requests(1).pop().unwrap();

        assert!(timers
            .queue_event(&request.id, request.deadline_ms)
            .unwrap());
        assert!(timers.ready());
        assert_eq!(timers.retained(), 1);
        assert!(timers.cancel(&request.id).unwrap());
        assert!(!timers.ready());
        assert_eq!(timers.retained(), 0);
        assert!(timers.next_event().is_none());
        assert!(!timers.cancel(&request.id).unwrap());
    }

    #[test]
    fn bounded_request_drain_preserves_pending_timer_order_and_deadlines() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 100).unwrap());
        context.with(|ctx| {
            let _: Value = ctx
                .eval("setTimeout(() => {}, 7); setTimeout(() => {}, 19)")
                .unwrap();
        });

        let first = timers.take_requests(1);
        assert_eq!(first.len(), 1);
        assert_eq!(first[0].channel, "SetTimeout");
        assert_eq!(first[0].id.index(), "0");
        assert_eq!(first[0].timeout_ms, 7);
        assert_eq!(first[0].deadline_ms, 107);

        let second = timers.take_requests(1);
        assert_eq!(second.len(), 1);
        assert_eq!(second[0].id.index(), "1");
        assert_eq!(second[0].timeout_ms, 19);
        assert_eq!(second[0].deadline_ms, 119);
        assert!(timers.take_requests(1).is_empty());
        assert_eq!(timers.retained(), 2);
    }

    #[test]
    fn due_events_are_drained_in_delivery_order_not_registration_order() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        context.with(|ctx| {
            let _: Value = ctx
                .eval("setTimeout(() => {}, 5); setTimeout(() => {}, 10)")
                .unwrap();
        });
        let requests = timers.take_requests(2);
        assert_eq!(requests.len(), 2);

        assert!(timers.queue_event(&requests[1].id, 10).unwrap());
        assert!(timers.queue_event(&requests[0].id, 10).unwrap());
        assert!(timers.ready());
        let (first_id, _) = timers.next_event().unwrap();
        assert_eq!(first_id.index(), requests[1].id.index());
        timers.retire(&first_id, true);
        let (second_id, _) = timers.next_event().unwrap();
        assert_eq!(second_id.index(), requests[0].id.index());
        timers.retire(&second_id, true);
        assert!(!timers.ready());
        assert_eq!(timers.retained(), 0);
    }

    #[test]
    fn early_timer_event_is_rejected_without_consuming_pending_request() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 100).unwrap());
        context.with(|ctx| {
            let _: Value = ctx.eval("setTimeout(() => {}, 8)").unwrap();
        });
        let request = timers.take_requests(1).pop().unwrap();

        assert_eq!(request.deadline_ms, 108);
        assert!(timers
            .queue_event(&request.id, 107)
            .unwrap_err()
            .contains("before its millisecond deadline"));
        assert!(timers.ready() == false);
        assert_eq!(timers.retained(), 1);
        assert!(timers.queue_event(&request.id, 108).unwrap());
        let (id, callback) = timers.next_event().unwrap();
        assert_eq!(id.index(), request.id.index());
        assert!(context.with(|ctx| Timers::invoke(&ctx, callback)).is_ok());
        timers.retire(&id, true);
        assert_eq!(timers.retained(), 0);
    }

    #[test]
    fn failed_callback_roots_are_released_only_by_bounded_cleanup() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        context.with(|ctx| {
            let _: Value = ctx
                .eval("setTimeout(() => { throw new Error('boom') }, 0)")
                .unwrap();
        });
        let request = timers.take_requests(1).pop().unwrap();
        assert!(timers.queue_event(&request.id, 0).unwrap());
        let (id, callback) = timers.next_event().unwrap();
        assert!(context.with(|ctx| Timers::invoke(&ctx, callback)).is_err());

        // Invocation failure marks the callback failed, but does not delete it in a finally path.
        timers.retire(&id, false);
        assert_eq!(timers.retained(), 1);
        assert_eq!(timers.release_failed(0), 0);
        assert_eq!(timers.retained(), 1);
        assert_eq!(timers.release_failed(1), 1);
        assert_eq!(timers.retained(), 0);
    }

    #[test]
    fn deadline_overflow_does_not_enqueue_request_and_failed_root_is_reclaimable() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, u64::MAX - 5).unwrap());

        // The delay itself is representable, but adding it near u64::MAX overflows.
        context.with(|ctx| {
            let _: Value = ctx
                .eval("globalThis.console = {error: () => {}}; setTimeout(() => {}, 9007199254740991)")
                .unwrap();
        });

        assert!(timers.take_requests(1).is_empty());
        assert_eq!(timers.retained(), 1);
        assert_eq!(timers.release_failed(1), 1);
        assert_eq!(timers.retained(), 0);
    }

    #[test]
    fn timer_capacity_rejects_excess_registration_and_next_id_does_not_reuse_a_cancelled_id() {
        let runtime = Runtime::new().unwrap();
        let context = Context::full(&runtime).unwrap();
        let timers = context.with(|ctx| Timers::install(&ctx, 0).unwrap());
        context.with(|ctx| {
            let _: Value = ctx
                .eval("globalThis.console = {error: () => {}}; for (let i = 0; i < 4097; i++) setTimeout(() => {}, 0)")
                .unwrap();
        });

        assert_eq!(timers.retained(), MAX_TIMERS);
        let requests = timers.take_requests(MAX_TIMERS + 1);
        assert_eq!(requests.len(), MAX_TIMERS);
        assert_eq!(requests.first().unwrap().id.index(), "0");
        assert_eq!(requests.last().unwrap().id.index(), "4095");
        assert!(timers.take_requests(1).is_empty());

        assert!(timers.cancel(&requests[123].id).unwrap());
        context.with(|ctx| {
            let _: Value = ctx.eval("setTimeout(() => {}, 0)").unwrap();
        });
        let replacement = timers.take_requests(1);
        assert_eq!(replacement.len(), 1);
        assert_eq!(replacement[0].id.index(), "4096");
        assert_eq!(timers.retained(), MAX_TIMERS);
    }
}
