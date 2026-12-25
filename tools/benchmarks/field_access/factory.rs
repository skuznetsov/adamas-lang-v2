#![forbid(unsafe_code)]

const HOLDER_CLASS_ID: u32 = 1;

#[repr(C)]
pub struct Node {
    class_id: u32,
    value: i32,
    // The benchmark does not traverse this input self-link.
    link: *const Node,
}

#[repr(C)]
pub struct Holder<'node> {
    class_id: u32,
    item: &'node Node,
    tag: i32,
}

const _: () = {
    assert!(std::mem::size_of::<Node>() == 16);
    assert!(std::mem::align_of::<Node>() == 8);
    assert!(std::mem::offset_of!(Node, class_id) == 0);
    assert!(std::mem::offset_of!(Node, value) == 4);
    assert!(std::mem::offset_of!(Node, link) == 8);
    assert!(std::mem::size_of::<Holder<'static>>() == 24);
    assert!(std::mem::align_of::<Holder<'static>>() == 8);
    assert!(std::mem::offset_of!(Holder<'static>, class_id) == 0);
    assert!(std::mem::offset_of!(Holder<'static>, item) == 8);
    assert!(std::mem::offset_of!(Holder<'static>, tag) == 16);
};

pub extern "C" fn rust_wrap<'node, 'slot>(
    _receiver: &Holder<'node>,
    left: &'node Node,
    right: &'node Node,
    choice: i32,
    first: &'slot mut Holder<'node>,
    second: &'slot mut Holder<'node>,
) -> *mut Holder<'node> {
    *first = Holder {
        class_id: HOLDER_CLASS_ID,
        item: left,
        tag: 17,
    };
    *second = Holder {
        class_id: HOLDER_CLASS_ID,
        item: right,
        tag: 29,
    };

    if choice > 0 {
        first as *mut Holder<'node>
    } else {
        second as *mut Holder<'node>
    }
}

pub extern "C" fn rust_item(holder: &Holder<'_>, _unused: i32) -> *const Node {
    holder.item as *const Node
}

pub extern "C" fn rust_read(node: &Node, delta: i32) -> i32 {
    node.value
        .checked_add(delta)
        .unwrap_or_else(|| std::process::abort())
}

// Keep direct C-ABI function pointers available to the external harness.
// The driver renames these data symbols to rust_wrap/item/read at link time.
#[used]
static RUST_WRAP_KEEP: for<'node, 'slot> extern "C" fn(
    &Holder<'node>,
    &'node Node,
    &'node Node,
    i32,
    &'slot mut Holder<'node>,
    &'slot mut Holder<'node>,
) -> *mut Holder<'node> = rust_wrap;

#[used]
static RUST_ITEM_KEEP: for<'node> extern "C" fn(&Holder<'node>, i32) -> *const Node = rust_item;

#[used]
static RUST_READ_KEEP: extern "C" fn(&Node, i32) -> i32 = rust_read;
