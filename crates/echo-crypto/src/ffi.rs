//! C ABI: `echo_crypto_call(json) -> json`; caller frees with `echo_crypto_free`.
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

#[no_mangle]
pub extern "C" fn echo_crypto_call(_input: *const c_char) -> *mut c_char {
    let s = CString::new(r#"{"ok":false,"error":"not implemented"}"#).unwrap();
    s.into_raw()
}

#[no_mangle]
pub extern "C" fn echo_crypto_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[allow(dead_code)]
fn _unused(_: &CStr) {}
