# Bind Clay's exported functions, pinned to v0.14

- Status: accepted
- Date: 2026-08-23
- Deciders: Paul Scarrone

## Context and Problem Statement

[Clay](https://github.com/nicbarker/clay) is a renderer-agnostic 2D UI
layout library in C: it computes a layout and emits a render-command
list, and the caller draws it. That property is why it is worth binding
at all — it sits *under* an existing hand-drawn UI rather than beside
it, so adopting it costs no second renderer and no second text pipeline.

Clay's ergonomic API is **C macros with block syntax**, and Crystal's FFI
cannot use macros. So "bind Clay" is not a matter of transcribing
declarations; it is a question of which surface to bind and how to
rebuild, in Crystal, the nesting the macros express.

Everything asserted below was read out of `clay.h` **at tag v0.14**
(4,393 lines), not inferred and not read from `main`. Where `main`
differs, that is called out — it is evidence, not trivia.

## Decision Drivers

- **The binding must not become burl-specific.** burl ticket
  [#190](https://todo.sr.ht/~ninjapanzer/burl/190) is the immediate
  consumer, but this is the same split `raylib-widgets` made when it
  left burl.
- **Struct-layout mistakes must fail loudly.** burl's `ui/shard.yml`
  records this failure once already: a raylib-cr/raylib mismatch
  presented as *struct-layout corruption at runtime, not a build error*.
  Every struct crossing this boundary is a chance to repeat it.
- **The suite must stay display-free and GPU-free.** Layout is pure
  computation. `raylib-widgets` sells itself on `crystal spec` with no
  GPU and no display; clay-cr cannot be zero-dependency because it links
  C, but it can keep that.
- **Hot-path allocation is a real cost, not a style question.** Clay
  calls the text-measurement callback during layout, per measured word.

## Decision Outcome

**Bind Clay's `CLAY_DLL_EXPORT`ed C functions directly, pinned to tag
v0.14, and rebuild element nesting with Crystal blocks.** The macros are
syntactic sugar over callable functions — which is how the Odin, Zig and
Rust bindings work — so the macro layer is reimplemented in Crystal
rather than reached.

### 1. Pin to v0.14, the tag, not `main`

`v0.14` (`b25a31c1a152915cd7dd6796e6592273e5a10aac`, released
2025-06-06) is 4,393 lines. `main` today
(`e6cc36941ab2af5d81107617039d6f527a1c660b`) is 5,058 — **665 lines of
drift since the last release.**

That drift is not cosmetic, and one difference makes the point on its
own: **`Clay__OpenElementWithId` exists on `main` and does not exist in
v0.14.** A binding written against `main` would call a function the
pinned release does not have. Pin to the tag; re-read this ADR against
whatever tag replaces it.

### 2. Bind the exported surface, including the `Clay__` functions

The minimum surface:

```
Clay_Context* Clay_Initialize(Clay_Arena, Clay_Dimensions, Clay_ErrorHandler)
Clay_Arena    Clay_CreateArenaWithCapacityAndMemory(size_t capacity, void *memory)
uint32_t      Clay_MinMemorySize(void)
void          Clay_SetLayoutDimensions(Clay_Dimensions)
void          Clay_SetMeasureTextFunction(fn, void *userData)
void          Clay_BeginLayout(void)
Clay_RenderCommandArray Clay_EndLayout(void)
void          Clay__OpenElement(void)
void          Clay__ConfigureOpenElementPtr(const Clay_ElementDeclaration *config)
void          Clay__CloseElement(void)
void          Clay__OpenTextElement(Clay_String text, Clay_TextElementConfig *textConfig)
Clay_ElementId Clay__HashString(...)
Clay_TextElementConfig *Clay__StoreTextElementConfig(Clay_TextElementConfig config)
```

`Clay__StoreTextElementConfig` (`ext/clay.h:923`) was **added to this
list on 2026-08-23**, during implementation, because without it the
`Clay__OpenTextElement` listed above it is unusable: that function takes
a `Clay_TextElementConfig *` which must stay valid until
`Clay_EndLayout`, and a pointer to a Crystal stack value dangles the
moment the frame continues. It is what Clay's own `CLAY_TEXT_CONFIG`
macro (`:56`) expands to. The original list was assembled by reading
signatures; this omission only surfaced once something had to actually
run.

**The nesting functions carry Clay's double-underscore "implementation
detail" convention and are `CLAY_DLL_EXPORT`ed anyway**, because
bindings are what they exist for. Accepted knowingly: this binding
depends on a surface whose own name says it may move without that
counting as a public break. Item 1 is what makes that survivable — and
`Clay__OpenElementWithId`'s appearance on `main` is the proof that it
does move.

#### Amendment, 2026-08-23: configure by pointer, not by value

**As first written this item named `Clay__ConfigureOpenElement`, which
takes `Clay_ElementDeclaration` by value.** The binding uses
`Clay__ConfigureOpenElementPtr` instead:

```c
CLAY_DLL_EXPORT void Clay__ConfigureOpenElement(const Clay_ElementDeclaration config);
CLAY_DLL_EXPORT void Clay__ConfigureOpenElementPtr(const Clay_ElementDeclaration *config);
```

Both are at `clay.h:918-919` **in the pinned tag** — the pointer form is
not a `main`-only convenience, and the original draft of this ADR simply
missed it.

The reason to prefer it is item 7's, measured rather than assumed:
`Clay_ElementDeclaration` is **208 bytes** on x86_64-linux (compiled,
not counted by hand). Passing 208 bytes by value is the largest ABI
commitment in the binding, and large-struct-by-value is the corner where
a host language's FFI is least likely to agree with the platform C ABI
— which is to say it is *exactly* the raylib-cr failure that item 7
exists to catch, and the one that presents as corruption at runtime
rather than as a build error. The pointer form reduces that crossing to
8 bytes and moves the struct's layout entirely inside Crystal's control.

**Cost, stated plainly:** the binding now depends on **six**
`Clay__`-prefixed functions rather than four — this amendment's fifth,
plus `Clay__StoreTextElementConfig` above — so the "bad" consequence
below gets one entry wider. That is a real cost and it is worth paying:
a name that may move is a *review* at version-bump time, whereas a
mismatched by-value ABI is silent wrong layout at runtime. Item 7's
assertions still apply to the struct, because it is still shared memory
— they are simply no longer the only thing standing between a
transcription slip and garbage.

### 3. Nesting is a Crystal block, and it closes in `ensure`

```crystal
Clay.element(id: "Outer", layout: {padding: 16}) do
  Clay.text("Hello", font_size: 24)
end
```

**The close must be in `ensure`, not a trailing call.** One exception
raised inside a layout block leaves an element open, and Clay's element
stack is then wrong for the rest of the frame.

#### Correction, 2026-08-23: the error this item cited does not exist

**As first written, this item justified `ensure` by citing
`CLAY_ERROR_TYPE_UNBALANCED_OPEN_CLOSE`, quoting its documentation.
There is no such member at v0.14.** `Clay_ErrorType`
(`ext/clay.h:773`) has exactly eight members and that is not among
them.

The quotation was real, and that is the instructive part: it is
`clay.h:911` **on `main`**, verbatim. So the one factual error in an ADR
whose central argument is *read the tag, not `main`* is a `main`-only
detail that got read as though it were in the tag. Item 1 is not a
hypothetical worry about a future version bump; it describes a mistake
already made inside this document.

**The correction strengthens the decision rather than weakening it.**
v0.14's `Clay_EndLayout` (`ext/clay.h:4180`) calls `Clay__CloseElement()`
exactly once, unconditionally, to close the implicit root — and then
performs **no balance check of any kind**. There is no named error, no
warning, and no red text. An unbalanced open at the pinned version does
not get reported late and far from the cause; it does not get reported
*at all*, and the frame silently computes a wrong layout.

So `ensure` is not buying a better diagnostic than a trailing call
would. It is the only thing standing between a raise mid-layout and
silent geometric nonsense — which, for a shard whose acceptance test is
a pixel diff against 146 goldens, is precisely the failure mode that
would be hardest to attribute.

Upstream added the error after v0.14; whatever tag replaces the pin
should re-read this item, because the diagnostic it originally claimed
will at that point actually be there.

### 4. Callbacks: ride `userData`, never capture, never raise

```c
void Clay_SetMeasureTextFunction(
    Clay_Dimensions (*fn)(Clay_StringSlice, Clay_TextElementConfig*, void *userData),
    void *userData);
```

Clay supplies a `userData` channel, so a boxed Crystal object rides
through and the callback closes over nothing — which is how Crystal's
"a proc converted to a C function pointer may not capture" constraint is
discharged rather than fought.

**No Crystal exception may cross back into C.** Every callback body ends
in a `rescue` that returns a sane value; unwinding through a C frame is
undefined behaviour, not an error.

The error handler is shaped differently and the difference matters:

```c
typedef struct {
    void (*errorHandlerFunction)(Clay_ErrorData errorText);
    void *userData;
} Clay_ErrorHandler;
```

Its function takes **only** `Clay_ErrorData` — there is no second
`userData` parameter. The pointer arrives *inside* the struct, as
`Clay_ErrorData.userData`. Binding it as if it matched the measure
callback's shape would read garbage.

`CLAY_ERROR_TYPE_ARENA_CAPACITY_EXCEEDED` is a runtime condition a
caller must be able to act on. Surface errors as data, not as a panic.

### 5. Measure off the bytes; do not build a Crystal `String`

```c
typedef struct Clay_StringSlice {
    int32_t length;
    const char *chars;
    const char *baseChars;
} Clay_StringSlice;
```

**Not null-terminated.** So the obvious `String.new(chars, length)`
allocates a Crystal String *per measurement, on Clay's hot path*. The
binding exposes the slice as a `Bytes` view over borrowed memory and the
measuring callback works from that.

The pointer is borrowed and valid only for the duration of the call.
The API must make it hard to retain — a `Bytes` that outlives the
callback is a use-after-free.

#### Correction, 2026-08-23: the borrowed memory is the *caller's*, not Clay's

This item, and item 8 read alongside it, imply the slice points into
Clay's arena. **It does not. Clay never copies text bytes at any
point**, so `Clay_StringSlice.chars` points at whatever buffer the
caller handed to `Clay__OpenTextElement`.

Traced through the pinned header rather than assumed:

- `Clay__OpenTextElement` stores `.text = text` (`ext/clay.h:2004`) —
  the `Clay_String` struct, carrying the caller's pointer. No copy.
- Wrapped lines index into that same buffer:
  `.chars = &textElementData->text.chars[measuredWord->startOffset]`
  (`:2507`).
- The emitted render command takes both `chars` and `baseChars` from
  those (`:2855`).

**Two consequences, and the second is the dangerous one.**

*For this item:* the `Bytes` view is still correct and still must not
escape the callback — nothing changes about the hot-path argument.

*For every caller:* **the text buffer must stay alive, and unmoved,
until `Clay_EndLayout` returns.** Handing Clay a pointer into a Crystal
`String` via `to_unsafe` and then dropping the reference leaves a
GC-heap object whose only referent is a raw pointer the collector
cannot see — which is exactly the hazard item 6 refuses for the arena,
arriving through a different door. It presents the way item 6's does:
intermittently, as garbled output rather than as a crash.

The binding therefore keeps every string handed to Clay reachable for
the duration of the frame. That collection exists for a reason no
reader will infer from its shape, so it is commented at the call site:
an unexplained keep-alive is precisely what a later cleanup deletes.

*For item 8:* a render command's text must be **copied** into an owned
Crystal `String`, not exposed as borrowed bytes. Item 5's borrow is
safe only because a callback has a scope; a render command handed to
arbitrary caller code has none. The frequency argument runs the other
way too — once per rendered line, against once per uncached word per
layout pass.

### 6. The arena is `LibC.malloc`, not Crystal `Bytes`

```c
typedef struct Clay_Arena {
    uintptr_t nextAllocation;
    size_t capacity;
    char *memory;
} Clay_Arena;
```

Clay writes into `memory` for the life of the context. Backing it with a
Crystal `Bytes` means the GC must be convinced to keep it alive across a
boundary it cannot see into, and getting that wrong is a use-after-free
that **presents as garbled layout rather than as a crash**.

`LibC.malloc`, freed explicitly, is GC-invisible and matches upstream's
own documented example (`Clay_CreateArenaWithCapacityAndMemory(minMemoryRequired,
malloc(minMemoryRequired))`). Size it from `Clay_MinMemorySize()`, never
from a guess.

### 7. Assert struct layout; do not trust transcription

Sizes and offsets of every struct crossing the boundary are checked
against the C side, in the spec suite. This is what makes item 1's pin
enforceable rather than aspirational, and it is the direct lesson of the
raylib-cr corruption burl already paid for.

`Clay_ElementDeclaration` gets this first — it is 208 bytes and the
largest struct in the binding. Item 2's amendment removes the *by-value*
exposure but not this one: the struct is still shared memory written by
Crystal and read by C, so every field offset still has to agree.

The assertions are **generated from the pinned header by a C probe**
emitting `sizeof`/`offsetof`, not hand-written. Transcribing offsets
into a spec by hand would relocate the very transcription risk this item
exists to eliminate — a typo in the spec makes a real mismatch pass.

### 8. Render commands become a Crystal variant, not a raw union

```c
typedef struct Clay_RenderCommandArray {
    int32_t capacity;
    int32_t length;
    Clay_RenderCommand *internalArray;
} Clay_RenderCommandArray;
```

Each `Clay_RenderCommand` carries a `Clay_RenderData` **union**
discriminated by `commandType`. Callers get a Crystal variant that has
already switched on the tag, costing one copy per command, rather than a
raw union they must discriminate correctly every time. A renderer that
reads the wrong union arm draws garbage silently; the copy buys that
away.

The array is pre-sorted by z-order and correct when drawn in naive
order, so the first binding needs no batching.

### 9. Vendoring: one `.c` that implements the header

Clay is header-only. One `.c` that `#define CLAY_IMPLEMENTATION`s it,
compiled to a static library, reached from Crystal by
`@[Link(ldflags: ...)]`. burl's flake already does this dance three
times (crystal-sqlite3, cmark-gfm, hunspell), so the pattern is known
rather than novel.

#### Amendment, 2026-08-23: the entry file is named after the shard, and a green build proves nothing about the link

Two things burl [#207](https://todo.sr.ht/~ninjapanzer/burl/207) found
by vendoring this for real, neither of which this item anticipated.
Both are consequences of *how a consumer reaches the shard*, which is
what this item is about, so they belong here rather than in a new one.

**The entry file was renamed `src/clay_cr.cr` → `src/clay-cr.cr`, and
the source directory with it.** `shards install` places a dependency
under its own `name:` — `clay-cr` — while Crystal resolves a bare
`require "x"` by trying only `x.cr`, `x/x.cr` and `x/src/x.cr`. With an
underscored entry file, **`require "clay-cr"` and `require "clay_cr"`
both failed**, and `require "clay-cr/clay_cr"` was the only spelling
that worked — a wart every consumer would hit, in a shard whose first
decision driver is that it must not become burl-specific. `raylib-cr`,
which this shard is named after, spells its own entry file
`src/raylib-cr.cr`; matching the sibling is the tiebreaker. Verified
against a real vendored tree rather than reasoned about: `clay-cr`,
`clay-cr/clay-cr`, `clay-cr/src/clay-cr` and `clay-cr/element` all
resolve now, and `clay_cr` and `clay-cr/clay_cr` do not.

**A `require` that calls nothing links nothing.** Crystal emits a
`lib`'s `@[Link(ldflags:)]` only when something actually reaches into
it. Measured, with `ext/libclay.a` deleted: a file that requires
clay-cr and calls nothing **builds green**; the same file plus one
`ClayCR::Context.open` fails at link with `cannot find
.../ext/libclay.a`. So a consumer who confirms the vendoring by getting
a green build has confirmed nothing — it takes a call. That is the same
shape as item 7's lesson, one layer out: the check has to touch the
thing it claims to check.

### Consequences

**Good**

- The binding is thin, and the parts most likely to break (the `Clay__`
  functions, struct layouts) are the parts explicitly guarded — by a
  pin and by assertions rather than by care.
- Layout stays pure computation, so the suite needs no GPU and no
  display even though it links C.
- Nothing here is burl-specific.

**Bad**

- Depending on **six** `Clay__`-prefixed functions means version bumps
  are a real review, not a version-number change. This is the cost of
  Clay having no non-macro public element API, and item 2's amendment
  widens it by one — deliberately, trading a name that may move for an
  ABI that may silently disagree.
- The arena is manually freed. Crystal code that leaks a context leaks
  memory the GC cannot reclaim.
- A Crystal variant per render command is a copy Clay's own C consumers
  do not pay.

**Deferred, deliberately**

- Config ergonomics (NamedTuple vs builder vs mapped struct) — decided
  after the spike, when there is a real call site to judge against.
  **Discharged 2026-08-23; see the amendment below.**
- Pointer state and scroll containers (`Clay_SetPointerState`,
  `Clay_UpdateScrollContainers`, `Clay_Hovered`, `Clay_PointerOver`).
  Needed before burl's hit-testing question is answered; not needed to
  prove the surface.

#### Amendment, 2026-08-23: config ergonomics, decided (burl #212)

**The deferral above is discharged. The spelling is flattened keyword
arguments, in `src/clay-cr/sugar.cr`, layered on top of the
transliteration rather than replacing it.**

```crystal
ClayCR.element(id: "Panel", width: 300, height: 182,
               direction: :top_to_bottom, background: PANEL) do
  ClayCR.element(id: "Row", index: row, width: 300, height: 26,
                 child_align_y: :center, background: ROW) do
    ClayCR.element(id: "Label", index: row, width: 150, height: 26)
    ClayCR.element(id: "Control", index: row, width: 140, height: 22)
  end
end
```

burl [#206](https://todo.sr.ht/~ninjapanzer/burl/206) is what forced it:
its child tickets put panes, a settings form, a CONTEXT column and body
blocks through this API, and at the transliterated spelling every one of
them reads worse than the hand arithmetic it replaces — which would make
the adoption a net loss on the one axis it is being made for.

##### How it was decided

Two real burl surfaces, written in **every** candidate before choosing,
and run:

- **The pane row** (`examples/burl_pane_row.cr`) — four panes across the
  window, three fixed and one grow, plus the tree's row bands, so the
  tree is three levels deep. Checked against `App#recompute_layout!` at
  six window/splitter combinations: **24 pane rectangles and 218 row
  bands, 0 differing, largest delta 0.0px.** That is a stronger result
  than #190's, because this surface has a grow axis and #190's did not.
- **The settings panel** (`examples/burl_settings_diff.cr`) — the
  surface #193 measured at 0 delta, rewritten in the chosen spelling and
  still 0, so the sugar is provably not a semantic change.

##### Why not a nested `NamedTuple` — the spelling this ADR itself sketched

Item 3's own sketch was `Clay.element(id: "Outer", layout: {padding: 16})`,
and it is the *outer* half of that which survived. The nested NamedTuple
does not, and the reason is a fork with no third option:

- Typed exactly, a `NamedTuple` parameter demands every key. Measured:
  `NamedTuple(padding: Int32, child_gap: Int32)` given `{padding: 16}`
  is `Error: expected argument #1 ... not NamedTuple(padding: Int32)`.
  A caller writing seven keys to set one is worse than the
  transliteration.
- Untyped and read with `layout[:child_gap]?` — the only spelling that
  allows a partial tuple — **a misspelled key is silently ignored.**
  Measured on the element_spec tree: `chld_gap: 8` compiles, runs,
  reports no error, and produces an outer box **192px wide instead of
  200** with the second child 8px to the left of where it belongs. At
  burl's `MAX_DIFF_PIXELS=0` that is every golden containing the
  surface, re-recorded by a one-character typo, with nothing anywhere
  saying so.

Flattening the same fields onto `element` itself removes the fork: they
are ordinary named arguments, so Crystal checks them, and the failure is
`Error: no overload matches 'ClayCR.element', chld_gap: Int32` with
every accepted parameter printed underneath. Enum-valued arguments come
along for free — Crystal autocasts a symbol literal to an enum member,
so `direction: :top_to_botom` is the same compile error rather than a
silently-default frame.

##### Why not a builder

Two variants, and they fail differently.

**Filled by a block** — `element do |e| e.id = ...; nested children end`
— is disqualified outright, and not for the reason expected. A builder
is not finished until its block returns, so `Clay__ConfigureOpenElementPtr`
can only run *after* the block, which is also where the children are.
The geometry survives that: run against `element_spec`'s asserted tree,
configure-after-children produces Outer 200x82, A at (16,16), B at
(124,16) — correct. What does not survive is everything configure does
besides layout. An anonymous element's id is
`Clay__HashNumber(childIndex, parentElement->id)` (`ext/clay.h:1757`)
and the parent's id is attached inside configure (`:2115`), so with the
parent configured last, every anonymous child is hashed against a parent
id of **0**. Measured: two named parents with one anonymous leaf each
produced the *same* leaf id twice and
`CLAY_ERROR_TYPE_DUPLICATE_ID`, while the chosen spelling produced four
distinct ids. `clip` and `floating` have the same dependency — both push
onto stacks inside configure that the children are supposed to be
inside. **A design whose ordering bug does not show up on the obvious
test is the worst kind to ship**, and `spec/sugar_spec.cr` now asserts
the id property so that reintroducing one fails here rather than in a
burl golden.

**Chained, producing a declaration** — `ClayCR.element(ClayCR.build.id("Row").width(300)...)`
— is admissible: it never opens an element, so the `ensure` is
untouched, and it produced rectangles identical to the chosen spelling
on both burl surfaces. It is rejected on cost rather than on
correctness. It is the same number of lines as named arguments, for the
same information, plus: an object allocated per element per frame (the
pane row alone is 52 elements at 1920x1080, before the settings panel or
any body block exists); no compile-time
signal that a builder was built and never used; and no answer to
`.width(3).width(4)`. Crystal already has checked named arguments, and a
builder is a way of getting them in a language that does not.

##### Why not a mapped struct

Field-at-a-time mutation of nested Crystal structs is the spelling that
breaks, and it breaks on a rule that is invisible at the write site.

`element.cr` used to claim `decl.layout.padding = ...` is silently lost
because `decl.layout` returns a copy. **That claim is wrong for the case
it showed**, and the truth is worse: whether the write lands depends on
how the outer value is reached. Measured, on a local
`LibClay::ElementDeclaration` and on Crystal structs with `property` —
a local variable lands; an `@ivar` or a getter whose body is a bare
`@ivar` lands; a getter that is anything more, an `Array` or `Hash`
element, or a struct received as a method parameter is **silently
lost**. `element.cr`'s header now carries that table, corrected.

That is not a hypothetical. Written against burl's settings panel with
the two helpers any real caller writes — an array of row templates and a
`centre!(decl)` that applies the shared alignment — **all seven controls
came out two pixels high**, with no error and no warning, because both
helpers hit the losing side of the rule. The correct-by-construction
version assigns whole structs, which is `ClayCR.layout(...)` — the
transliteration this candidate was supposed to improve on.

##### What it costs, stated plainly

- **A second way to say the same thing.** `element(declaration)` and
  `element(id:, width:, ...)` both exist and always will, because six
  config structs (`clip`, `border`, `floating`, `image`, `aspectRatio`,
  `custom`) are forwarded rather than flattened. Flattening them
  collides — `border` has a `width` and so does `sizing`, and one
  `width:` meaning two things is the failure this layer exists to close.
- **Two signatures to keep in step**, block and leaf, seventeen
  parameters each. A parameter added to one and not the other is a
  compile error at the call site, not a silent drop, but it is a
  confusing five minutes.
- **`child_align_x`/`child_align_y` are four characters longer than they
  need to be**, on purpose. Clay's `childAlignment` aligns an element's
  *children*, and `align_y: :center` reads like "centre this element" —
  the wrong half of the relationship, and wrong quietly.

**Nothing existing changed.** Every method in `sugar.cr` is a new
overload; `element(declaration)` and `text(string, config)` keep their
signatures, their defaults and their behaviour, and `ClayCR.element { }`
and `ClayCR.text("Hello")` still resolve to them. That is deliberate and
asserted: burl's vendoring ([#207](https://todo.sr.ht/~ninjapanzer/burl/207))
is reading this repo while this lands.

##### What this does not decide

Text ergonomics beyond `Clay_TextElementConfig`'s fields; anything about
hit-testing, which needs the pointer-state functions deferred above; and
whether burl should adopt Clay at all, which is #206's call and not this
document's.

## Considered Options

- **Bind the exported functions, rebuild nesting in Crystal** — chosen.
- **Reimplement Clay's layout in pure Crystal.** No FFI, no pin, no
  struct-layout risk, and the suite stays trivially portable. Rejected:
  4,393 lines of a fast-moving layout engine is not a maintenance
  burden worth taking on to avoid a link step, and every upstream fix
  would have to be re-derived.
- **Generate the binding from `clay.h`.** Rejected for a first pass:
  the surface that matters is ~12 functions, and generated code would
  still need items 3–6 hand-written, because they are about semantics
  the header does not encode.
- **Do not bind Clay at all.** Genuinely live — see
  [#190](https://todo.sr.ht/~ninjapanzer/burl/190), where giving burl's
  pane rectangles one owner may be the cheaper fix for the actual bug.
  This ADR specifies *how to bind* if binding happens; it does not
  claim binding is the right answer for burl.

## More Information

- Working notes, the eight open questions this ADR closes, and the todo
  list: `clay-cr.burl` in this repo. Readable without burl —
  `unzip clay-cr.burl` yields every note as markdown (ADR-0011 of burl,
  the recovery ladder).
- Acceptance criteria for the burl spike, including the 146-golden
  `MAX_DIFF_PIXELS=0` constraint: note *"The bar this shard has to clear
  (from burl #190)"*.
