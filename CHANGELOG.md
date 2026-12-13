# Changelog

## v0.1.0

First tagged release. Binds Clay v0.14 (`b25a31c1`), vendored at `ext/clay.h`.

- Raw FFI layer (`LibClay`), transcribed from the pinned header, with
  struct sizes and offsets asserted by a spec generated from that header.
- `ClayCR::Context`: arena, error collection, measure-text callback, frames.
- `ClayCR.element` / `ClayCR.text` with flattened keyword arguments, and the
  declaration-based spelling underneath them.
- `ClayCR::RenderCommands`: typed render commands, in z order.
- `ClayCR.element` and `ClayCR.text` raise `Context::NotCurrent` when no
  context is live, instead of reaching Clay with a null context.
- Pointer state and scroll functions are bound but not exercised by the specs.
