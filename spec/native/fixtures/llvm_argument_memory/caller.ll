declare i32 @observe_variant_tag(ptr)

define i32 @probe_variant_tag(i32 %initial, ptr %observed) {
entry:
  %slot = alloca i32, align 4
  store i32 %initial, ptr %slot, align 4
  %before = call i32 @observe_variant_tag(ptr %slot)
  store i32 %before, ptr %observed, align 4
  %after = load i32, ptr %slot, align 4
  %match = icmp eq i32 %after, 1
  %result = select i1 %match, i32 1, i32 10
  ret i32 %result
}
