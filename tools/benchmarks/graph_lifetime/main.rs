struct Payload {
    value: i32,
}

impl Payload {
    fn bump(&self, delta: i32) -> i32 {
        self.value.wrapping_add(delta)
    }
}

struct Holder<'a> {
    payload: &'a Payload,
}

impl<'a> Holder<'a> {
    fn get(&self, _unused: i32) -> &'a Payload {
        self.payload
    }
}

fn checksum() -> i32 {
    let payload = Payload { value: 17 };
    let left = Holder { payload: &payload };
    let right = Holder { payload: &payload };
    let first = left.get(0);
    let second = right.get(0);
    first
        .bump(1)
        .checked_add(second.bump(2))
        .and_then(|sum| sum.checked_add(first.bump(1)))
        .expect("checksum overflow")
}

#[cfg(not(measured))]
fn main() {
    println!("{}", checksum());
}

#[cfg(measured)]
#[no_mangle]
pub extern "C" fn rust_graph() -> i32 {
    extern "C" {
        fn printf(format: *const std::ffi::c_char, ...) -> std::ffi::c_int;
    }
    let result = checksum();
    // The format is NUL-terminated and %d matches the promoted i32 argument.
    unsafe { printf(c"%d\n".as_ptr(), result) };
    0
}
