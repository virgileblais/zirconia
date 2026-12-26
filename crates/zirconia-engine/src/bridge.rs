//! Narrow C interface shared with AppKit. All memory crossing it is explicitly
//! owned by one side. Never unwind through Swift, including on malformed input.
use crate::{
    markdown, mesh, sheet,
    vault::{Result, SearchScope, Vault},
};
use serde::Serialize;
use std::{
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    path::Path,
    ptr,
};

#[derive(Default)]
#[repr(C)]
pub struct Mesh {
    vertices: *mut mesh::Vertex,
    count: usize,
}

fn guard<T: Default>(error: *mut *mut c_char, f: impl FnOnce() -> Result<T>) -> T {
    let message = match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(value)) => return value,
        Ok(Err(e)) => e.to_string(),
        Err(_) => "Zirconia could not process this file.".into(),
    };
    if !error.is_null() {
        unsafe {
            *error = CString::new(message.replace('\0', "")).unwrap().into_raw();
        }
    }
    T::default()
}

unsafe fn string<'a>(s: *const c_char) -> Result<&'a str> {
    if s.is_null() {
        return Err("Missing string".into());
    }
    Ok(unsafe { CStr::from_ptr(s) }.to_str()?)
}

fn json(data: impl Serialize) -> Result<*mut c_char> {
    Ok(CString::new(serde_json::to_vec(&data)?)?.into_raw())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_open(
    root: *const c_char,
    db: *const c_char,
    error: *mut *mut c_char,
) -> *mut Vault {
    guard(error, || {
        let (folder, db) = unsafe { (string(root)?, string(db)?) };
        Ok(Box::into_raw(Box::new(Vault::new(
            Path::new(folder),
            Path::new(db),
        )?)))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_call(
    handle: *const Vault,
    command: *const c_char,
    input: *const c_char,
    options: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    guard(error, || {
        let (command, input, options) =
            unsafe { (string(command)?, string(input)?, string(options)?) };
        match command {
            "parse" => return json(markdown::parse(input)),
            "title" => return json(markdown::note_title(input)),
            "find" => return json(crate::find::find(input, serde_json::from_str(options)?)?),
            "sheet" => return json(sheet::run(input, serde_json::from_str(options)?)?),
            _ => (),
        }
        let vault = unsafe { handle.as_ref() }.ok_or("Open a folder first.")?;
        match command {
            "list" => json(vault.list_sorted(input, serde_json::from_str(options)?)?),
            "candidates" => json(vault.candidates(serde_json::from_str(options)?)?),
            "scan" => json(vault.scan()?),
            "progress" => json(vault.progress()),
            "refresh" => json(vault.refresh(&serde_json::from_str::<Vec<String>>(options)?)?),
            "search" | "names" => {
                json(vault.search(input, command == "names", options.parse().unwrap_or(100))?)
            }
            "contents" | "sidebar" | "quickOpen" => {
                let scope = match command {
                    "sidebar" => SearchScope::Sidebar,
                    "quickOpen" => SearchScope::QuickOpen,
                    _ => SearchScope::Contents,
                };
                json(vault.search_in(input, scope, options.parse().unwrap_or(100))?)
            }
            "resolve" => json(vault.resolve(input, options)?),
            "backlinks" => json(vault.backlinks(input)?),
            _ => Err("Unknown command".into()),
        }
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_cancel(handle: *const Vault) {
    if let Some(v) = unsafe { handle.as_ref() } {
        v.cancel();
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_close(handle: *mut Vault) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_model(path: *const c_char, error: *mut *mut c_char) -> Mesh {
    guard(error, || {
        let data = mesh::load(Path::new(unsafe { string(path)? }))?.into_boxed_slice();
        let count = data.len();
        Ok(Mesh {
            vertices: Box::into_raw(data).cast(),
            count,
        })
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn z_model_free(mesh: Mesh) {
    if !mesh.vertices.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(mesh.vertices, mesh.count)) });
    }
}
