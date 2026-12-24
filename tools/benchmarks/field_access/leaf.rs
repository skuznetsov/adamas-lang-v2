#[repr(C)]
pub struct ThreadCounter {
    class_id: u32,
    value: i32,
}

#[no_mangle]
pub extern "C" fn rust_bump(counter: &ThreadCounter, delta: i32) -> i32 {
    counter.value.wrapping_add(delta)
}

#[no_mangle]
pub extern "C" fn rust_update(counter: &mut ThreadCounter, delta: i32) -> i32 {
    counter.value = counter.value.wrapping_add(delta);
    counter.value
}
