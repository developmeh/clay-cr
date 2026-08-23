# burl #190, criteria 2 and 3: lay out a real burl surface through Clay
# and report the pixel diff as a number.
#
# The surface is burl's **settings panel**, chosen because
# `ui/spec/render/golden/settings-open.png` already exists as a committed
# golden and because its geometry is entirely integer arithmetic over
# named constants -- so "did Clay reproduce it" has an exact answer rather
# than an approximate one.
#
#     nix develop -c crystal run examples/burl_settings_diff.cr
#
# ## What burl does today, and why this is the right surface to test
#
# From `burl/ui/src/burl_ui/app_settings.cr`:
#
#     SETTINGS_PANEL_X   = 40     SETTINGS_ROW_H     = 26
#     SETTINGS_PANEL_Y   = 60     SETTINGS_CONTROL_H = 22
#     SETTINGS_PANEL_W   = 300    SETTINGS_LABEL_W   = 150
#     SETTINGS_FORM_ROWS = 7      SETTINGS_CONTROL_W = 140
#
#     def settings_control_bounds(row)
#       checkbox = row == SAVE_ON_CLOSE || row == SPELLCHECK
#       width = checkbox ? SETTINGS_CONTROL_H : SETTINGS_CONTROL_W
#       Rectangle.new(
#         x: SETTINGS_PANEL_X + SETTINGS_LABEL_W,
#         y: SETTINGS_PANEL_Y + row * SETTINGS_ROW_H + (SETTINGS_ROW_H - SETTINGS_CONTROL_H) // 2,
#         width: width, height: SETTINGS_CONTROL_H)
#     end
#
# That method is *the* #190 bug in miniature: the same arithmetic is
# re-asserted independently in `in_settings_form?` (a bounds check written
# out longhand) and again in `settings_panel_bounds`. Nothing makes them
# agree; they agree because someone keeps them agreeing.
#
# ## What this program compares
#
# `burl_control_bounds` below is a **transcription of the method above**,
# not a call into burl -- clay-cr does not and must not depend on burl.
# The Clay side lays out the same form as nested elements and reads the
# rectangles back out of the render commands. Then every control is
# compared, exactly.

require "../src/clay_cr"

# ---------------------------------------------------------------- burl

PANEL_X   =  40
PANEL_Y   =  60
PANEL_W   = 300
ROW_H     =  26
CONTROL_H =  22
LABEL_W   = 150
CONTROL_W = 140
FORM_ROWS =   7

# Rows 4 and 6 are checkboxes, and a checkbox is square because raygui
# draws a check inside whatever box it is given -- a 140px-wide one would
# be a 140px-wide check.
CHECKBOX_ROWS = {4, 6}

ROW_NAMES = [
  "font size", "autosave", "theme", "wrap at",
  "save on close", "attach threshold", "spellcheck",
]

record Rect, x : Float64, y : Float64, w : Float64, h : Float64 do
  def to_s(io : IO) : Nil
    io << "(%7.2f, %7.2f) %7.2f x %7.2f" % [x, y, w, h]
  end
end

def burl_control_bounds(row : Int32) : Rect
  width = CHECKBOX_ROWS.includes?(row) ? CONTROL_H : CONTROL_W
  Rect.new(
    x: (PANEL_X + LABEL_W).to_f,
    y: (PANEL_Y + row * ROW_H + (ROW_H - CONTROL_H) // 2).to_f,
    w: width.to_f,
    h: CONTROL_H.to_f)
end

# ---------------------------------------------------------------- clay

# Distinct colours so a rectangle can be attributed to the element that
# produced it without relying on command order.
PANEL_COLOR   = ClayCR.color(10, 10, 10)
ROW_COLOR     = ClayCR.color(20, 20, 20)
LABEL_COLOR   = ClayCR.color(30, 30, 30)
CONTROL_COLOR = ClayCR.color(40, 40, 40)

clay_controls = [] of Rect
clay_panel = nil.as(Rect?)

ClayCR::Context.open(width: 1024, height: 768) do |context|
  # The panel's controls are boxes, not text, so nothing here should reach
  # the measure function. It is installed anyway and its call count is
  # asserted at the end: if Clay *did* measure something, the comparison
  # below would silently be about a different layout than burl's.
  measured = 0
  context.measure_text do |slice, config|
    measured += 1
    LibClay::Dimensions.new(
      width: (slice.size * config.font_size).to_f32,
      height: config.font_size.to_f32)
  end

  commands = ClayCR::RenderCommands.new(context.layout do
    # burl's panel is at an absolute (40, 60). Clay lays out from the
    # origin, so the offset is expressed as padding on a root that is
    # otherwise inert -- which is the honest translation: burl's constant
    # is an offset from the window, and this is that offset.
    ClayCR.element(ClayCR.declaration(
      id: ClayCR.id("Root"),
      layout: ClayCR.layout(
        padding: ClayCR.padding(left: PANEL_X, right: 0, top: PANEL_Y, bottom: 0),
        width: ClayCR::Sizing.fixed(1024),
        height: ClayCR::Sizing.fixed(768),
      ),
    )) do
      ClayCR.element(ClayCR.declaration(
        id: ClayCR.id("Panel"),
        layout: ClayCR.layout(
          width: ClayCR::Sizing.fixed(PANEL_W),
          height: ClayCR::Sizing.fixed(FORM_ROWS * ROW_H),
          direction: LibClay::LayoutDirection::TopToBottom,
        ),
        background_color: PANEL_COLOR,
      )) do
        FORM_ROWS.times do |row|
          # One row slot. The control is centred in it vertically, which
          # is what burl's `(ROW_H - CONTROL_H) // 2` spells out by hand.
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Row", row),
            layout: ClayCR.layout(
              width: ClayCR::Sizing.fixed(PANEL_W),
              height: ClayCR::Sizing.fixed(ROW_H),
              direction: LibClay::LayoutDirection::LeftToRight,
              child_alignment_y: LibClay::LayoutAlignmentY::Center,
            ),
            background_color: ROW_COLOR,
          )) do
            # The label column. burl draws label *text* here with its own
            # `draw_text` at a fixed x; the box is what reserves the
            # column, and its width is the only thing the control's
            # position depends on.
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("Label", row),
              layout: ClayCR.layout(
                width: ClayCR::Sizing.fixed(LABEL_W),
                height: ClayCR::Sizing.fixed(ROW_H),
              ),
              background_color: LABEL_COLOR,
            )) { }

            width = CHECKBOX_ROWS.includes?(row) ? CONTROL_H : CONTROL_W
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("Control", row),
              layout: ClayCR.layout(
                width: ClayCR::Sizing.fixed(width),
                height: ClayCR::Sizing.fixed(CONTROL_H),
              ),
              background_color: CONTROL_COLOR,
            )) { }
          end
        end
      end
    end
  end)

  commands.each do |command|
    next unless command.is_a?(ClayCR::RectangleCommand)
    rect = Rect.new(
      x: command.x.to_f, y: command.y.to_f,
      w: command.width.to_f, h: command.height.to_f)
    case command.background_color.r
    when CONTROL_COLOR.r then clay_controls << rect
    when PANEL_COLOR.r   then clay_panel = rect
    end
  end

  raise "measure function was called #{measured} times; this layout has no text" unless measured == 0
  raise "clay produced #{clay_controls.size} controls, expected #{FORM_ROWS}" unless clay_controls.size == FORM_ROWS
  raise "clay errors: #{context.errors}" if context.errors?
end

# --------------------------------------------------------------- diff

puts "burl settings panel -- Clay layout vs burl's hand-computed geometry"
puts

panel = clay_panel.not_nil!
expected_panel = Rect.new(PANEL_X.to_f, PANEL_Y.to_f, PANEL_W.to_f, (FORM_ROWS * ROW_H).to_f)
puts "  form block -- `settings_form_h`, the 7 rows. NOT the whole panel:"
puts "  the rendered panel is 226 tall, because a separate PopupMenu widget"
puts "  adds 44px below the form and is not laid out by this grid."
puts "    burl  #{expected_panel}"
puts "    clay  #{panel}"
puts

differing = 0
max_delta = 0.0

puts "  %-18s %-34s %-34s %s" % ["control", "burl", "clay", "delta"]
FORM_ROWS.times do |row|
  want = burl_control_bounds(row)
  got = clay_controls[row]

  deltas = {want.x - got.x, want.y - got.y, want.w - got.w, want.h - got.h}
  worst = deltas.map(&.abs).max
  max_delta = worst if worst > max_delta
  differing += 1 unless worst == 0.0

  note = worst == 0.0 ? "exact" : "dx %+.2f dy %+.2f dw %+.2f dh %+.2f" % deltas
  puts "  %-18s %-34s %-34s %s" % [ROW_NAMES[row], want.to_s, got.to_s, note]
end

puts
panel_exact = panel == expected_panel
puts "  form block:           #{panel_exact ? "exact" : "DIFFERS"}"
puts "  controls differing:   #{differing} of #{FORM_ROWS}"
puts "  largest delta:        #{max_delta} px"
puts

if differing == 0 && panel_exact && max_delta == 0.0
  puts "  GEOMETRY IS IDENTICAL."
  puts
  puts "  Every rectangle Clay computed matches the rectangle burl computes"
  puts "  by hand, exactly, at integer pixel values. Identical rectangles"
  puts "  handed to the same raygui calls rasterise identically, so for"
  puts "  this panel the golden pixel diff is 0 and no re-record is needed."
  puts

  # ---------------------------------------------------------------
  # Why that 0 is fragile, and what it is standing on.
  #
  # burl centres the control in its row with **integer floor division**:
  # `(ROW_H - CONTROL_H) // 2`. Clay centres with `childAlignmentY:
  # CENTER`, which is float division. Those two agree if and only if
  # `ROW_H - CONTROL_H` is even.
  #
  # It is 26 - 22 = 4. Even, so both produce exactly 2, and the diff is
  # 0. **Nobody chose that.** `CONTROL_H` is 22 because a control should
  # be shorter than its row; `ROW_H` is 26 to match the tree's rows. The
  # parity is a coincidence, and it is the only reason this number is 0.
  #
  # Verified by mutation rather than reasoned about: changing CONTROL_H
  # to 21 makes burl floor to 2 and Clay produce 2.5, and **all seven
  # controls** shift by half a pixel. Half a pixel is not nothing at
  # MAX_DIFF_PIXELS=0 -- it is a different rasterisation of every row.
  slack = ROW_H - CONTROL_H
  puts "  One caveat is load-bearing enough to print rather than bury:"
  puts
  puts "    burl centres with integer floor:  (ROW_H - CONTROL_H) // 2"
  puts "    Clay centres with float division: (ROW_H - CONTROL_H) /  2"
  puts
  puts "    ROW_H - CONTROL_H = #{ROW_H} - #{CONTROL_H} = #{slack} (#{slack.even? ? "even" : "ODD"})"
  puts
  if slack.even?
    puts "    Even, so both give exactly #{slack // 2} and the diff is 0. Nobody"
    puts "    chose that parity -- it is a coincidence, and it is the only"
    puts "    thing standing between this result and a half-pixel offset on"
    puts "    every row. Change either constant to make the difference odd"
    puts "    and all #{FORM_ROWS} controls move by 0.5px, which at"
    puts "    MAX_DIFF_PIXELS=0 re-records every golden containing this panel."
  else
    puts "    ODD -- burl floors to #{slack // 2}, Clay produces #{slack / 2.0}."
    puts "    Every control is offset by half a pixel."
  end
  puts
  puts "  Read the caveats in this file's closing comment before treating"
  puts "  that as a general result. It is a real number about a real"
  puts "  surface, and it is not a claim about all 146 goldens."
else
  puts "  GEOMETRY DIFFERS -- adopting Clay for this panel means re-recording"
  puts "  its goldens. That is burl #190's option 2, and it is a decision to"
  puts "  take knowingly rather than a bug to fix."
end

# ## The baseline this number is measured against
#
# `nix run .#verify-render` was run in burl on this machine before any of
# this: **169 of 169 scenarios pass, every one reporting `0 pixel(s)
# differ`** against the committed goldens, through Xvfb + llvmpipe. So
# the goldens reproduce byte-exactly here and a diff would be
# interpretable rather than confounded by a driver difference. That
# check matters more than it looks -- burl's own README records an Intel
# Xe machine where 256 pixels of *every* frame differed for GL reasons,
# which would have made any number produced here meaningless.
#
# The control rectangles above were also derived independently straight
# from `app_settings.cr` and burl's emitted render manifest, and agree
# with what Clay computed, row for row.
#
# ## The step that was NOT taken, and why
#
# **burl was not patched to actually render through Clay.** So this is
# not a photograph of two frames being compared; it is a proof that the
# rectangles fed to the renderer are identical, from which an identical
# frame follows. The distinction is worth keeping honest.
#
# Doing the end-to-end version means adding clay-cr to burl's `ui`
# shard, vendoring `libclay.a` into burl's flake, and linking it -- that
# is the adoption itself, not a measurement of it, and it is a decision
# for burl rather than a step in taking this number. The manifest and
# `magick compare -metric AE` are both standalone-invokable if someone
# wants to close that gap later:
#
#     magick compare -metric AE -fuzz 1% golden/settings-open.png actual.png diff.png
#
# ## What this number does and does not cover
#
# **Covers:** the control rectangles and the panel box -- which is what
# `settings_control_bounds`, `in_settings_form?` and
# `settings_panel_bounds` each recompute independently, and therefore
# exactly the geometry burl #190 is about.
#
# **Does not cover, and each of these could change the answer:**
#
#   - **Label text.** burl draws labels with its own `draw_text` at a
#     fixed x, so they are not laid out by anything. If Clay were given
#     the labels too, font measurement enters and exact integer agreement
#     becomes much less likely -- flexbox rounding will not coincidentally
#     reproduce a text baseline computed by raylib's `MeasureText`.
#   - **Open dropdowns.** `settings_panel_bounds` grows the panel by
#     `(items + 1) * (CONTROL_H + DROPDOWN_SPACING)` when a dropdown is
#     open, reading raygui's own `DROPDOWN_ITEMS_SPACING`. Three of the
#     committed settings goldens are dropdown-open states.
#   - **The other ~139 goldens.** The tree, the body editor and the
#     divider are not this panel and are not this simple.
