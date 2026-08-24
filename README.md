# clay-cr

Crystal bindings to [Clay](https://github.com/nicbarker/clay) — a
renderer-agnostic 2D UI layout library in C. C99, single header, ~4,800
LOC, zlib, zero dependencies, static arena allocation.

**The binding works, and the call site is settled.** `Clay_Initialize`
through `Clay_EndLayout`, element nesting, the measure-text callback and
typed render commands are all reachable from Crystal, with **236 specs,
no display and no GPU**.

```
nix develop -c crystal spec                           # 236 examples, 0 failures
nix develop -c crystal run examples/hello_world.cr
nix develop -c crystal run examples/burl_pane_row.cr  # 0px against burl's hand math
```

[ADR-0001](docs/adr/0001-bind-clays-exported-functions-pinned-to-v0.14.md)
is the spec: bind Clay's exported functions, pinned to **v0.14**, and
rebuild element nesting with Crystal blocks. It carries dated amendment
blocks inside items 2, 3, 5 and 9 and against its own deferrals —
because implementing it found things it had wrong, vendoring it found
two more, and using it settled the one question it deliberately left
open. **Read those before trusting a claim in it.** `clay-cr.burl`
holds the working notes and the todo list, readable without burl via
`unzip clay-cr.burl`; the note *"What building it found that the spec
got wrong"* is the summary.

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

## Using it from another shard

```yaml
dependencies:
  clay-cr:
    git: https://git.sr.ht/~ninjapanzer/clay-cr
```

```crystal
require "clay-cr"          # everything
require "clay-cr/element"  # or one piece
```

**The entry file is `src/clay-cr.cr`, hyphenated, and that is not a
typo.** `shards install` places a dependency under its own `name:`, and
Crystal resolves a bare `require "x"` by trying `x.cr`, `x/x.cr` and
`x/src/x.cr` — so the file has to be spelled the way the shard is named
or neither obvious `require` finds it. This shard was `src/clay_cr.cr`
until burl [#207](https://todo.sr.ht/~ninjapanzer/burl/207) vendored it
and found that **`require "clay-cr"` and `require "clay_cr"` both
failed**, leaving `require "clay-cr/clay_cr"` as the only working
spelling. `raylib-cr` — the shard this one is named after — names its
entry file `src/raylib-cr.cr` for the same reason. Verified against a
real vendored tree, not reasoned about: `clay-cr`, `clay-cr/clay-cr`
and `clay-cr/src/clay-cr` all resolve; `clay_cr` and `clay-cr/clay_cr`
do not.

**A green build does not mean the C library is linked.** Clay is
header-only, so a consumer compiles it once themselves (`ext/Makefile`
builds `ext/libclay.a`, which is the exact path
`src/clay-cr/lib_clay.cr` names in its `@[Link(ldflags: ...)]`). Crystal
emits a `lib`'s link flags **only when something actually reaches into
it**, so a file that requires clay-cr and calls nothing compiles green
with `libclay.a` deleted. Checking the vendoring means calling
something — `ClayCR::Context.open` and one `ClayCR.element` is enough —
not watching a `require` succeed.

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
in the host language. Crystal blocks suit that well:

```crystal
ClayCR.element(id: "Outer", padding: 16, child_gap: 8) do
  ClayCR.text("Hello", font_size: 24)
end
```

**This README used to say that the nesting was settled and the call site
was not**, and it carried the transliteration below as the honest state
of the shard:

```crystal
ClayCR.element(ClayCR.declaration(
  id: ClayCR.id("Outer"),
  layout: ClayCR.layout(padding: ClayCR.padding(16), child_gap: 8),
)) do
  ClayCR.text("Hello", ClayCR::Text.config(font_size: 24))
end
```

Both are live. The first is `src/clay-cr/sugar.cr`, chosen in burl
[#212](https://todo.sr.ht/~ninjapanzer/burl/212) against two real burl
surfaces after writing each of them in every candidate; the second is
`src/clay-cr/element.cr`, unchanged, and still the escape hatch for the
six config structs the sugar forwards rather than flattens. ADR-0001's
2026-08-23 amendment is the decision, with the rejected spellings and
the pixel numbers that rejected them.

The short version of why: `element`'s arguments are ordinary Crystal
named arguments, so the compiler checks them and a misspelling prints
the accepted spelling. The nested-`NamedTuple` candidate ADR-0001's own
sketch used cannot do that — measured, a one-character typo in a
`layout: {...}` key silently produced a box 8px narrower with no error
anywhere.

**The close is in `ensure`, and that is load-bearing rather than
tidy.** v0.14 performs no open/close balance check at all — an element
left open produces a silently wrong frame, or a segfault inside
`Clay__SizeContainersAlongAxis`. There is no error to catch, because the
error type for it did not exist until after this tag.

## Two things that were not settled, and now are

- **Text measurement crosses back into Crystal, on the hot path.** Read
  from `clay.h` rather than assumed:

  ```c
  void Clay_SetMeasureTextFunction(
      Clay_Dimensions (*measureTextFunction)(Clay_StringSlice text,
                                             Clay_TextElementConfig *config,
                                             void *userData),
      void *userData);
  ```

  Clay supplies a `userData` channel, so a boxed Crystal object rides
  through and the callback closes over nothing. The slice arrives as a
  view over borrowed bytes with no allocation, and retaining it past the
  callback raises rather than dangling.

  **What was missed, and matters more than the allocation:** those bytes
  are the *caller's*, not Clay's arena. Clay never copies text at any
  point (`clay.h:2004`), so a string handed to `ClayCR.text` must stay
  reachable until `Clay_EndLayout` returns. The context holds them for
  the frame.

- **The nesting functions are name-marked internal.** `Clay__OpenElement`,
  `Clay__ConfigureOpenElementPtr`, `Clay__CloseElement`,
  `Clay__OpenTextElement`, `Clay__StoreTextElementConfig`,
  `Clay__HashString` carry Clay's double-underscore "implementation
  detail" convention — and are nonetheless `CLAY_DLL_EXPORT`ed, because
  bindings are what they are for. A binding therefore depends on a
  surface whose *name* says it may move without that counting as a public
  break.

  That is **six** such functions, not the four originally planned. The
  pointer form of configure replaces the by-value one because
  `Clay_ElementDeclaration` is 208 bytes and large-struct-by-value is
  where an FFI is least likely to agree with the platform ABI;
  `Clay__StoreTextElementConfig` is not optional, because without it the
  text config dangles.

- **Clay is pre-1.0 and `main` has drifted.** v0.14 (the pin) is 4,393
  lines; `main` is 5,058 — 665 lines since the last release, and
  `Clay__OpenElementWithId` exists on `main` and not in v0.14. A binding
  written against `main` would call a function the pinned release does
  not have. Pin to the tag; re-read ADR-0001 against whatever tag
  replaces it.

  **This is not a hypothetical, and ADR-0001 itself fell into it.** The
  ADR justified closing elements in `ensure` by citing
  `CLAY_ERROR_TYPE_UNBALANCED_OPEN_CLOSE` and quoting its
  documentation — which is `clay.h:911` **on `main`**, verbatim, and
  does not exist at the pin. So the one factual error in a document
  whose central argument is *read the tag, not `main`* was a `main`-only
  detail. The layout assertions are generated from the vendored header
  by `tools/gen_layout_spec.sh` for the same reason: a version bump that
  moves a struct fails the suite rather than corrupting a frame.

## Layout is asserted, not transcribed

`spec/struct_layout_spec.cr` is **generated** from `ext/clay.h` by a C
probe emitting `sizeof` and `offsetof` — 13 enums, 38 structs, 132
fields. Hand-writing those assertions would relocate the transcription
risk they exist to eliminate.

It asserts per-field *sizes* as well as offsets, which is less obvious
than it sounds: offsets plus the struct total **cannot** catch a widened
final field, because tail padding absorbs it. `Clay_LayoutConfig` is 40
bytes with a one-byte packed enum last at offset 36; transcribe it as
`Int32` and every offset still matches and the total is still 40.
Verified by mutation — that change fails exactly one assertion, and it
is a per-field size.

Regenerate after any Clay bump; do not hand-edit:

```
nix develop -c ./tools/gen_layout_spec.sh
```

## The burl #190 answer: 0 pixels, and don't adopt it

```
nix develop -c crystal run examples/burl_settings_diff.cr
```

burl ticket [#190](https://todo.sr.ht/~ninjapanzer/burl/190) is what
scoped this work, and it asked for a number rather than an opinion.

**The number is 0.** Clay reproduces burl's settings-panel control
geometry exactly — all seven controls and the form block, integer pixel
values, zero delta on every coordinate. Measured against a clean
baseline: burl's `verify-render` passes 169 of 169 scenarios reporting
`0 pixel(s) differ` on this machine, so the goldens reproduce
byte-exactly and the number is interpretable.

**The 0 is standing on a coincidence.** burl centres controls with
integer floor division; Clay centres with float division. Those agree
only when `ROW_H - CONTROL_H` is even. It is 26 − 22 = 4, and nobody
chose that. Verified by mutation: make it odd and all seven controls
shift half a pixel, which at `MAX_DIFF_PIXELS=0` re-records every golden
containing the panel.

**The recommendation is still #190's option 3** — give burl's pane
rectangles one owner, no Clay. The 0 argues *against* adoption rather
than for it: the panel that scored 0 is the panel that did not need a
layout engine, because its geometry is `x + row * 26 + 2`. Surfaces
where Clay would earn its dependency are the ones with real constraint
solving, and those are exactly the ones whose rounding would *not*
reproduce hand-written integer pixel math. Value and cost are perfectly
correlated, and #190's actual bug is **duplicated** geometry — three
call sites recomputing the same arithmetic — which a layout engine does
not fix unless they are rewritten to query it, which is option 3 with a
4,393-line C dependency attached.

That conclusion was named in advance as a legitimate outcome of this
work rather than a failure of it. The shard exists and works either way.

**burl overrode it, deliberately and on the record**, in
[#206](https://todo.sr.ht/~ninjapanzer/burl/206): full adoption, with
the golden re-record accepted as the price. Nothing above is retracted —
it is still true that the panel which scored 0 is the panel that did not
need a layout engine — but the argument's other half now has a number
against it too:

```
nix develop -c crystal run examples/burl_pane_row.cr
```

The pane row is the surface #190 said Clay would *not* reproduce, because
it has a grow axis rather than only integer arithmetic. It reproduces
exactly: 24 pane rectangles and 218 tree row bands across six
window/splitter combinations, **0 differing, largest delta 0.0px**. The
0 there is not standing on the parity coincidence the settings panel's
is. That is a fact about geometry, not an argument about adoption —
which is #206's call and not this README's.

## License

MIT for this binding. Clay itself is zlib.
