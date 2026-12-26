// The same loops as `Samples` in the Adamas fixture, over a safe `&mut`.
// Indices are `usize`, as Rust code normally has them. An element becomes an
// index through `u32`: a direct cast extends the sign and is slower. The
// sieve uses `step_by`, which is faster here than a `while` loop.
#[repr(C)]
pub struct Samples {
    class_id: u32,
    items: [i32; 256],
    marks: [i32; 256],
}

#[no_mangle]
pub extern "C" fn rust_sum(samples: &mut Samples, count: i32) -> i32 {
    let mut total = 0i32;
    for index in 0..count.max(0) as usize {
        total = total.wrapping_add(samples.items[index]);
    }
    total
}

#[no_mangle]
pub extern "C" fn rust_follow(samples: &mut Samples, count: i32) -> i32 {
    let mut index = 0;
    for _ in 0..count {
        index = samples.items[index as u32 as usize];
    }
    index
}

#[no_mangle]
pub extern "C" fn rust_tally(samples: &mut Samples, count: i32) -> i32 {
    for index in 0..count.max(0) as usize {
        let mark = &mut samples.marks[samples.items[index] as u32 as usize];
        *mark = mark.wrapping_add(1);
    }
    samples.marks[0]
}

#[no_mangle]
pub extern "C" fn rust_primes(samples: &mut Samples, limit: i32) -> i32 {
    let limit = limit.max(0) as usize;
    for index in 0..limit {
        samples.marks[index] = 0;
    }
    let mut found = 0i32;
    for number in 2..limit {
        if samples.marks[number] < 1 {
            found = found.wrapping_add(1);
            for multiple in (number + number..limit).step_by(number) {
                samples.marks[multiple] = 1;
            }
        }
    }
    found
}

#[no_mangle]
pub extern "C" fn rust_sort(samples: &mut Samples, count: i32) -> i32 {
    for sorted in 1..count.max(1) as usize {
        let value = samples.items[sorted];
        let mut hole = sorted;
        while hole > 0 && samples.items[hole - 1] > value {
            samples.items[hole] = samples.items[hole - 1];
            hole -= 1;
        }
        samples.items[hole] = value;
    }
    samples.items[0]
}
