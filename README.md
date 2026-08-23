# clay-cr

Crystal bindings to [Clay](https://github.com/nicbarker/clay) — a
renderer-agnostic 2D UI layout library in C. C99, single header, ~4,800
LOC, zlib, zero dependencies, static arena allocation.

**Nothing is implemented yet.** This repo is a skeleton and a set of open
questions; `clay-cr.burl` holds the working notes and the todo list. Start
there.

## Why this exists

Clay does not draw. It emits a `Clay_RenderCommandArray` — rectangles,
text, borders, images, scissor regions, custom elements — and the caller
renders them. That is the whole reason it is worth binding: it sits
*under* an existing hand-drawn UI rather than beside it, so adopting it
costs no second renderer, no second text pipeline and no second look.

The immediate consumer is [burl](https://sr.ht/~ninjapanzer/burl)
(ticket [#190](https://todo.sr.ht/~ninjapanzer/burl/190)), whose
`raylib-widgets` shard has no layout engine — pane geometry is computed by
hand and then re-asserted in at least five separate hit-tests. But nothing
here is burl-specific, and it should not become so; that is the same split
`raylib-widgets` already made when it left burl.

## The binding problem

Clay's ergonomic API is **C macros** with block syntax:

```c
CLAY(CLAY_ID("OuterContainer"), {
    .layout = { .padding = CLAY_PADDING_ALL(16), .childGap = 16 }
}) {
    CLAY_TEXT(CLAY_STRING("Hello"), { .fontSize = 24 });
}
```

Crystal's FFI cannot use C macros. The macros are syntactic sugar over
callable functions — element open, configure, close — which is how the
Odin, Zig and Rust bindings work: bind the functions, rebuild the nesting
in the host language. Crystal blocks suit that well, so the target shape is
roughly:

```crystal
Clay.element(id: "OuterContainer", layout: {padding: 16, child_gap: 16}) do
  Clay.text("Hello", font_size: 24)
end
```

Whether that is the right shape is the first open question, not a decision.

## Two things that are not settled

- **Text measurement crosses back into Crystal, on the hot path.** Read
  from `clay.h` rather than assumed:

  ```c
  void Clay_SetMeasureTextFunction(
      Clay_Dimensions (*measureTextFunction)(Clay_StringSlice text,
                                             Clay_TextElementConfig *config,
                                             void *userData),
      void *userData);
  ```

  Clay supplies a `userData` channel, so a boxed Crystal object can ride
  through and the callback need not close over anything — the problem is
  more tractable than it first looks. What remains is that
  `Clay_StringSlice` is `{length, chars, baseChars}` and **not
  null-terminated**, so the obvious `String.new(chars, length)` allocates a
  Crystal string per measurement on Clay's hot path. Measuring straight
  off the bytes is the thing to design for.

- **The nesting functions are name-marked internal.** `Clay__OpenElement`,
  `Clay__ConfigureOpenElement`, `Clay__CloseElement`, `Clay__OpenTextElement`
  carry Clay's double-underscore "implementation detail" convention — and
  are nonetheless `CLAY_DLL_EXPORT`ed, because bindings are what they are
  for. A binding therefore depends on a surface whose *name* says it may
  move without that counting as a public break.

- **Clay is pre-1.0.** v0.13 is titled "Simplified Config", meaning the
  configuration API changed at that release. Anything built here pins a
  version and expects churn.

## License

MIT for this binding. Clay itself is zlib.
