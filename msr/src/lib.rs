//! One thread-affine IOSurface transfer per stream. See msr.h for the C ABI.
use std::{
    ffi::c_void,
    ptr::{self, NonNull},
};

#[repr(C)]
#[derive(Clone, Copy)]
pub enum Mode {
    Default,
    Directional,
    Enhance,
}

#[repr(C)]
pub struct Events {
    pub ready: *mut c_void,
    pub wait_value: u64,
    pub done: *mut c_void,
    pub signal_value: u64,
}

unsafe extern "C" {
    fn msr_open(stream: *mut *mut c_void) -> i32;
    fn msr_submit(
        stream: *mut c_void,
        src: *mut c_void,
        dst: *mut c_void,
        mode: Mode,
        events: *const Events,
    ) -> i32;
    fn msr_wait(stream: *mut c_void, timeout_ms: u32) -> i32;
    fn msr_close(stream: *mut c_void);
}

/// IOReturn bit pattern, including errors returned by the private framework.
#[derive(Debug, PartialEq, Eq)]
pub struct Error(pub u32);
pub const TIMEOUT: Error = Error(0xe00002d6);
pub const BUSY: Error = Error(0xe00002d5);

fn status(code: i32) -> Result<(), Error> {
    match code {
        0 => Ok(()),
        code => Err(Error(code as u32)),
    }
}

/// Drop drains the pending transfer. Signal any outstanding producer event first.
pub struct Stream(NonNull<c_void>);

impl Stream {
    pub fn open() -> Result<Self, Error> {
        let mut stream = ptr::null_mut();
        status(unsafe { msr_open(&mut stream) })?;
        Ok(Self(NonNull::new(stream).unwrap()))
    }

    /// # Safety
    /// Pass two distinct live IOSurfaceRefs and, if supplied, two live MTLSharedEvents.
    /// The library retains them. Order writes to the source before the ready signal.
    /// Do not overwrite the source or access the destination until completion.
    pub unsafe fn submit(
        &mut self,
        src: *mut c_void,
        dst: *mut c_void,
        mode: Mode,
        events: Option<&Events>,
    ) -> Result<(), Error> {
        let events = events.map_or(ptr::null(), ptr::from_ref);
        status(unsafe { msr_submit(self.0.as_ptr(), src, dst, mode, events) })
    }

    /// Pass zero to poll. A timeout does not cancel the operation.
    pub fn wait(&mut self, timeout_ms: u32) -> Result<(), Error> {
        status(unsafe { msr_wait(self.0.as_ptr(), timeout_ms) })
    }
}
impl Drop for Stream {
    fn drop(&mut self) {
        unsafe { msr_close(self.0.as_ptr()) }
    }
}
