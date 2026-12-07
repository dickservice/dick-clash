use super::runtime::{Cancellation, OwnedRuntime};
use super::timers::TimerId as RuntimeTimerId;
use std::collections::{HashMap, VecDeque};
use std::sync::{mpsc, Arc, Condvar, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};

const MAX_QUEUE: usize = 64;
const MAX_SOURCE_BYTES: usize = 1024 * 1024;
const MAX_PUMP_STEPS: usize = 1024;

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum OwnerError {
    InvalidCapacity,
    QueueFull,
    SourceTooLarge,
    PumpLimit,
    Cancelled,
    Disposed,
    WorkerStopped,
    Runtime(String),
}

type OwnerResult<T> = Result<T, OwnerError>;

#[derive(Clone, Debug)]
pub(super) struct TimerId {
    scope: Arc<()>,
    index: String,
}

impl TimerId {
    pub(super) fn index(&self) -> &str {
        &self.index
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

#[derive(Debug)]
pub(super) enum Command {
    Evaluate(String),
    EvaluateRooted(String),
    InstallTimers,
    AdvanceTimerClock(u64),
    TakeTimerRequests(usize),
    PumpJobs(usize),
    Snapshot,
    QueueTimerEvent {
        id: TimerId,
        now_ms: u64,
    },
    PumpTimerEvents(usize),
    CancelTimer(TimerId),
    RetainedTimers,
    ReleaseFailedTimers(usize),
    #[cfg(test)]
    Hold(mpsc::SyncSender<thread::ThreadId>, mpsc::Receiver<()>),
}

impl Command {
    fn validate(&self) -> OwnerResult<()> {
        match self {
            Self::Evaluate(source) | Self::EvaluateRooted(source)
                if source.len() > MAX_SOURCE_BYTES =>
            {
                Err(OwnerError::SourceTooLarge)
            }
            Self::TakeTimerRequests(limit)
            | Self::PumpTimerEvents(limit)
            | Self::PumpJobs(limit)
            | Self::ReleaseFailedTimers(limit)
                if *limit > MAX_PUMP_STEPS =>
            {
                Err(OwnerError::PumpLimit)
            }
            _ => Ok(()),
        }
    }
}

#[derive(Debug)]
pub(super) enum Reply {
    Evaluated(String),
    Done,
    TimerRequests(Vec<TimerRequest>),
    JobsExecuted(usize),
    Queued(bool),
    TimerEvents(TimerPumpResult),
    Cancelled(bool),
    Count(usize),
    #[cfg(test)]
    Held(thread::ThreadId),
}

pub(super) struct Pending {
    receiver: mpsc::Receiver<OwnerResult<Reply>>,
    shared: Arc<Shared>,
}

impl Pending {
    pub(super) fn wait(self) -> OwnerResult<Reply> {
        let result = self
            .receiver
            .recv()
            .unwrap_or(Err(OwnerError::WorkerStopped));
        let state = self.shared.state();
        match &state.terminal {
            Some(reason) => Err(reason.clone()),
            None => result,
        }
    }
}

struct Envelope {
    command: Command,
    reply: mpsc::SyncSender<OwnerResult<Reply>>,
}

struct State {
    queue: VecDeque<Envelope>,
    terminal: Option<OwnerError>,
}

struct Shared {
    state: Mutex<State>,
    wake: Condvar,
    capacity: usize,
    cancellation: Cancellation,
    scope: Arc<()>,
    #[cfg(test)]
    executions: std::sync::atomic::AtomicUsize,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|error| error.into_inner())
    }

    fn terminate(&self, reason: OwnerError) {
        let mut state = self.state();
        if state.terminal.is_none() {
            state.terminal = Some(reason);
            self.cancellation.cancel();
            let reason = state.terminal.as_ref().unwrap().clone();
            for envelope in state.queue.drain(..) {
                let _ = envelope.reply.send(Err(reason.clone()));
            }
        }
        self.wake.notify_all();
    }
}

#[derive(Clone)]
pub(super) struct OwnerHandle(Arc<Shared>);

impl OwnerHandle {
    // A full queue rejects immediately without evicting accepted work.
    pub(super) fn submit(&self, command: Command) -> OwnerResult<Pending> {
        let mut state = self.0.state();
        if let Some(reason) = &state.terminal {
            return Err(reason.clone());
        }
        command.validate()?;
        if state.queue.len() >= self.0.capacity {
            return Err(OwnerError::QueueFull);
        }
        let (reply, receiver) = mpsc::sync_channel(1);
        state.queue.push_back(Envelope { command, reply });
        self.0.wake.notify_one();
        Ok(Pending {
            receiver,
            shared: self.0.clone(),
        })
    }

    pub(super) fn cancel(&self) {
        self.0.terminate(OwnerError::Cancelled);
    }

    pub(super) fn dispose(&self) {
        self.0.terminate(OwnerError::Disposed);
    }

    pub(super) fn timer_token(&self, index: String) -> TimerId {
        Local::token(&self.0.scope, index)
    }
}

pub(super) struct RuntimeOwner {
    handle: OwnerHandle,
    worker: Option<JoinHandle<()>>,
}

impl RuntimeOwner {
    pub(super) fn new(capacity: usize) -> OwnerResult<Self> {
        if !(1..=MAX_QUEUE).contains(&capacity) {
            return Err(OwnerError::InvalidCapacity);
        }
        let (ready, receiver) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("script-owner".to_owned())
            .stack_size(4 * super::STACK_SIZE)
            .spawn(move || {
                let runtime = match OwnedRuntime::new() {
                    Ok(runtime) => runtime,
                    Err(error) => {
                        let _ = ready.send(Err(OwnerError::Runtime(error)));
                        return;
                    }
                };
                let shared = Arc::new(Shared {
                    state: Mutex::new(State {
                        queue: VecDeque::new(),
                        terminal: None,
                    }),
                    wake: Condvar::new(),
                    capacity,
                    cancellation: runtime.cancellation(),
                    scope: Arc::new(()),
                    #[cfg(test)]
                    executions: std::sync::atomic::AtomicUsize::new(0),
                });
                let mut local = Local {
                    runtime,
                    timers: HashMap::new(),
                };
                let exit = WorkerExit(shared.clone());
                if ready.send(Ok(OwnerHandle(shared.clone()))).is_ok() {
                    local.run(&shared);
                }
                drop(local);
                drop(exit);
            })
            .map_err(|_| OwnerError::WorkerStopped)?;
        match receiver.recv().unwrap_or(Err(OwnerError::WorkerStopped)) {
            Ok(handle) => Ok(Self {
                handle,
                worker: Some(worker),
            }),
            Err(error) => {
                let _ = worker.join();
                Err(error)
            }
        }
    }

    pub(super) fn handle(&self) -> OwnerHandle {
        self.handle.clone()
    }

    pub(super) fn dispose(&mut self) -> OwnerResult<()> {
        self.handle.dispose();
        self.join()
    }

    pub(super) fn join(&mut self) -> OwnerResult<()> {
        self.handle.dispose();
        if let Some(worker) = self.worker.take() {
            worker.join().map_err(|_| OwnerError::WorkerStopped)?;
        }
        Ok(())
    }
}

impl Drop for RuntimeOwner {
    fn drop(&mut self) {
        let _ = self.dispose();
    }
}

struct WorkerExit(Arc<Shared>);

impl Drop for WorkerExit {
    fn drop(&mut self) {
        self.0.terminate(OwnerError::WorkerStopped);
    }
}

struct TimerEntry {
    id: RuntimeTimerId,
    deadline_ms: u64,
    failed: bool,
}

struct Local {
    runtime: OwnedRuntime,
    timers: HashMap<String, TimerEntry>,
}

impl Local {
    fn run(&mut self, shared: &Shared) {
        loop {
            let envelope = {
                let mut state = shared.state();
                while state.queue.is_empty() && state.terminal.is_none() {
                    state = shared
                        .wake
                        .wait(state)
                        .unwrap_or_else(|error| error.into_inner());
                }
                if state.terminal.is_some() {
                    break;
                }
                // Dequeue claims the sole active command before terminal shutdown.
                let envelope = state.queue.pop_front().unwrap();
                #[cfg(test)]
                {
                    shared
                        .executions
                        .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                    shared.wake.notify_all();
                }
                envelope
            };
            let installing = matches!(&envelope.command, Command::InstallTimers);
            let result = self.execute(envelope.command, &shared.scope);
            if installing {
                if let Err(error) = &result {
                    shared.terminate(OwnerError::Runtime(error.clone()));
                }
            }
            let state = shared.state();
            let result = match &state.terminal {
                Some(reason) => Err(reason.clone()),
                None => result.map_err(OwnerError::Runtime),
            };
            let _ = envelope.reply.send(result);
        }
    }

    fn token(scope: &Arc<()>, index: String) -> TimerId {
        TimerId {
            scope: scope.clone(),
            index,
        }
    }

    fn check_scope(scope: &Arc<()>, id: &TimerId) -> Result<(), String> {
        if Arc::ptr_eq(scope, &id.scope) {
            Ok(())
        } else {
            Err("timer belongs to a different owner".to_owned())
        }
    }

    fn execute(&mut self, command: Command, scope: &Arc<()>) -> Result<Reply, String> {
        match command {
            #[cfg(test)]
            Command::Hold(entered, resume) => {
                let id = thread::current().id();
                entered.send(id).map_err(|error| error.to_string())?;
                resume.recv().map_err(|error| error.to_string())?;
                Ok(Reply::Held(id))
            }
            Command::Evaluate(source) => self.runtime.evaluate(&source).map(Reply::Evaluated),
            Command::EvaluateRooted(source) => {
                self.runtime.evaluate_rooted(&source).map(Reply::Evaluated)
            }
            Command::InstallTimers => self.runtime.install_timers().map(|()| Reply::Done),
            Command::AdvanceTimerClock(now_ms) => self
                .runtime
                .advance_timer_clock(now_ms)
                .map(|()| Reply::Done),
            Command::TakeTimerRequests(limit) => {
                let requests = self.runtime.take_timer_requests(limit)?;
                let mut output = Vec::new();
                for request in requests {
                    let index = request.id.index();
                    self.timers.insert(
                        index.clone(),
                        TimerEntry {
                            id: request.id,
                            deadline_ms: request.deadline_ms,
                            failed: false,
                        },
                    );
                    output.push(TimerRequest {
                        channel: request.channel,
                        id: Self::token(scope, index),
                        timeout_ms: request.timeout_ms,
                        deadline_ms: request.deadline_ms,
                    });
                }
                Ok(Reply::TimerRequests(output))
            }
            Command::PumpJobs(limit) => self.runtime.pump_jobs(limit).map(Reply::JobsExecuted),
            Command::Snapshot => self.runtime.snapshot().map(Reply::Evaluated),
            Command::QueueTimerEvent { id, now_ms } => {
                Self::check_scope(scope, &id)?;
                let queued = match self.timers.get(&id.index) {
                    Some(entry) => self.runtime.queue_timer_event(&entry.id, now_ms)?,
                    None => false,
                };
                Ok(Reply::Queued(queued))
            }
            Command::PumpTimerEvents(limit) => {
                let report = self.runtime.pump_timer_events(limit)?;
                let mut callbacks = Vec::new();
                for callback in report.callbacks {
                    let index = callback.id.index();
                    if callback.result.is_ok() {
                        self.timers.remove(&index);
                    } else if let Some(entry) = self.timers.get_mut(&index) {
                        entry.failed = true;
                    }
                    callbacks.push(TimerResult {
                        id: Self::token(scope, index),
                        result: callback.result,
                    });
                }
                Ok(Reply::TimerEvents(TimerPumpResult {
                    callbacks,
                    ready_remaining: report.ready_remaining,
                }))
            }
            Command::CancelTimer(id) => {
                Self::check_scope(scope, &id)?;
                let cancelled = match self.timers.get(&id.index) {
                    Some(entry) => self.runtime.cancel_timer(&entry.id)?,
                    None => false,
                };
                self.timers.remove(&id.index);
                Ok(Reply::Cancelled(cancelled))
            }
            Command::RetainedTimers => self.runtime.retained_timers().map(Reply::Count),
            Command::ReleaseFailedTimers(limit) => {
                // Release delivered failures first so no stale local IDs accumulate.
                let mut failed: Vec<_> = self
                    .timers
                    .iter()
                    .filter(|(_, entry)| entry.failed)
                    .map(|(index, _)| index.clone())
                    .collect();
                failed.sort_unstable_by_key(|index| index.parse::<u64>().unwrap());
                let mut released = 0;
                for index in failed.into_iter().take(limit) {
                    let entry = &self.timers[&index];
                    if self.runtime.cancel_timer(&entry.id)? {
                        released += 1;
                    }
                    self.timers.remove(&index);
                }
                released += self.runtime.release_failed_timers(limit - released)?;
                Ok(Reply::Count(released))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value as Json};
    use std::sync::atomic::Ordering;
    use std::sync::Barrier;
    use std::time::Duration;

    fn request(handle: &OwnerHandle, command: Command) -> Reply {
        handle.submit(command).unwrap().wait().unwrap()
    }

    fn scalar(handle: &OwnerHandle, source: &str) -> Json {
        match request(handle, Command::Evaluate(source.to_owned())) {
            Reply::Evaluated(output) => serde_json::from_str::<Json>(&output).unwrap()[2].clone(),
            other => panic!("unexpected reply: {other:?}"),
        }
    }

    fn requests(handle: &OwnerHandle, limit: usize) -> Vec<TimerRequest> {
        match request(handle, Command::TakeTimerRequests(limit)) {
            Reply::TimerRequests(requests) => requests,
            other => panic!("unexpected reply: {other:?}"),
        }
    }

    fn pump(handle: &OwnerHandle, limit: usize) -> TimerPumpResult {
        match request(handle, Command::PumpTimerEvents(limit)) {
            Reply::TimerEvents(report) => report,
            other => panic!("unexpected reply: {other:?}"),
        }
    }

    fn count(handle: &OwnerHandle, command: Command) -> usize {
        match request(handle, command) {
            Reply::Count(count) => count,
            other => panic!("unexpected reply: {other:?}"),
        }
    }

    struct Hold {
        pending: Option<Pending>,
        resume: Option<mpsc::Sender<()>>,
        thread: thread::ThreadId,
    }

    impl Hold {
        fn enter(handle: &OwnerHandle) -> Self {
            let (entered, receiver) = mpsc::sync_channel(1);
            let (resume, wait) = mpsc::channel();
            let pending = handle.submit(Command::Hold(entered, wait)).unwrap();
            let thread = receiver.recv_timeout(Duration::from_secs(3)).unwrap();
            Self {
                pending: Some(pending),
                resume: Some(resume),
                thread,
            }
        }

        fn release(mut self) -> OwnerResult<Reply> {
            self.resume.take().unwrap().send(()).unwrap();
            self.pending.take().unwrap().wait()
        }
    }

    impl Drop for Hold {
        fn drop(&mut self) {
            if let Some(resume) = self.resume.take() {
                let _ = resume.send(());
            }
        }
    }

    fn await_active_command(handle: &OwnerHandle, target: usize) {
        if std::env::var_os("SCRIPT_OWNER_HANDSHAKE").is_some() {
            let mut line = String::new();
            std::io::stdin().read_line(&mut line).unwrap();
            assert_eq!(line, "owner-running-confirmed\n");
        } else {
            let state = handle.0.state();
            let (_state, timeout) = handle
                .0
                .wake
                .wait_timeout_while(state, Duration::from_secs(3), |_| {
                    handle.0.executions.load(Ordering::SeqCst) < target
                })
                .unwrap();
            assert!(!timeout.timed_out());
        }
    }

    #[test]
    fn external_commands_replies_tokens_and_handles_are_send_without_js_objects() {
        fn send<T: Send>() {}
        fn shared<T: Send + Sync>() {}
        send::<Command>();
        send::<Reply>();
        send::<Pending>();
        send::<RuntimeOwner>();
        shared::<OwnerHandle>();
        shared::<TimerId>();
    }

    #[test]
    fn bounded_admission_is_fifo_nonblocking_and_never_evicts_accepted_work() {
        let mut owner = RuntimeOwner::new(2).unwrap();
        let handle = owner.handle();
        scalar(&handle, "let order = ''; 0");
        let hold = Hold::enter(&handle);
        let first = handle
            .submit(Command::Evaluate("order += 'a'".into()))
            .unwrap();
        let second = handle
            .submit(Command::Evaluate("order += 'b'".into()))
            .unwrap();
        assert!(matches!(
            handle.submit(Command::Evaluate("order += 'lost'".into())),
            Err(OwnerError::QueueFull)
        ));
        assert_eq!(handle.0.state().queue.len(), 2);
        assert!(matches!(hold.release().unwrap(), Reply::Held(_)));
        assert!(matches!(first.wait().unwrap(), Reply::Evaluated(_)));
        assert!(matches!(second.wait().unwrap(), Reply::Evaluated(_)));
        assert_eq!(scalar(&handle, "order"), json!(["string", "ab"]));
        owner.dispose().unwrap();
        assert!(owner.worker.is_none());
    }

    #[test]
    fn invalid_capacity_source_bytes_and_pump_limits_fail_before_admission() {
        assert!(matches!(
            RuntimeOwner::new(0),
            Err(OwnerError::InvalidCapacity)
        ));
        assert!(matches!(
            RuntimeOwner::new(MAX_QUEUE + 1),
            Err(OwnerError::InvalidCapacity)
        ));
        let mut owner = RuntimeOwner::new(1).unwrap();
        let handle = owner.handle();
        let hold = Hold::enter(&handle);
        for source in [
            " ".repeat(MAX_SOURCE_BYTES + 1),
            "é".repeat(MAX_SOURCE_BYTES / 2 + 1),
        ] {
            assert!(matches!(
                handle.submit(Command::Evaluate(source)),
                Err(OwnerError::SourceTooLarge)
            ));
        }
        for command in [
            Command::TakeTimerRequests(1025),
            Command::PumpTimerEvents(1025),
            Command::ReleaseFailedTimers(1025),
        ] {
            assert!(matches!(handle.submit(command), Err(OwnerError::PumpLimit)));
        }
        assert!(handle.0.state().queue.is_empty());
        hold.release().unwrap();
        request(&handle, Command::InstallTimers);
        assert!(requests(&handle, MAX_PUMP_STEPS).is_empty());
        assert_eq!(count(&handle, Command::ReleaseFailedTimers(0)), 0);
        assert_eq!(
            scalar(&handle, &(" ".repeat(MAX_SOURCE_BYTES - 1) + "7")),
            json!(["int", 7])
        );
        owner.join().unwrap();
    }

    #[test]
    fn rejected_oversized_rooted_source_preserves_the_previous_root() {
        let mut owner = RuntimeOwner::new(1).unwrap();
        let handle = owner.handle();
        let initial = match request(&handle, Command::EvaluateRooted("41".into())) {
            Reply::Evaluated(output) => output,
            other => panic!("unexpected reply: {other:?}"),
        };
        let hold = Hold::enter(&handle);
        // Both ASCII and multibyte input must be rejected before execution can
        // clear the retained result, even while the worker is occupied.
        for source in [
            " ".repeat(MAX_SOURCE_BYTES + 1),
            "é".repeat(MAX_SOURCE_BYTES / 2 + 1),
        ] {
            assert!(matches!(
                handle.submit(Command::EvaluateRooted(source)),
                Err(OwnerError::SourceTooLarge)
            ));
        }
        assert!(handle.0.state().queue.is_empty());
        hold.release().unwrap();
        match request(&handle, Command::Snapshot) {
            Reply::Evaluated(output) => assert_eq!(output, initial),
            other => panic!("unexpected reply: {other:?}"),
        }
        // Exactly the byte limit remains admissible, including UTF-8 comments.
        let source = format!("/*{}*/42", "é".repeat((MAX_SOURCE_BYTES - 6) / 2));
        assert_eq!(source.len(), MAX_SOURCE_BYTES);
        match request(&handle, Command::EvaluateRooted(source)) {
            Reply::Evaluated(output) => {
                assert_eq!(
                    serde_json::from_str::<Json>(&output).unwrap()[2],
                    json!(["int", 42])
                );
                match request(&handle, Command::Snapshot) {
                    Reply::Evaluated(snapshot) => assert_eq!(snapshot, output),
                    other => panic!("unexpected reply: {other:?}"),
                }
            }
            other => panic!("unexpected reply: {other:?}"),
        }
        owner.dispose().unwrap();
    }

    #[test]
    fn concurrent_callers_serialize_real_evaluations_on_one_owner_thread() {
        let mut owner = RuntimeOwner::new(MAX_QUEUE).unwrap();
        let handle = owner.handle();
        let before = Hold::enter(&handle);
        assert_ne!(before.thread, thread::current().id());
        let worker_thread = before.thread;
        before.release().unwrap();
        scalar(&handle, "let total = 0; 0");
        let barrier = Arc::new(Barrier::new(8));
        let callers: Vec<_> = (0..8)
            .map(|_| {
                let handle = handle.clone();
                let barrier = barrier.clone();
                thread::spawn(move || {
                    barrier.wait();
                    (0..12)
                        .map(|_| scalar(&handle, "++total")[1].as_i64().unwrap())
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        let mut values: Vec<_> = callers
            .into_iter()
            .flat_map(|caller| caller.join().unwrap())
            .collect();
        values.sort_unstable();
        assert_eq!(values, (1..=96).collect::<Vec<_>>());
        assert_eq!(scalar(&handle, "total"), json!(["int", 96]));
        let after = Hold::enter(&handle);
        assert_eq!(after.thread, worker_thread);
        match after.release().unwrap() {
            Reply::Held(id) => assert_eq!(id, worker_thread),
            other => panic!("unexpected reply: {other:?}"),
        }
        owner.join().unwrap();
    }

    #[test]
    fn timers_require_explicit_requests_delivery_and_bounded_event_pumps() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        assert_eq!(
            scalar(&handle, "typeof setTimeout"),
            json!(["string", "undefined"])
        );
        request(&handle, Command::InstallTimers);
        request(&handle, Command::AdvanceTimerClock(100));
        scalar(
            &handle,
            "let order = ''; (() => { let n = 4; setTimeout(() => {
                order += ++n; setTimeout(() => order += 'n', 0);
            }, 25); })(); 0",
        );
        let timer = requests(&handle, 1).pop().unwrap();
        assert_eq!(
            (
                timer.channel,
                timer.id.index(),
                timer.timeout_ms,
                timer.deadline_ms
            ),
            ("SetTimeout", "0", 25, 125)
        );
        assert_eq!(scalar(&handle, "order"), json!(["string", ""]));
        assert!(pump(&handle, 1).callbacks.is_empty());
        assert!(matches!(
            handle.submit(Command::QueueTimerEvent {
                id: timer.id.clone(), now_ms: 124,
            }).unwrap().wait(),
            Err(OwnerError::Runtime(error)) if error.contains("before")
        ));
        for expected in [true, false] {
            match request(
                &handle,
                Command::QueueTimerEvent {
                    id: timer.id.clone(),
                    now_ms: 125,
                },
            ) {
                Reply::Queued(queued) => assert_eq!(queued, expected),
                other => panic!("unexpected reply: {other:?}"),
            }
        }
        assert!(pump(&handle, 0).ready_remaining);
        assert_eq!(scalar(&handle, "order"), json!(["string", ""]));
        let report = pump(&handle, 1);
        assert_eq!(report.callbacks[0].id.index(), "0");
        assert!(report.callbacks[0].result.is_ok());
        assert!(!report.ready_remaining);
        assert_eq!(scalar(&handle, "order"), json!(["string", "5"]));
        assert!(pump(&handle, 1).callbacks.is_empty());
        let nested = requests(&handle, 1).pop().unwrap();
        assert_eq!(
            (nested.id.index(), nested.timeout_ms, nested.deadline_ms),
            ("1", 0, 125)
        );
        request(
            &handle,
            Command::QueueTimerEvent {
                id: nested.id,
                now_ms: 125,
            },
        );
        assert_eq!(pump(&handle, 1).callbacks.len(), 1);
        assert_eq!(scalar(&handle, "order"), json!(["string", "5n"]));
        assert_eq!(count(&handle, Command::RetainedTimers), 0);
        assert_eq!(
            scalar(
                &handle,
                "[typeof clearTimeout, typeof fetch, typeof XMLHttpRequest].join(',')"
            ),
            json!(["string", "undefined,undefined,undefined"])
        );
        owner.dispose().unwrap();
    }

    #[test]
    fn multiple_timer_events_use_host_fifo_order_and_bounded_request_and_event_batches() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        request(&handle, Command::InstallTimers);
        scalar(
            &handle,
            "let order = ''; for (const ch of ['a', 'b', 'c']) {
                setTimeout(() => order += ch, 10);
            } 0",
        );
        assert!(requests(&handle, 0).is_empty());
        let mut timers = requests(&handle, 1);
        assert_eq!(timers.len(), 1);
        timers.extend(requests(&handle, 2));
        assert_eq!(timers.len(), 3);
        assert!(requests(&handle, 1).is_empty());
        for index in [2, 0, 1] {
            request(
                &handle,
                Command::QueueTimerEvent {
                    id: timers[index].id.clone(),
                    now_ms: 10,
                },
            );
        }
        assert!(pump(&handle, 0).ready_remaining);
        let first = pump(&handle, 1);
        assert_eq!(first.callbacks.len(), 1);
        assert_eq!(first.callbacks[0].id.index(), timers[2].id.index());
        assert!(first.ready_remaining);
        assert_eq!(scalar(&handle, "order"), json!(["string", "c"]));
        let rest = pump(&handle, 2);
        assert_eq!(rest.callbacks.len(), 2);
        assert!(!rest.ready_remaining);
        assert_eq!(scalar(&handle, "order"), json!(["string", "cab"]));
        assert_eq!(count(&handle, Command::RetainedTimers), 0);
        assert!(matches!(
            request(
                &handle,
                Command::QueueTimerEvent {
                    id: timers.remove(0).id,
                    now_ms: 10
                }
            ),
            Reply::Queued(false)
        ));
        owner.dispose().unwrap();
    }

    #[test]
    fn independent_owners_reject_foreign_tokens_even_when_numeric_ids_match() {
        let mut left = RuntimeOwner::new(8).unwrap();
        let mut right = RuntimeOwner::new(8).unwrap();
        let a = left.handle();
        let b = right.handle();
        request(&a, Command::InstallTimers);
        request(&b, Command::InstallTimers);
        scalar(&a, "let value = 0; setTimeout(() => value++, 0); 0");
        scalar(&b, "let value = 100; setTimeout(() => value++, 0); 0");
        let x = requests(&a, 1).pop().unwrap().id;
        let y = requests(&b, 1).pop().unwrap().id;
        assert_eq!(x.index(), y.index());
        for command in [
            Command::QueueTimerEvent {
                id: x.clone(),
                now_ms: 0,
            },
            Command::CancelTimer(x.clone()),
        ] {
            assert!(matches!(
                b.submit(command).unwrap().wait(),
                Err(OwnerError::Runtime(error)) if error.contains("different owner")
            ));
        }
        request(
            &a,
            Command::QueueTimerEvent {
                id: x.clone(),
                now_ms: 0,
            },
        );
        assert!(matches!(
            request(&a, Command::CancelTimer(x.clone())),
            Reply::Cancelled(true)
        ));
        assert!(matches!(
            request(&a, Command::CancelTimer(x.clone())),
            Reply::Cancelled(false)
        ));
        assert!(pump(&a, 1).callbacks.is_empty());
        left.dispose().unwrap();
        assert_eq!(scalar(&b, "value"), json!(["int", 100]));
        request(&b, Command::QueueTimerEvent { id: y, now_ms: 0 });
        pump(&b, 1);
        assert_eq!(scalar(&b, "value"), json!(["int", 101]));
        let mut replacement = RuntimeOwner::new(8).unwrap();
        assert!(matches!(
            replacement.handle().submit(Command::CancelTimer(x)).unwrap().wait(),
            Err(OwnerError::Runtime(error)) if error.contains("different owner")
        ));
        right.join().unwrap();
        replacement.join().unwrap();
    }

    #[test]
    fn failed_timer_retention_and_release_are_bounded_and_never_retry_throws() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        request(&handle, Command::InstallTimers);
        scalar(
            &handle,
            "let touched = 0;
            for (let i=0; i<12; i++) setTimeout(() => {
                touched++; throw new Error('owner timer');
            }, 0);
            setTimeout(() => touched += 100, -1); 0",
        );
        let timers = requests(&handle, 13);
        for timer in &timers {
            request(
                &handle,
                Command::QueueTimerEvent {
                    id: timer.id.clone(),
                    now_ms: 0,
                },
            );
        }
        for _ in 0..12 {
            let report = pump(&handle, MAX_PUMP_STEPS);
            assert_eq!(report.callbacks.len(), 1);
            assert!(report.callbacks[0]
                .result
                .as_ref()
                .unwrap_err()
                .contains("owner timer"));
        }
        let negative_delay = pump(&handle, 1);
        assert_eq!(negative_delay.callbacks.len(), 1);
        assert!(negative_delay.callbacks[0].result.is_ok());
        assert!(pump(&handle, 1).callbacks.is_empty());
        assert_eq!(scalar(&handle, "touched"), json!(["int", 112]));
        assert_eq!(count(&handle, Command::RetainedTimers), 12);
        assert_eq!(count(&handle, Command::ReleaseFailedTimers(0)), 0);
        assert_eq!(count(&handle, Command::ReleaseFailedTimers(1)), 1);
        assert_eq!(count(&handle, Command::RetainedTimers), 11);
        assert!(matches!(
            request(&handle, Command::CancelTimer(timers[0].id.clone())),
            Reply::Cancelled(false)
        ));
        assert!(matches!(
            request(&handle, Command::CancelTimer(timers[1].id.clone())),
            Reply::Cancelled(true)
        ));
        assert_eq!(count(&handle, Command::ReleaseFailedTimers(1024)), 10);
        assert_eq!(count(&handle, Command::RetainedTimers), 0);
        scalar(&handle, "setTimeout(() => touched++, 0); 0");
        assert_eq!(requests(&handle, 1)[0].id.index(), "13");
        owner.dispose().unwrap();
    }

    #[test]
    fn disposal_fails_all_queued_commands_without_executing_stale_js_or_timers() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        request(&handle, Command::InstallTimers);
        scalar(
            &handle,
            "let touched = 0; setTimeout(() => touched++, 0); 0",
        );
        let timer = requests(&handle, 1).pop().unwrap().id;
        request(
            &handle,
            Command::QueueTimerEvent {
                id: timer.clone(),
                now_ms: 0,
            },
        );
        let hold = Hold::enter(&handle);
        let executions = handle.0.executions.load(Ordering::SeqCst);
        let queued: Vec<_> = [
            Command::Evaluate("touched += 1000".into()),
            Command::PumpTimerEvents(1),
            Command::TakeTimerRequests(1),
            Command::CancelTimer(timer.clone()),
            Command::AdvanceTimerClock(10),
        ]
        .into_iter()
        .map(|command| handle.submit(command).unwrap())
        .collect();
        handle.dispose();
        handle.dispose();
        handle.cancel();
        assert!(handle.0.state().queue.is_empty());
        for pending in queued {
            assert!(matches!(pending.wait(), Err(OwnerError::Disposed)));
        }
        assert!(matches!(
            handle.submit(Command::QueueTimerEvent {
                id: timer,
                now_ms: 20
            }),
            Err(OwnerError::Disposed)
        ));
        assert!(matches!(hold.release(), Err(OwnerError::Disposed)));
        owner.join().unwrap();
        owner.dispose().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), executions);
        assert!(owner.worker.is_none());
    }

    #[test]
    fn cancellation_is_terminal_out_of_band_and_cannot_be_blocked_by_full_queue() {
        let mut owner = RuntimeOwner::new(1).unwrap();
        let handle = owner.handle();
        let hold = Hold::enter(&handle);
        let executions = handle.0.executions.load(Ordering::SeqCst);
        let stale = handle
            .submit(Command::Evaluate("while (true) {}".into()))
            .unwrap();
        assert!(matches!(
            handle.submit(Command::RetainedTimers),
            Err(OwnerError::QueueFull)
        ));
        handle.cancel();
        handle.cancel();
        handle.dispose();
        assert!(matches!(stale.wait(), Err(OwnerError::Cancelled)));
        assert!(matches!(hold.release(), Err(OwnerError::Cancelled)));
        assert!(matches!(
            handle.submit(Command::Evaluate("1".into())),
            Err(OwnerError::Cancelled)
        ));
        owner.join().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), executions);
    }

    #[test]
    fn cancellation_interrupts_running_real_js_and_discards_queued_work() {
        let mut owner = RuntimeOwner::new(2).unwrap();
        let handle = owner.handle();
        let running = handle
            .submit(Command::Evaluate(
                "console.log('SCRIPT_OWNER_CANCEL_READY'); while (true) {}".into(),
            ))
            .unwrap();
        let stale = handle
            .submit(Command::Evaluate(
                "throw new Error('stale evaluation')".into(),
            ))
            .unwrap();
        await_active_command(&handle, 1);
        handle.cancel();
        assert!(matches!(stale.wait(), Err(OwnerError::Cancelled)));
        assert!(matches!(running.wait(), Err(OwnerError::Cancelled)));
        owner.join().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn disposal_interrupts_running_real_timer_and_discards_queued_work() {
        let mut owner = RuntimeOwner::new(2).unwrap();
        let handle = owner.handle();
        request(&handle, Command::InstallTimers);
        scalar(
            &handle,
            "setTimeout(() => {
                console.log('SCRIPT_OWNER_DISPOSE_READY'); while (true) {}
            }, 0); 0",
        );
        let id = requests(&handle, 1).pop().unwrap().id;
        request(&handle, Command::QueueTimerEvent { id, now_ms: 0 });
        let running = handle.submit(Command::PumpTimerEvents(1)).unwrap();
        let stale = handle
            .submit(Command::Evaluate(
                "throw new Error('stale timer result')".into(),
            ))
            .unwrap();
        await_active_command(&handle, 5);
        owner.dispose().unwrap();
        assert!(matches!(stale.wait(), Err(OwnerError::Disposed)));
        assert!(matches!(running.wait(), Err(OwnerError::Disposed)));
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), 5);
    }

    #[test]
    fn concurrent_admission_racing_disposal_never_executes_queued_commands() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        let hold = Hold::enter(&handle);
        let stale = handle
            .submit(Command::Evaluate("throw new Error('stale race')".into()))
            .unwrap();
        let barrier = Arc::new(Barrier::new(17));
        let callers: Vec<_> = (0..16)
            .map(|_| {
                let handle = handle.clone();
                let barrier = barrier.clone();
                thread::spawn(move || {
                    barrier.wait();
                    let command = Command::Evaluate("throw new Error('stale caller')".into());
                    match handle.submit(command) {
                        Ok(pending) => assert!(matches!(pending.wait(), Err(OwnerError::Disposed))),
                        Err(error) => {
                            assert!(matches!(
                                error,
                                OwnerError::Disposed | OwnerError::QueueFull
                            ))
                        }
                    }
                })
            })
            .collect();
        barrier.wait();
        handle.dispose();
        for caller in callers {
            caller.join().unwrap();
        }
        assert!(matches!(stale.wait(), Err(OwnerError::Disposed)));
        assert!(matches!(hold.release(), Err(OwnerError::Disposed)));
        owner.join().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn terminal_state_suppresses_even_previously_completed_but_unobserved_replies() {
        for cancelled in [false, true] {
            let mut owner = RuntimeOwner::new(2).unwrap();
            let handle = owner.handle();
            let complete = handle.submit(Command::Evaluate("42".into())).unwrap();
            let hold = Hold::enter(&handle);
            if cancelled {
                handle.cancel();
            } else {
                handle.dispose();
            }
            let expected = if cancelled {
                OwnerError::Cancelled
            } else {
                OwnerError::Disposed
            };
            assert_eq!(complete.wait().unwrap_err(), expected);
            assert_eq!(hold.release().unwrap_err(), expected);
            owner.join().unwrap();
        }
    }

    #[test]
    fn ordinary_runtime_errors_do_not_poison_the_queue_or_leak_promise_semantics() {
        let mut owner = RuntimeOwner::new(8).unwrap();
        let handle = owner.handle();
        for command in [
            Command::TakeTimerRequests(1),
            Command::PumpTimerEvents(1),
            Command::AdvanceTimerClock(1),
            Command::RetainedTimers,
            Command::ReleaseFailedTimers(1),
        ] {
            assert!(matches!(
                handle.submit(command).unwrap().wait(),
                Err(OwnerError::Runtime(error)) if error.contains("not installed")
            ));
        }
        for source in ["throw new Error('owner evaluation')", "let broken = ;"] {
            assert!(matches!(
                handle
                    .submit(Command::Evaluate(source.into()))
                    .unwrap()
                    .wait(),
                Err(OwnerError::Runtime(_))
            ));
            assert_eq!(scalar(&handle, "1 + 2"), json!(["int", 3]));
        }
        request(&handle, Command::InstallTimers);
        request(&handle, Command::InstallTimers);
        assert_eq!(
            scalar(
                &handle,
                "let queued = 0; Promise.resolve().then(() => { queued++; }); Promise.resolve(7)",
            ),
            json!(["null"])
        );
        scalar(
            &handle,
            "setTimeout(() => {
                queued += 10; Promise.resolve().then(() => queued += 100);
            }, 0); 0",
        );
        let id = requests(&handle, 1).pop().unwrap().id;
        request(&handle, Command::QueueTimerEvent { id, now_ms: 0 });
        pump(&handle, 1);
        assert_eq!(scalar(&handle, "queued"), json!(["int", 10]));
        request(&handle, Command::AdvanceTimerClock(10));
        assert!(matches!(
            handle.submit(Command::AdvanceTimerClock(9)).unwrap().wait(),
            Err(OwnerError::Runtime(error)) if error.contains("backwards")
        ));
        owner.join().unwrap();
    }

    #[test]
    fn partial_timer_install_failure_terminates_owner_and_prevents_reentry() {
        let mut owner = RuntimeOwner::new(4).unwrap();
        let handle = owner.handle();
        scalar(
            &handle,
            "Object.defineProperty(globalThis, 'setTimeout', {set(value) {
                value(() => {}, 0); throw new Error('owner installation');
            }}); 0",
        );
        let hold = Hold::enter(&handle);
        let failed = handle.submit(Command::InstallTimers).unwrap();
        let stale = handle
            .submit(Command::Evaluate("throw new Error('stale install')".into()))
            .unwrap();
        match hold.release() {
            Ok(Reply::Held(_)) => {}
            Err(OwnerError::Runtime(error)) => assert!(error.contains("owner installation")),
            other => panic!("unexpected reply: {other:?}"),
        }
        for pending in [failed, stale] {
            assert!(matches!(
                pending.wait(), Err(OwnerError::Runtime(error)) if error.contains("owner installation")
            ));
        }
        assert!(matches!(
            handle.submit(Command::Evaluate("1".into())),
            Err(OwnerError::Runtime(error)) if error.contains("owner installation")
        ));
        owner.join().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), 3);
    }

    #[test]
    fn implicit_owner_drop_waits_for_active_exit_and_rejects_pending_stale_work() {
        let owner = RuntimeOwner::new(4).unwrap();
        let handle = owner.handle();
        request(&handle, Command::InstallTimers);
        scalar(
            &handle,
            "setTimeout(() => {}, 0); setTimeout(() => {}, -1); 0",
        );
        let id = requests(&handle, 1).pop().unwrap().id;
        request(&handle, Command::QueueTimerEvent { id, now_ms: 0 });
        let hold = Hold::enter(&handle);
        let executions = handle.0.executions.load(Ordering::SeqCst);
        let stale = handle.submit(Command::PumpTimerEvents(1)).unwrap();
        let (joined, receiver) = mpsc::sync_channel(1);
        let disposer = thread::spawn(move || {
            drop(owner);
            joined.send(()).unwrap();
        });
        let state = handle.0.state();
        let (state, timeout) = handle
            .0
            .wake
            .wait_timeout_while(state, Duration::from_secs(3), |state| {
                state.terminal.is_none()
            })
            .unwrap();
        assert!(!timeout.timed_out());
        drop(state);
        assert!(matches!(
            receiver.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        assert!(matches!(stale.wait(), Err(OwnerError::Disposed)));
        assert!(matches!(hold.release(), Err(OwnerError::Disposed)));
        receiver.recv_timeout(Duration::from_secs(3)).unwrap();
        disposer.join().unwrap();
        assert_eq!(handle.0.executions.load(Ordering::SeqCst), executions);
    }

    #[test]
    fn dropped_reply_does_not_cancel_accepted_work_but_owner_drop_joins_terminally() {
        for _ in 0..8 {
            let mut owner = RuntimeOwner::new(4).unwrap();
            let handle = owner.handle();
            scalar(&handle, "let total = 0; 0");
            let hold = Hold::enter(&handle);
            let ignored = handle.submit(Command::Evaluate("++total".into())).unwrap();
            drop(ignored);
            hold.release().unwrap();
            assert_eq!(scalar(&handle, "total"), json!(["int", 1]));
            request(&handle, Command::InstallTimers);
            scalar(
                &handle,
                "setTimeout(() => {}, 0); setTimeout(() => {}, -1); 0",
            );
            let timer = requests(&handle, 1).pop().unwrap().id;
            request(
                &handle,
                Command::QueueTimerEvent {
                    id: timer,
                    now_ms: 0,
                },
            );
            owner.dispose().unwrap();
            owner.join().unwrap();
            assert!(owner.worker.is_none());
            drop(owner);
            assert!(matches!(
                handle.submit(Command::Evaluate("1".into())),
                Err(OwnerError::Disposed)
            ));
        }
        let owner = RuntimeOwner::new(1).unwrap();
        let handle = owner.handle();
        drop(owner);
        assert!(matches!(
            handle.submit(Command::Evaluate("1".into())),
            Err(OwnerError::Disposed)
        ));
    }
}
