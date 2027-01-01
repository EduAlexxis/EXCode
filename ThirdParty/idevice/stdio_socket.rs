// Added by EXCode to idevice's FFI: the output of an app launched through app_service.
// build.sh copies this into ffi/src/core_device.

use std::ffi::{CStr, c_char};
use std::ptr::null_mut;

use idevice::{IdeviceError, ReadWrite, RsdService, core_device::OpenStdioSocketClient};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::core_device::app_service::AppServiceHandle;
use crate::core_device_proxy::AdapterHandle;
use crate::rsd::RsdHandshakeHandle;
use crate::{IdeviceFfiError, ffi_err, run_sync_local};

pub struct StdioSocketHandle(Box<dyn ReadWrite>);

/// Opens a stream for an app's output. Pass the 16 bytes written to `uuid` to `app_service_launch_app`.
///
/// # Safety
/// All pointers must be valid, and `uuid` must have room for 16 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn stdio_socket_open(
    provider: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    uuid: *mut u8,
    handle: *mut *mut StdioSocketHandle,
) -> *mut IdeviceFfiError {
    if provider.is_null() || handshake.is_null() || uuid.is_null() || handle.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let res = run_sync_local(async move {
        let provider_ref = unsafe { &mut (*provider).0 };
        let handshake_ref = unsafe { &mut (*handshake).0 };
        let mut client = OpenStdioSocketClient::connect_rsd(provider_ref, handshake_ref).await?;
        let id = client.read_uuid().await?;
        Ok::<_, IdeviceError>((client.inner, id))
    });
    match res {
        Ok((stream, id)) => {
            unsafe {
                std::ptr::copy_nonoverlapping(id.as_bytes().as_ptr(), uuid, 16);
                *handle = Box::into_raw(Box::new(StdioSocketHandle(stream)));
            }
            null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// Blocks until the app writes something. A `length` of zero means the stream has ended.
///
/// # Safety
/// `handle` must come from `stdio_socket_open`, and `data` must have room for `max_length` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn stdio_socket_read(
    handle: *mut StdioSocketHandle,
    data: *mut u8,
    max_length: usize,
    length: *mut usize,
) -> *mut IdeviceFfiError {
    if handle.is_null() || data.is_null() || length.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let stream = unsafe { &mut (*handle).0 };
    let buffer = unsafe { std::slice::from_raw_parts_mut(data, max_length) };
    match run_sync_local(async { stream.read(buffer).await }) {
        Ok(count) => {
            unsafe { *length = count };
            null_mut()
        }
        Err(e) => ffi_err!(IdeviceError::from(e)),
    }
}

/// # Safety
/// `handle` must come from `stdio_socket_open` and not be used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn stdio_socket_free(handle: *mut StdioSocketHandle) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}

/// Launches an app, closing it first if it's running, with its output going to a stream from `stdio_socket_open`.
/// `OS_ACTIVITY_DT_MODE` is what Xcode sets to have `Logger` and `os_log` written there as well.
///
/// # Safety
/// All pointers must be valid, and `uuid` must hold 16 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn stdio_app_launch(
    handle: *mut AppServiceHandle,
    bundle_id: *const c_char,
    uuid: *const u8,
    pid: *mut u32,
) -> *mut IdeviceFfiError {
    if handle.is_null() || bundle_id.is_null() || uuid.is_null() || pid.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let Ok(bundle_id) = unsafe { CStr::from_ptr(bundle_id) }.to_str() else {
        return ffi_err!(IdeviceError::FfiInvalidString);
    };
    let mut bytes = [0u8; 16];
    unsafe { std::ptr::copy_nonoverlapping(uuid, bytes.as_mut_ptr(), 16) };

    let mut environment = plist::Dictionary::new();
    environment.insert("OS_ACTIVITY_DT_MODE".into(), plist::Value::String("enable".into()));

    let client = unsafe { &mut (*handle).0 };
    let res = run_sync_local(client.launch_application(
        bundle_id,
        &[],
        true,
        false,
        Some(environment),
        None,
        Some(uuid::Uuid::from_bytes(bytes)),
    ));
    match res {
        Ok(response) => {
            unsafe { *pid = response.pid };
            null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// The same, but stopped before the app’s first instruction, for a debugger to attach to.
///
/// # Safety
/// All pointers must be valid, and `uuid` must hold 16 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn stdio_app_launch_suspended(
    handle: *mut AppServiceHandle,
    bundle_id: *const c_char,
    uuid: *const u8,
    pid: *mut u32,
) -> *mut IdeviceFfiError {
    if handle.is_null() || bundle_id.is_null() || uuid.is_null() || pid.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let Ok(bundle_id) = unsafe { CStr::from_ptr(bundle_id) }.to_str() else {
        return ffi_err!(IdeviceError::FfiInvalidString);
    };
    let mut bytes = [0u8; 16];
    unsafe { std::ptr::copy_nonoverlapping(uuid, bytes.as_mut_ptr(), 16) };

    let mut environment = plist::Dictionary::new();
    environment.insert("OS_ACTIVITY_DT_MODE".into(), plist::Value::String("enable".into()));

    let client = unsafe { &mut (*handle).0 };
    let res = run_sync_local(client.launch_application(
        bundle_id,
        &[],
        true,
        true,
        Some(environment),
        None,
        Some(uuid::Uuid::from_bytes(bytes)),
    ));
    match res {
        Ok(response) => {
            unsafe { *pid = response.pid };
            null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

/// The two halves are apart so one thread can read while another writes.
pub struct ServiceSocketHandle {
    reader: tokio::io::ReadHalf<Box<dyn ReadWrite>>,
    writer: tokio::io::WriteHalf<Box<dyn ReadWrite>>,
}

/// Opens a plain stream to a developer service, such as the debug server.
///
/// # Safety
/// All pointers must be valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn service_socket_open(
    provider: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    name: *const c_char,
    handle: *mut *mut ServiceSocketHandle,
) -> *mut IdeviceFfiError {
    if provider.is_null() || handshake.is_null() || name.is_null() || handle.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let Ok(name) = unsafe { CStr::from_ptr(name) }.to_str() else {
        return ffi_err!(IdeviceError::FfiInvalidString);
    };
    let handshake_ref = unsafe { &mut (*handshake).0 };
    let Some(port) = handshake_ref.services.get(name).map(|service| service.port) else {
        return ffi_err!(IdeviceError::ServiceNotFound);
    };
    let provider_ref = unsafe { &mut (*provider).0 };
    match run_sync_local(async move { provider_ref.connect(port).await }) {
        Ok(stream) => {
            let stream: Box<dyn ReadWrite> = Box::new(stream);
            let (reader, writer) = tokio::io::split(stream);
            unsafe { *handle = Box::into_raw(Box::new(ServiceSocketHandle { reader, writer })) };
            null_mut()
        }
        Err(e) => ffi_err!(IdeviceError::from(e)),
    }
}

/// # Safety
/// `handle` must come from `service_socket_open`, and `data` must have room for `max_length` bytes.
/// Only one thread may read at a time.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn service_socket_read(
    handle: *mut ServiceSocketHandle,
    data: *mut u8,
    max_length: usize,
    length: *mut usize,
) -> *mut IdeviceFfiError {
    if handle.is_null() || data.is_null() || length.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let reader = unsafe { &mut *std::ptr::addr_of_mut!((*handle).reader) };
    let buffer = unsafe { std::slice::from_raw_parts_mut(data, max_length) };
    match run_sync_local(async { reader.read(buffer).await }) {
        Ok(count) => {
            unsafe { *length = count };
            null_mut()
        }
        Err(e) => ffi_err!(IdeviceError::from(e)),
    }
}

/// # Safety
/// `handle` must come from `service_socket_open`, and `data` must hold `length` bytes. One writer at a time.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn service_socket_write(
    handle: *mut ServiceSocketHandle,
    data: *const u8,
    length: usize,
) -> *mut IdeviceFfiError {
    if handle.is_null() || data.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let writer = unsafe { &mut *std::ptr::addr_of_mut!((*handle).writer) };
    let bytes = unsafe { std::slice::from_raw_parts(data, length) };
    match run_sync_local(async {
        writer.write_all(bytes).await?;
        writer.flush().await
    }) {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(IdeviceError::from(e)),
    }
}

/// Closes the stream. Nothing may be reading or writing.
///
/// # Safety
/// `handle` must come from `service_socket_open` and is gone afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn service_socket_free(handle: *mut ServiceSocketHandle) {
    if handle.is_null() {
        return;
    }
    let socket = unsafe { Box::from_raw(handle) };
    run_sync_local(async move { drop(socket) });
}
