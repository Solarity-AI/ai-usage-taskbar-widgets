# AI usage widgets design

## Brief

- **Who:** a developer on a Claude, Codex or Antigravity plan with weekly and 5-hour limits.
- **When:** at a glance on the taskbar many times a day; on hover when deciding whether to start a big task.
- **Decision it helps make:** can I keep working at this pace, or will a limit run out before it resets?
- **Evidence they need:** the share of the week used, the pace of the week and of the 5-hour session, every limit
  (per-model ones too) with its reset time and its change over the last day, and the week so far as a chart.

## Direction: "Solarity widget family"

The pill and card share the Solarity taskbar widgets' look (CI, system stats, machines): a dark or light capsule on the
taskbar, a card that opens on hover. Each widget keeps the family palette and adds only its own accent.

## Layout (Windows hover card)

- **Size:** exactly 80% × 80% of the screen: the card body is round(0.8 × the width) by round(0.8 × the height) of
  the full monitor the pill is on (rcMonitor, physical pixels, half away from zero), with no minimum, never larger
  than the work area minus 16 DIP each side (80% never reaches it). The size is fixed: it does not shrink for short
  content or grow past it (1229 × 768 DIP on a 1536 × 960 monitor, 2048 × 1152 on 2560 × 1440). Sized again on every
  show and when the card moves to a monitor with another scale (`Get-CardLayout`). Its left and top edges are kept
  inside the work area.
- **Columns:** from 760 DIP wide, 2 columns 28 DIP apart: left the share used, status, the 2 pace boxes (side by side
  when the column is at least 760 DIP wide, so each box fits its label and status uncut; else one above the other) and
  the pace breakdown; right the limit rows and the burn-up chart. Narrower: 1 column, the pace breakdown only with
  *Show details*.
- **Pace breakdown:** a blank line (20 DIP, one line of its 15 DIP text) between every line, so each reads on its own.
- **Limit rows:** every limit is a row, never cut; 2 rows to a line when a column is at least 640 DIP wide.
- **No ellipsis:** at 1536 × 960 and 2560 × 1440 no text on the card is cut with "…" (`--render` lists any in
  `card-sizes.txt`).
- **Fit:** spare height goes to the chart, which grows until its column matches the other one and then fills the
  card; what is still left sits at the bottom. When the content is too tall, the pace breakdown goes first (in 2
  columns only when its own column is the taller one), then the chart shrinks (never below 90 DIP), then the chart
  goes; the verdict (share used, pace) always stays.
- Each section leads with its verdict (share used, *On pace*, the limit's share used), details after.

## Tokens

Colours are roles in `$script:Themes` in `claude-usage-widget\claude-usage-widget.ps1`; the Codex and Antigravity
scripts are generated from it by `tools/sync.ps1`.

| Role | Dark | Light |
| --- | --- | --- |
| Card background | #2A2A40 → #18182A | #FFFFFF → #EEF1F8 |
| Text / sub text | #F8FAFC / #A5ABC3 | #111827 / #5B6478 |
| OK (plenty left, on pace) | #34D399 | #047857 (chip text) |
| Warning (cutting close) | #FBBF24 | #92400E |
| Low | #FB923C | #9A3412 |
| Failed, limit reached | #F87171 | #B91C1C |

| Widget | Accent | Used for |
| --- | --- | --- |
| Claude | #D97757 | card mark, pill dot, section headers, reset marker |
| Codex | #6E7BF2 | the same |
| Antigravity | #3FB68B | the same |

- **Accent as text:** section titles use the accent mixed toward white (dark) or black (light) until it reaches 5:1
  against the card (`Get-AccentText`); a test checks all 3 accents reach 4.5:1 on both themes.
- **Section headers:** a solid band of the accent mixed into the card (18% dark, 28% light; a red-to-pink accent hue
  is turned to orange 24 degrees first, `Get-HeaderTint`), a 3-DIP accent stripe on the left, text at 4.5:1 or more.
- **Chart reset label:** above the plot, right-aligned over the reset line, never on the lines.
- **Bars:** 8 DIP, a gradient within the level colour; the share used sits in a chip tinted with the level colour.
- **Never pink or magenta** (no #F472B6, #F43F5E, rose or fuchsia), and no purple-to-blue gradients.
- **Type:** Segoe UI. Card title 20 DIP semibold (15 pt); share used 56 DIP; limit labels 16 DIP; body text at least
  14.7 DIP (11 pt); section titles 14.7 DIP semibold capitals.
- **Shape:** card radius 12, padding 22 × 16, a soft shadow; pace boxes and the chart frame radius 8, section headers 6, chips a full capsule.
- **Contrast:** text at least 4.5:1 in both themes.
- **Motion:** none.

The GNOME (`linux/`) and macOS (`macos/`) cards are separate code with their own layout; they use the same palette and
accents but not this layout.
