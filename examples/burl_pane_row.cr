# burl #212's first judging surface: the pane row, laid out by Clay and
# compared against burl's hand arithmetic exactly.
#
#     nix develop -c crystal run examples/burl_pane_row.cr
#
# The settings panel (`burl_settings_diff.cr`) was #190's surface and it
# scored 0 -- but it is one column of boxes, and #190's own conclusion was
# that it scored 0 *because* it did not need a layout engine. The pane row
# is the opposite case and the one burl #206 actually adopts Clay for: four
# panes across the window, three of them fixed and one taking what is left,
# recomputed on every frame and every splitter drag, and then re-asserted
# independently in at least five hit-tests. That is burl #190's bug, and it
# is the thing a layout engine either owns or does not.
#
# This program does **not** touch burl. `BurlLayout` below is a
# transcription of `App#recompute_layout!` (`ui/src/burl_ui/app.cr`) and of
# the tree row bands from `app_draw.cr`; clay-cr does not and must not
# depend on burl.
#
# ## What is being judged, beyond the numbers
#
# #212 asks three questions of a spelling, and this file is where two of
# them get answered by reading rather than by measuring:
#
#   - **How does a nested three-level tree read?** Root, pane, row band --
#     which is why the tree pane's rows are here rather than only the four
#     panes. They are burl's real bands (`band_x`/`band_y`/`band_w` in
#     `app_draw.cr`), and they make this a three-level tree instead of a
#     list.
#   - **Is a typo a compile error?** Every argument below is a named
#     argument checked against a signature, and every enum-valued one is a
#     symbol Crystal autocasts. `child_algn_y: :center` and
#     `direction: :top_to_botom` are both `Error: no overload matches`.
#
# The third -- whether the `ensure`-close survives -- is answered by
# `sugar.cr` having no `open`/`close` of its own: it ends in
# `ClayCR.element(declaration) { }`, the same code path with the same
# `ensure`, and `spec/sugar_spec.cr` asserts that with a raise mid-frame.

require "../src/clay-cr"

# ------------------------------------------------------- burl's own numbers
#
# `ui/src/burl_ui/app.cr`, `app_footer.cr`, `app_context_pane.cr`.

TREE_PANE_DEFAULT = 380 # INITIAL_TREE_PANE_WIDTH
DIVIDER_GAP       =  20 # px between the divider and the body pane's left edge
CONTEXT_PANE_W    = 170
FOOTER_H          =  20
PANEL_X           =   4
PANEL_Y           =   8
ROW_HEIGHT        =  22

record Rect, x : Float64, y : Float64, w : Float64, h : Float64 do
  def to_s(io : IO) : Nil
    io << "(%6.1f, %5.1f) %6.1f x %5.1f" % [x, y, w, h]
  end
end

# `App#recompute_layout!`, transcribed. Every line here is one line there.
struct BurlLayout
  getter window_w : Int32
  getter window_h : Int32
  getter tree_pane_width : Int32

  def initialize(@window_w, @window_h, @tree_pane_width)
  end

  def content_h : Int32
    Math.max(@window_h - FOOTER_H, 1)
  end

  def panel_w : Int32
    @tree_pane_width - 8
  end

  def visible_rows : Int32
    {(content_h - PANEL_Y) // ROW_HEIGHT, 1}.max
  end

  def body_pane_x : Int32
    @tree_pane_width + DIVIDER_GAP
  end

  def context_pane_x : Int32
    {@window_w - CONTEXT_PANE_W, 1}.max
  end

  def context_pane_width : Int32
    @window_w - context_pane_x
  end

  def body_pane_width : Int32
    {context_pane_x - DIVIDER_GAP - body_pane_x, 1}.max
  end

  # The four panes as rectangles. The divider is a 1px line drawn at
  # `@tree_pane_width` (`app_draw.cr:138`) with `DIVIDER_GAP` of air after
  # it, so the pane it occupies is that whole strip -- which is what has to
  # be reserved, and what the body pane's `x` is computed against.
  def panes : Hash(String, Rect)
    {
      "TreePane"    => Rect.new(0.0, 0.0, @tree_pane_width.to_f, content_h.to_f),
      "Divider"     => Rect.new(@tree_pane_width.to_f, 0.0, DIVIDER_GAP.to_f, content_h.to_f),
      "BodyPane"    => Rect.new(body_pane_x.to_f, 0.0, body_pane_width.to_f, content_h.to_f),
      "ContextPane" => Rect.new(context_pane_x.to_f, 0.0, context_pane_width.to_f, content_h.to_f),
    }
  end

  # The tree's selection bands, from `app_draw.cr`'s draw loop:
  #   y = (i - scroll_offset) * ROW_HEIGHT + TEXT_TOP, band_y = y - 2
  # with TEXT_TOP = 10, so band `i` starts at `i * 22 + 8` -- which is
  # `PANEL_Y`, the same 8 by a different route.
  def row_band(index : Int32) : Rect
    Rect.new(PANEL_X.to_f, (index * ROW_HEIGHT + PANEL_Y).to_f, panel_w.to_f, ROW_HEIGHT.to_f)
  end
end

# ------------------------------------------------------------- the spelling
#
# Four panes and the tree's row bands, in the spelling #212 chose. Compare
# against the transliteration this replaces -- the same tree pane was:
#
#     ClayCR.element(ClayCR.declaration(
#       id: ClayCR.id("TreePane"),
#       layout: ClayCR.layout(
#         width: ClayCR::Sizing.fixed(layout.tree_pane_width),
#         height: ClayCR::Sizing.grow,
#         padding: ClayCR.padding(PANEL_X, PANEL_X, PANEL_Y, 0),
#         direction: LibClay::LayoutDirection::TopToBottom,
#       ),
#       background_color: TREE_COLOR,
#     )) do
#
# Seven lines and three constructor calls to say four things.

TREE_COLOR    = ClayCR.color(30, 30, 30)
DIVIDER_COLOR = ClayCR.color(60, 60, 60)
BODY_COLOR    = ClayCR.color(90, 90, 90)
CONTEXT_COLOR = ClayCR.color(120, 120, 120)
BAND_COLOR    = ClayCR.color(150, 150, 150)

def clay_pane_row(layout : BurlLayout) : Nil
  # The root is the window's content area -- everything above the footer.
  # `child_gap` is 0 and every gutter is an element, which is the whole
  # trade: burl's `- DIVIDER_GAP` subtractions become boxes that occupy
  # space, so nothing downstream has to re-derive where the space went.
  ClayCR.element(
    id: "Content",
    width: layout.window_w,
    height: layout.content_h,
  ) do
    # The tree pane, and inside it burl's row bands. `padding` is what
    # `PANEL_X`/`PANEL_Y` and `panel_w = tree_pane_width - 8` say by hand:
    # 4px either side, 8px down from the top.
    ClayCR.element(
      id: "TreePane",
      width: layout.tree_pane_width,
      height: ClayCR.grow,
      padding: ClayCR.padding(PANEL_X, PANEL_X, PANEL_Y, 0),
      direction: :top_to_bottom,
      background: TREE_COLOR,
    ) do
      layout.visible_rows.times do |row|
        ClayCR.element(
          id: ClayCR.id("Band", row),
          width: layout.panel_w,
          height: ROW_HEIGHT,
          background: BAND_COLOR,
        )
      end
    end

    # The divider strip: the 1px line plus the air burl leaves after it.
    ClayCR.element(
      id: "Divider",
      width: DIVIDER_GAP,
      height: ClayCR.grow,
      background: DIVIDER_COLOR,
    )

    # The body pane is the only thing here that is not a fixed number, in
    # burl and in Clay both. burl spells it as a subtraction from the
    # CONTEXT column's left edge; this is the same statement made forwards.
    ClayCR.element(
      id: "BodyPane",
      width: ClayCR.grow,
      height: ClayCR.grow,
      background: BODY_COLOR,
    )

    # The gutter on the body pane's other side -- `DIVIDER_GAP` again, so
    # the editor sits with equal air either side. No background, so Clay
    # emits no render command for it: an element with alpha 0 produces no
    # rectangle (`Clay__ConfigureOpenElementPtr`, ext/clay.h:2041), which
    # is what makes a spacer free rather than something to filter out.
    ClayCR.element(width: DIVIDER_GAP, height: ClayCR.grow)

    ClayCR.element(
      id: "ContextPane",
      width: CONTEXT_PANE_W,
      height: ClayCR.grow,
      background: CONTEXT_COLOR,
    )
  end
end

# --------------------------------------------------------------- comparison

# Every rectangle command Clay emitted, by element id.
def clay_rects(context : ClayCR::Context, ids : Array(String)) : Hash(String, Rect)
  wanted = {} of UInt32 => String
  ids.each { |label| wanted[ClayCR.id(label).id] = label }

  found = {} of String => Rect
  context.command_count.times do |index|
    command = context.command(index)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    next unless label = wanted[command.id]?
    box = command.bounding_box
    found[label] = Rect.new(box.x.to_f, box.y.to_f, box.width.to_f, box.height.to_f)
  end
  found
end

# The sizes worth checking, not one. The splitter's own `min: 200, max: 700`
# are burl's, so both ends are reachable by a real drag; 380 is the default
# every committed golden was recorded at.
CASES = [
  {1280, 800, 380},
  {1280, 800, 200},
  {1280, 800, 700},
  {1920, 1080, 380},
  {1024, 768, 380},
  {1024, 768, 700},
]

puts "burl pane row -- Clay layout vs App#recompute_layout!"
puts

differing = 0
max_delta = 0.0
band_checks = 0

CASES.each do |(window_w, window_h, tree_pane_width)|
  layout = BurlLayout.new(window_w, window_h, tree_pane_width)

  clay_panes = {} of String => Rect
  clay_bands = [] of Rect

  ClayCR::Context.open(width: window_w, height: window_h) do |context|
    # No text in this surface, so nothing should reach the measure
    # function. Asserted rather than assumed: if Clay *had* measured
    # something, the comparison below would be about a different layout.
    measured = 0
    context.measure_text do |slice, config|
      measured += 1
      LibClay::Dimensions.new(width: (slice.size * config.font_size).to_f32,
        height: config.font_size.to_f32)
    end

    context.layout { clay_pane_row(layout) }

    clay_panes = clay_rects(context, ["TreePane", "Divider", "BodyPane", "ContextPane"])

    # The bands by id rather than by colour: `CLAY_IDI`'s index is what
    # distinguishes them, and asking for them in order is also a check that
    # Clay emitted every one.
    layout.visible_rows.times do |row|
      wanted = ClayCR.id("Band", row).id
      found = nil.as(Rect?)
      context.command_count.times do |index|
        command = context.command(index)
        next unless command.command_type == LibClay::RenderCommandType::Rectangle
        next unless command.id == wanted
        box = command.bounding_box
        found = Rect.new(box.x.to_f, box.y.to_f, box.width.to_f, box.height.to_f)
        break
      end
      clay_bands << (found || raise "clay emitted no rectangle for row band #{row}")
    end

    raise "measure function was called #{measured} times; this layout has no text" unless measured == 0
    raise "clay errors: #{context.errors}" if context.errors?
  end

  puts "  #{window_w}x#{window_h}, splitter at #{tree_pane_width} -- content_h #{layout.content_h}, #{layout.visible_rows} rows"
  puts "    %-13s %-32s %-32s %s" % ["pane", "burl", "clay", ""]

  layout.panes.each do |label, want|
    got = clay_rects_fetch(clay_panes, label)
    deltas = {want.x - got.x, want.y - got.y, want.w - got.w, want.h - got.h}
    worst = deltas.map(&.abs).max
    max_delta = worst if worst > max_delta
    differing += 1 unless worst == 0.0
    note = worst == 0.0 ? "exact" : "dx %+.2f dy %+.2f dw %+.2f dh %+.2f" % deltas
    puts "    %-13s %-32s %-32s %s" % [label, want.to_s, got.to_s, note]
  end

  # The row bands, all of them, silently unless one differs -- there are up
  # to 48 per case and a table of them would bury the panes above.
  unless clay_bands.size == layout.visible_rows
    raise "clay produced #{clay_bands.size} row bands, burl draws #{layout.visible_rows}"
  end
  clay_bands.each_with_index do |got, index|
    band_checks += 1
    want = layout.row_band(index)
    next if want == got
    differing += 1
    puts "    band #{index} DIFFERS: burl #{want} clay #{got}"
  end
  puts "    #{clay_bands.size} row bands, all exact" if differing == 0
  puts
end

def clay_rects_fetch(rects : Hash(String, Rect), label : String) : Rect
  rects[label]? || raise "clay emitted no rectangle for #{label.inspect}"
end

puts "  #{CASES.size} window/splitter combinations: #{CASES.size * 4} pane rectangles and #{band_checks} row bands checked"
puts "  rectangles differing: #{differing}"
puts "  largest delta:        #{max_delta} px"
puts

if differing == 0 && max_delta == 0.0
  puts "  GEOMETRY IS IDENTICAL."
  puts
  puts "  Every pane rectangle and every tree row band Clay computed matches"
  puts "  what burl computes by hand, at integer pixel values, across the"
  puts "  splitter's whole travel. This is the surface #206 adopts Clay for,"
  puts "  and unlike the settings panel it has a grow axis -- so the 0 here"
  puts "  is not standing on the parity coincidence #190's answer flagged."
else
  puts "  GEOMETRY DIFFERS -- see the rows marked above."
end

# ## What this does not cover, stated rather than left to be discovered
#
#   - **Degenerate windows.** burl clamps with `{..., 1}.max` in three
#     places, for a window too narrow to hold the panes. Clay clamps a
#     starved GROW to 0, not to 1, so the two disagree below roughly
#     `tree_pane_width + 210`. Neither answer is drawable and burl's
#     splitter has `max: 700` against a window that can be narrower, so
#     this is a real divergence at a size nothing renders at. It is not
#     fixed here because fixing it means picking one, which is burl's
#     call in #208.
#   - **Scrolling.** `visible_rows` bands are laid out from index 0; burl
#     offsets by `@tree_scroll.offset` before drawing. That offset selects
#     *which* rows occupy the bands, not where the bands are, so the
#     geometry is the same either way -- but this file lays out the bands,
#     not the tree.
#   - **The eight hit-tests.** The point of #206 is that they should ask
#     the layout instead of recomputing it. Clay's `Clay_PointerOver` is
#     ADR-0001's other deliberate deferral and is not bound yet, so this
#     shows the rectangles agree and says nothing about hit-testing.
