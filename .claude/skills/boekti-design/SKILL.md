---
name: boekti-design
description: Make or change working HTML prototypes for the Design app of Boekti. Use when the user asks for a screen, mockup, wireframe, prototype, UI concept, design system or redesign, asks to change one, or wants the comments on a design worked off. Not for the code of the product itself.
---

# Boekti design

You make screens that a client could take for the running product. The user tries them in Play, comments, and you go on from there.

## 1. Start from what is there

The look of this project is in Boekti, whoever made it, with whatever tool. `boekti design list` names its designs. If there is one, `boekti design pull designs/<name> --design <id>` first, and build only from its `theme.css`, `app.js` and page Design system: no color, font, size or component beside them, and what is missing goes there first. Change what was asked and what that breaks, nothing else. When the push warns that no screen is on the page Design system, make that page first, from the styles the design has. Shared files that are missing stand in its screens as `data-boekti-from="theme.css"`: save them as files again.

Before any HTML, read what the repository has:

- **Look** (no design yet): tokens or Tailwind theme, global CSS, fonts, logo file, icon package, button, input, table and badge components, and one finished page. Take the values over exactly, and do not improve them.
- **Substance:** the schema, API types or docs of what you draw. Real entities, fields, statuses, roles, money, languages, and the words the product uses for them.

Then write for yourself, in one line each: who uses this screen, in what situation, what they decide or do there, and the one number or object that matters most. That object gets the best place and the largest size. Ask also what this trade looks at every morning, and build that as the signature of the design: for a bakery, its vans against the clock.

Nothing to take over? Choose a direction from the subject, not from habit: the materials, signs, documents and tools of that trade. Tell the user in one line, such as "Night kitchen: warm black, order-slip type, one orange for what is late", and go on without waiting.

## 2. Lay the base: the design system comes first

Every project has one, also when a single screen was asked for. One folder per design, `designs/<name>/` unless the repository has another place:

```text
theme.css      tokens, @font-face, base elements, components
app.js         icons, shared data, formatting, the shell (navigation, top bar), components, behavior
fonts/         woff2 files and their license
system-*.html  the page Design system
orders.html    one file per screen: only its own content
```

`theme.css` begins with tokens, and nothing below uses a raw value:

- **Color:** page, surface, line, text, muted text, accent with its hover, text on accent, and good, warning, bad, each with a pale background. Tint the neutrals slightly toward the accent.
- **Type, space, radius, shadow:** the scales below.

`app.js` holds the data once: people, places, products, orders. Totals are calculated from the rows, never typed. It also holds one fixed `now`, so "in 10 minutes" stays true. Format with `Intl.NumberFormat` and `Intl.DateTimeFormat` in the locale of the market.

Content is that of a real week in this business: names from the country, amounts at true prices, dates near today. Put the longest real name in from the start: it finds most faults on a phone. Give the data a story, such as one van late, one product overbooked, one customer over the limit. When a script makes many rows, take whole names from a list, keep ids unique, and read 20 of the rows.

Navigation holds everything the product has, and every item leads to a screen. Give the main ones full care; the rest can share one true but simple screen, `list.html?of=suppliers`, that draws any entity from the shared data. Never "Coming soon". Asked for one screen only, do the same and say which ones are simple.

**The page Design system** follows, before the first screen: two to five files with `<meta name="boekti-page" content="Design system">` in the head, in every size where something looks different. They use the `theme.css`, `app.js` and components of the screens, never copies, so the two cannot differ. A row of links joins the files. Show things at work, with the words and data of the product, never a list of values:

- `system-foundations`: each color as an area with name, token, use, and the value and contrast that a script takes from the token; the type scale in real sentences; spacing, radius and elevation on real parts; the icons with their names.
- `system-components`: every component of the screens in each state it can have, side by side: default, hover, focus, disabled, error, loading, empty, long text. Write `.button:hover, .button.is-hover` in the theme, so a state can stand still.
- `system-patterns`: the larger parts, complete: table, form, dialog, navigation, chart, and the status words with when each applies.
- **Rules:** the few that matter, beside what they are about, each with a right and a wrong example: "One filled button per view".

Begin with what the planned screens need. When a component is added or changed, its place here changes in the same push.

## 3. Make the first screen finished, then the others

Do the most important screen at its main size until it passes section 6. What it teaches goes into the theme and the design system. Then the other screens and sizes.

On the canvas a screen shows only its first window (sizes in section 7), so what matters is in there.

**What makes a screen look like a product**

- **Every number answers "compared to what?"** A denominator, target, earlier period or limit, with unit and period: "Fuel 9.4 l per 100 km, limit 8.5, 0.6 less than in November".
- **A badge is a judgment**, not decoration: "2 days overdue", "Within budget". Status colors mean status only, always with a word or icon. No badge where all is normal.
- **Work comes before statistics.** A list of what needs a person now, with count, reference and amount, each row leading there.
- **Clear ranks.** One title, one main object, one filled button per view. The rest steps back in size, weight and color.
- **Useful density.** A work tool shows 10 to 20 rows or 4 or 5 blocks of information in its first desktop window. A page for customers shows less, and larger.
- **One accent with a job:** the current place, the main action, the main series. Identity may have one bold surface, such as a colored sidebar; then the rest stays quiet.
- **A complete frame:** where am I, search, period or place, notifications, who is signed in.

**States.** Build the ones that happen, as values of the State option: Empty (says why and offers the first step), Loading (skeleton in the shape of the content), Error (what failed, what is kept, try again), Long text, Many rows. Roles and languages of the product become options too. Every value must change something visible.

**Behavior.** What looks clickable does something: filter, sort, search, tabs, menu, dialog, form. A form validates on submit, puts the message at the field and keeps the input. An action shows its result in the page: the row changes, the count goes down, a short message offers Undo.

**Sizes.** Design each size named, do not shrink. On a phone: navigation in a bottom bar or menu, table rows as two-line list rows, main action within reach of the thumb, dialogs as sheets, nothing scrolling sideways.

**Accessibility.** Contrast 4.5:1 for text, 3:1 for icons and the borders of controls. Real `button`, `a`, `label`, `table`, `dialog`. Visible focus. Icon buttons have an `aria-label`.

## 4. What looks generated

| Habit | Instead |
| --- | --- |
| System font or Inter because nothing was chosen | The font of the product, or one with a character you can name, checked at 28 px and in digits |
| Purple to blue gradients, glow, glass, blobs. Also cream with serif titles and terracotta, or near-black with one neon | A palette from the subject. Flat color, and depth only where something floats |
| Everything in equal white cards with a gray border | Tables and lists directly on the page, one large area beside a narrow one, a border only where a group needs it |
| All text 14 to 16 px, all semibold | Large differences: 28 next to 13. Weight 600 for few things |
| Three equal feature cards, icon on top | Show the thing itself: a real order, a price list, a comparison |
| Emoji or mixed icons, an icon at every heading | One icon set, only where it is recognized faster than the word |
| Small capitals above each heading, a colored stripe left of cards, everything centered | Leave it out. Align left on a few shared edges |
| "Welcome back! Here is what is happening" | A fact: "3 of 12 buses left late this morning" |

## 5. Craft

Values for when the product has none of its own.

- **Type:** 12, 13, 14 (body of a tool), 16 (body of a page, inputs on a phone), 20, 28; for marketing also 44 and 64. Line height 1.5 for text, 1.2 from 20 up, 1.05 from 44 up. Letter spacing -0.01em from 20 up, -0.02em from 28 up. At most two families and three weights. Running text 60 to 72 characters wide.
- **Space:** 4, 8, 12, 16, 24, 32, 48, 72. Inside a group at most half of what is between groups.
- **Shape:** controls 32 to 36 px high, 44 on a phone. Radius 6 for controls and 10 for panels, or another pair that fits; an inner radius is the outer one minus the padding. A border or a shadow, not both.
- **Tables:** rows 40 px, or 52 with two lines; padding 12; header 12 px muted, sticky. An action in every row is quiet, a word or icon without a border. Text left, numbers right with `font-variant-numeric: tabular-nums` and equal decimals. The name column takes the spare width. Hairlines between rows, no stripes and no vertical lines.
- **Icons:** 16 px in controls, 20 in navigation, stroke 1.5 to 1.75, `currentColor`. Copy paths from the package of the repository, or from `lucide-static`; do not draw them from memory. Keep them in `app.js` as inline SVG.
- **Charts:** inline SVG drawn from the data by one function in `app.js`, in real pixels so text is not stretched. 4 or 5 round ticks with unit, faint horizontal lines, dates below, bars from zero. A second thing to compare with: last period in gray, or a dashed target, labeled at the line and not in a legend. Mark and label the last point. Title says what, subtitle says unit and period. Value on hover and focus, `role="img"` with a sentence as label.
- **Motion:** 120 to 180 ms for hover and press, 200 to 250 for a panel, ease-out, only opacity and transform. Nothing moves by itself. Off under `prefers-reduced-motion`.

## 6. Look before you say done

Use the browser tool that the repository or the user names. Open the files from the folder, with the window at each size, also with options (`orders.html?state=Empty`). Take a screenshot of every screen at every size, and look at the picture:

1. Seen small, what catches the eye first? Is it the object of section 1?
2. With the logo covered, could it belong to any other product?
3. What is cut off, wrapped badly, out of line, crowded, or empty without reason?
4. Do sums, names and dates agree, within the screen and with the others?
5. Is every component of the screens on the page Design system, in all its states?
6. Click every navigation item, control and dialog. What does nothing? Any error in the console?

On a phone compare the edges of elements with the intended width, because an emulated page widens and hides what runs over; and turn the browser cache off, or you judge an old file.

Write down the five weakest things, fix them, and take new screenshots. At least one such round, more while a point still fails. No browser at hand? Read the files with the same questions, and tell the user plainly that nobody has looked yet.

## 7. Rules of the Design app

```html
<!doctype html>
<html lang="id">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Pesanan</title>
<meta name="boekti-sizes" content="desktop phone">
<meta name="boekti-option" content="Role: Owner | Cashier">
<meta name="boekti-option" content="State: Normal | Empty | Loading | Error">
<link rel="stylesheet" href="theme.css">
</head>
<body>
<main id="orders">...</main>
<script src="app.js"></script>
<script>/* this screen */</script>
</body>
</html>
```

- **Names:** the file name is the screen name in Play: `a-z`, `0-9`, `-`, `_`. Play begins at `index`, else at `sign-in` or `dashboard`.
- **Pages:** a screen without `boekti-page` is on Prototype and needs no tag. Other names, up to 40 characters, when they help: Directions to choose from, Alternatives, Flows, Archive. Names of screens are unique across all pages, at most 50 together.
- **Sizes:** desktop 1440 x 900, tablet 820 x 1180, phone 390 x 844. Name those the product is used at.
- **Options:** what changes what a screen shows in this project, in the head of each screen it matters to, under the same name. At most 8 of 20 values. Read with `new URLSearchParams(location.search).get("role")` (name in lower case, `-` for spaces); without one, show the first value. A link may set one: Try again in the error state goes to `?state=Normal`.
- **Shared files:** the push writes them into each screen, through `<link rel="stylesheet" href>`, `<script src>`, `src`, `srcset`, CSS `url()` and `<use href="icons.svg#x">` (no other `id` of that name in the screen). Not what a script builds: no icon or picture path, `import` or `fetch` in there. `defer` scripts run at the end of the body. `..` is fine inside the folder.
- **Outside addresses do not load.** Fonts: by name alone those of `boekti design fonts`, or woff2 with a free license, such as the latin file of `@fontsource-variable/<name>`, license beside it. A screen ends at 900 KB: keep fonts below 200 KB, pictures small.
- **The frame** has no storage, cookies, network, downloads, new tabs, `alert` or `confirm`; storage throws an error. Use `<dialog>` and messages in the page.
- **Links:** `href="order.html?id=1042"`, a form `action`, or `location.href`. The next screen looks the id up in the shared data. What the user changed is gone there, so a flow that needs it sends it along: `orders.html?paid=1042`.
- **Comments** hold on to elements: give the main parts an `id` and keep it when you change them.
- No real password, key or customer data.

Then:

- `boekti design push <folder>` when the design system stands (then with `--title "Name"`), and after each finished screen and step; its warnings name missing files and dead links. When a screen was changed in Boekti since, pull before you push.
- Link the design to its ticket.
- **Comments:** Boekti's tool `read` with the design id gives the open threads. Change the files, look again, push, and answer each with `comment` (`item` the design, `reply_to` the thread) saying what changed. A person resolves them. Without Boekti's tools, say so.
- Tell the user the direction, the screens and options, what you assumed, and what you did not check.
