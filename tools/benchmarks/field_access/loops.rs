// The same loops as `Pair` in the Adamas fixture, over a safe `&mut`.
#[repr(C)]
pub struct Pair {
    class_id: u32,
    a: i32,
    b: i32,
}

fn add(left: i32, right: i32) -> i32 {
    left.checked_add(right).unwrap_or_else(|| std::process::abort())
}

#[no_mangle]
pub extern "C" fn rust_fibonacci(pair: &mut Pair, count: i32) -> i32 {
    let mut left = count;
    while left > 0 {
        let sum = pair.a.wrapping_add(pair.b);
        pair.a = pair.b;
        pair.b = sum;
        left = left.wrapping_sub(1);
    }
    pair.a
}

#[no_mangle]
pub extern "C" fn rust_gcd(pair: &mut Pair, _unused: i32) -> i32 {
    let mut high = pair.a;
    let mut low = pair.b;
    while low > 0 {
        if high > low {
            high = high.wrapping_sub(low);
        } else {
            let swap = high;
            high = low;
            low = low.wrapping_sub(swap);
        }
    }
    high
}

#[no_mangle]
pub extern "C" fn rust_rows(pair: &mut Pair, count: i32) -> i32 {
    let mut total = 0;
    let mut row = count;
    while row > 0 {
        let mut column = row;
        while column > 0 {
            total = add(total, pair.a);
            column = column.wrapping_sub(1);
        }
        row = row.wrapping_sub(1);
    }
    add(total, pair.b)
}

#[no_mangle]
pub extern "C" fn rust_walk(pair: &mut Pair, limit: i32) -> i32 {
    let mut position = 0;
    while limit.wrapping_add(1) > add(position, 1) {
        let kind;
        if position > 7 {
            pair.a = pair.a.wrapping_add(3);
            kind = 3;
        } else if position > 3 {
            pair.b = position;
            kind = 2;
        } else {
            kind = 1;
        }
        if 2 > position {
            pair.a = pair.a.wrapping_sub(kind);
        }
        add(pair.b, position);
        position = add(position, 1);
    }
    add(pair.a, pair.b).wrapping_add(position)
}
