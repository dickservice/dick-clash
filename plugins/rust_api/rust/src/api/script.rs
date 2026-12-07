use flutter_rust_bridge::frb;

/// Runs `main(config)` from a profile override script and returns the JSON the
/// script produced. `config` is the profile as JSON; the result replaces it.
#[frb]
pub fn evaluate_script(script: String, config: String) -> Result<String, String> {
    crate::script::evaluate(&script, &config)
}

/// Creates an owner-thread script runtime and evaluates its initial source.
#[frb]
pub fn create_owned_script_runtime(
    script: String,
    config: String,
) -> Result<crate::script::ScriptRuntimeStart, String> {
    crate::script::create_owned_runtime(&script, &config)
}

/// Delivers a fired host timer to the runtime that registered it.
#[frb]
pub fn fire_owned_script_timer(
    handle: String,
    timer_index: String,
) -> Result<crate::script::ScriptRuntimeEvent, String> {
    crate::script::fire_owned_runtime_timer(&handle, &timer_index)
}

/// Disposes a runtime and releases its JS roots before returning.
#[frb]
pub fn dispose_owned_script_runtime(handle: String) -> Result<(), String> {
    crate::script::dispose_owned_runtime(&handle)
}
