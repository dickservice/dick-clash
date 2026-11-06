use super::{diagnostic_string, Context, Runtime};

#[test]
fn diagnostic_strings_preserve_empty_unicode_and_whitespace_without_evaluation() {
    let runtime = Runtime::new().unwrap();
    let context = Context::base(&runtime).unwrap();
    context.with(|ctx| {
        for text in ["", "  Error: 诊断 🦀\n\ttrace  \r\n", "\"quoted\"\\path"] {
            let value = rquickjs::String::from_str(ctx.clone(), text).unwrap();
            assert_eq!(diagnostic_string(&value).unwrap(), text);
        }
    });
}

#[test]
fn diagnostic_strings_stop_at_first_nul_without_evaluation() {
    let runtime = Runtime::new().unwrap();
    let context = Context::base(&runtime).unwrap();
    context.with(|ctx| {
        for (text, expected) in [
            ("message\0discarded", "message"),
            ("\0discarded", ""),
            ("  诊断\n\0\0discarded", "  诊断\n"),
            ("message\0", "message"),
        ] {
            let value = rquickjs::String::from_str(ctx.clone(), text).unwrap();
            assert_eq!(diagnostic_string(&value).unwrap(), expected);
        }
    });
}
