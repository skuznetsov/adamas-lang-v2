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

#[cfg(conditional_update)]
#[repr(C)]
pub struct StepCounter {
    class_id: u32,
    value: i32,
    other: i32,
}

#[cfg(conditional_update)]
#[no_mangle]
pub extern "C" fn rust_step(counter: &mut StepCounter, delta: i32) -> i32 {
    counter.value = if counter.value > 0 {
        counter.value.checked_add(delta).unwrap_or_else(|| std::process::abort())
    } else {
        counter.value.wrapping_sub(delta)
    };
    counter.other
}
