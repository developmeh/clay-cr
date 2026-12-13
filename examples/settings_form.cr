# A settings form, laid out by Clay and compared against the same form
# computed by hand, exactly.
#
#     crystal run examples/settings_form.cr
#
# The surface is a settings panel from a real raylib application: seven
# rows, a label column and a control column. Its geometry is entirely
# integer arithmetic over named constants, so "did Clay reproduce it" has
# an exact answer rather than an approximate one.
#
# ## The layout by hand
#
#     PANEL_X   = 40      ROW_H     = 26
#     PANEL_Y   = 60      CONTROL_H = 22
#     PANEL_W   = 300     LABEL_W   = 150
#     FORM_ROWS = 7       CONTROL_W = 140
#
#     def control_bounds(row)
#       width = checkbox?(row) ? CONTROL_H : CONTROL_W
#       Rectangle.new(
#         x: PANEL_X + LABEL_W,
#         y: PANEL_Y + row * ROW_H + (ROW_H - CONTROL_H) // 2,
#         width: width, height: CONTROL_H)
#     end
#
# That method is the hand-layout problem in miniature: the same arithmetic
# gets written out again in the form's hit-test and again in the panel's
# bounds. Nothing makes the copies agree; they agree because someone keeps
# them agreeing.
#
# ## What this program compares
#
# `hand_control_bounds` below is that method. The Clay side lays out the
# same form as nested elements and reads the rectangles back out of the
# render commands. Then every control is compared, exactly.

require "../src/clay-cr"

# ------------------------------------------------------------- by hand

PANEL_X   =  40
PANEL_Y   =  60
PANEL_W   = 300
ROW_H     =  26
CONTROL_H =  22
LABEL_W   = 150
CONTROL_W = 140
FORM_ROWS =   7

# Rows 4 and 6 are checkboxes, and a checkbox is square: a toolkit draws
# the check inside whatever box it is given, so a 140px-wide one would be
# a 140px-wide check.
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

def hand_control_bounds(row : Int32) : Rect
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
  # below would silently be about a different layout than the hand one.
  measured = 0
  context.measure_text do |slice, config|
    measured += 1
    LibClay::Dimensions.new(
      width: (slice.size * config.font_size).to_f32,
      height: config.font_size.to_f32)
  end

  commands = ClayCR::RenderCommands.new(context.layout do
    # The panel is at an absolute (40, 60). Clay lays out from the
    # origin, so the offset is expressed as padding on a root that is
    # otherwise inert -- which is the honest translation: the constant
    # is an offset from the window, and this is that offset.
    ClayCR.element(
      id: "Root",
      padding: ClayCR.padding(left: PANEL_X, right: 0, top: PANEL_Y, bottom: 0),
      width: 1024,
      height: 768,
    ) do
      ClayCR.element(
        id: "Panel",
        width: PANEL_W,
        height: FORM_ROWS * ROW_H,
        direction: :top_to_bottom,
        background: PANEL_COLOR,
      ) do
        FORM_ROWS.times do |row|
          # One row slot. The control is centred in it vertically, which
          # is what `(ROW_H - CONTROL_H) // 2` spells out by hand.
          ClayCR.element(
            id: "Row",
            index: row,
            width: PANEL_W,
            height: ROW_H,
            direction: :left_to_right,
            child_align_y: :center,
            background: ROW_COLOR,
          ) do
            # The label column. The application draws label *text* here
            # itself at a fixed x; the box is what reserves the
            # column, and its width is the only thing the control's
            # position depends on.
            ClayCR.element(
              id: "Label",
              index: row,
              width: LABEL_W,
              height: ROW_H,
              background: LABEL_COLOR,
            )

            ClayCR.element(
              id: "Control",
              index: row,
              width: CHECKBOX_ROWS.includes?(row) ? CONTROL_H : CONTROL_W,
              height: CONTROL_H,
              background: CONTROL_COLOR,
            )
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

puts "settings form -- Clay layout vs the same form computed by hand"
puts

panel = clay_panel.not_nil!
expected_panel = Rect.new(PANEL_X.to_f, PANEL_Y.to_f, PANEL_W.to_f, (FORM_ROWS * ROW_H).to_f)
puts "  form block -- the 7 rows:"
puts "    by hand  #{expected_panel}"
puts "    clay     #{panel}"
puts

differing = 0
max_delta = 0.0

puts "  %-18s %-34s %-34s %s" % ["control", "by hand", "clay", "delta"]
FORM_ROWS.times do |row|
  want = hand_control_bounds(row)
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
  puts "  Every rectangle Clay computed matches the rectangle computed by"
  puts "  hand, exactly, at integer pixel values. Identical rectangles"
  puts "  handed to the same draw calls rasterise identically, so a"
  puts "  golden-image test of this form would not see the change."
  puts

  # ---------------------------------------------------------------
  # Why that 0 is fragile, and what it is standing on.
  #
  # The hand layout centres the control in its row with **integer floor division**:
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
  # to 21 makes the hand layout floor to 2 and Clay produce 2.5, and **all
  # seven controls** shift by half a pixel. Half a pixel is not nothing to
  # a test that allows zero differing pixels -- it is a different
  # rasterisation of every row.
  slack = ROW_H - CONTROL_H
  puts "  One caveat is load-bearing enough to print rather than bury:"
  puts
  puts "    By hand, integer floor:           (ROW_H - CONTROL_H) // 2"
  puts "    Clay centres with float division: (ROW_H - CONTROL_H) /  2"
  puts
  puts "    ROW_H - CONTROL_H = #{ROW_H} - #{CONTROL_H} = #{slack} (#{slack.even? ? "even" : "ODD"})"
  puts
  if slack.even?
    puts "    Even, so both give exactly #{slack // 2} and the diff is 0. Nobody"
    puts "    chose that parity -- it is a coincidence, and it is the only"
    puts "    thing standing between this result and a half-pixel offset on"
    puts "    every row. Change either constant to make the difference odd"
    puts "    and all #{FORM_ROWS} controls move by 0.5px, which changes every"
    puts "    golden image that contains this form."
  else
    puts "    ODD -- the hand layout floors to #{slack // 2}, Clay produces #{slack / 2.0}."
    puts "    Every control is offset by half a pixel."
  end
  puts
  puts "  Read the caveats in this file's closing comment before treating"
  puts "  that as a general result. It is a real number about one"
  puts "  surface, and it is not a claim about any other."
else
  puts "  GEOMETRY DIFFERS -- moving this form to Clay would change its"
  puts "  pixels. That is a decision to take knowingly, not a bug to fix."
end

# ## What this number does and does not cover
#
# **Covers:** the control rectangles and the form block -- the geometry a
# hand layout recomputes independently in its draw code, its hit-test and
# its panel bounds.
#
# **Does not cover, and each of these could change the answer:**
#
#   - **Label text.** The labels are drawn at a fixed x, so they are not
#     laid out by anything. If Clay were given
#     the labels too, font measurement enters and exact integer agreement
#     becomes much less likely -- flexbox rounding will not coincidentally
#     reproduce a text baseline computed by raylib's `MeasureText`.
#   - **Open dropdowns.** A real panel grows when a dropdown is open, by
#     an amount the toolkit decides. That state is not laid out here.
#   - **Anything with a grow axis.** This form is all fixed sizes. See
#     `pane_row.cr` for a surface where one element takes what is left.
