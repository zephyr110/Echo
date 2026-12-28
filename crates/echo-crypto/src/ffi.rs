use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

fn to_c_string(text: String) -> *mut c_char {
    CString::new(text)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"internal nul"}"#).unwrap())
        .into_raw()
}

/// 返回值必须交给 `echo_crypto_free` 释放。
///
/// # Safety
/// `input` 必须是 NULL 或指向以 NUL 结尾的有效字符串。
#[no_mangle]
pub unsafe extern "C" fn echo_crypto_call(input: *const c_char) -> *mut c_char {
    // 跨 FFI 边界不能让 panic 展开
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() {
            return r#"{"ok":false,"error":"null input"}"#.to_string();
        }
        match unsafe { CStr::from_ptr(input) }.to_str() {
            Ok(text) => crate::dispatch(text),
            Err(_) => r#"{"ok":false,"error":"input is not utf-8"}"#.to_string(),
        }
    }))
    .unwrap_or_else(|_| r#"{"ok":false,"error":"internal panic"}"#.to_string());
    to_c_string(result)
}

/// # Safety
/// `ptr` 必须是 NULL 或由 `echo_crypto_call` 返回且尚未释放的指针。
#[no_mangle]
pub unsafe extern "C" fn echo_crypto_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)) };
    }
}
