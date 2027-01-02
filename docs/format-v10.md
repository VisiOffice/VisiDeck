# VisiDeck File Format v10 Design

Format v10 consolidates all pending deck-format changes into a single version bump: slide masters, layouts, and inheritance (#35, #42); multiple content placeholders (#36); master/layout/slide backgrounds and decorative art (#38, #49); headers and footers (#39); Slide Master editing (#40); PPTX master/layout import and export (#37, #41); hidden slides (#22); saved guides (#48); object locks (#50); and text inside rectangles and ellipses (#63). Later additive sub-tags (§2.1) add picture crops (#82), preset shapes (#53), alt text (#28) and text hyperlinks (#24) without a version bump.

---

## 1. Model

### 1.1 Limits (`MAX_*` constants)

| Constant | Value | Scope | Justification |
| --- | --- | --- | --- |
| `MIN_SLIDES` / `MAX_SLIDES` | `1` / `200` | Deck | Existing limit. |
| `MIN_MASTERS` / `MAX_MASTERS` | `1` / `8` | Deck | Required by #35. |
| `MIN_MASTER_LAYOUTS` / `MAX_MASTER_LAYOUTS` | `1` / `32` | Master | Required by #35 (at most 256 layouts per deck). |
| `MAX_PLACEHOLDERS` | `16` | Master / Layout / Slide | Covers title, subtitle, multi-content, picture, date, footer, slide number with bounded tables. |
| `MAX_ART_OBJECTS` | `64` | Master / Layout | Decorative shapes + text boxes per master or layout; bounds total drawn objects per slide (`64 + 64 + 216 = 344`). |
| `MAX_SLIDE_OBJECTS` | `200` | Slide | Replaces `MAX_SLIDE_SHAPES` name for shapes + text boxes per slide. |
| `MAX_LAYERS` | `216` | Slide | `MAX_SLIDE_OBJECTS + MAX_PLACEHOLDERS`. |
| `MAX_GUIDES` | `32` | Deck | Generous fixed bound for vertical + horizontal guides. |
| `MAX_TEXT_LEVELS` | `9` | Text style list | Levels 1–9 (#35, #37). |
| `MAX_FAMILIES` | `64` | Deck `Font_Table` | Raised from 32 to accommodate up to 8 masters × 2 theme fonts plus explicit run fonts; still fits in `u8` (`1..64`) and `bit_set[0..=64]`. |
| `MAX_NAME_BYTES` | `96` | Master / Layout name | Matches existing `Family_Name` (`[96]u8`). |
| `MAX_FOOTER_BYTES` | `256` | Date / Footer text | Bounded UTF-8 strings for fixed date and footer text. |
| `MAX_PICTURE_BYTES` | `25_000_000` | Asset | Existing limit. |

### 1.2 Identity & Revisions

All persistent entities in a deck share **one non-zero `u64` ID space** (`Slide_Id`, `Master_Id`, `Layout_Id`, `dagda.Object_Id`):

| Entity | ID Allocation Band | Persistent | Revision |
| --- | --- | --- | --- |
| Slides, primary title | Low upward (`1, 2, ...`, existing rule) | Yes | Deck / field |
| Primary body | High downward (`max(u64), ...`, existing rule) | Yes | Field |
| Speaker notes | Midpoint downward (`1<<63`, existing rule) | Yes | Field |
| Masters, layouts, master/layout placeholders & art | `MASTER_ID_START :: u64(1) << 44` upward | Yes | Own `dagda.Revision` |
| Shapes, text boxes, extra slide placeholders | `shape_cursor` (`1<<48` upward, existing rule) | Yes | Own `dagda.Revision` |
| Guides | Index-addressed (no `Object_Id`) | Yes | Deck revision |

Revisions, undo/redo history, authors, and observers remain transient (never saved). Every new ID allocation skips `ids_in_use`, `deleted`, `shape_ids`, and `retired_ids`.

### 1.3 Ownership by Hierarchy Level

| Level | New / Changed Fields |
| --- | --- |
| **Deck** | `masters: [dynamic]Master` (`1..8`); `fonts: Font_Table` (`MAX_FAMILIES :: 64`); `footer: Header_Footer` (deck default); `guides: [dynamic]Guide` (`0..32`); `grid_spacing: i32` (EMU, `0` = engine default); `pictures: [dynamic]Picture` (shared across masters, layouts, and slides). Legacy `deck.theme` enum is removed from storage (replaced by master colour/font schemes; `theme_hint` on `Master` preserves built-in menu checkmarks). |
| **Master** | `id: Master_Id`; `revision: dagda.Revision`; `name: Name_Text` (`<= 96` B); `theme_hint: u8` (`0..4` built-in or `255` custom); `colors: [12]dagda.Color` (opaque RGB for `dk1, lt1, dk2, lt2, accent1..6, hlink, folHlink`); `color_map: [12]Scheme_Slot` (maps logical `bg1, tx1, bg2, tx2, accent1..6, hlink, folHlink` → `Scheme_Slot`); `major_font, minor_font: u8` (indices into `deck.fonts`, `0` = engine default); `background: Background` (must be `.Solid` or `.Picture`); `title_style, body_style, other_style: Text_Style_List` (levels 1–9); `placeholders: [dynamic]Master_Placeholder` (`0..16`); `art: [dynamic]Art_Object` (`0..64`, back-to-front decorative shapes & text boxes); `layouts: [dynamic]Layout` (`1..32`). |
| **Layout** | `id: Layout_Id`; `revision: dagda.Revision`; `name: Name_Text` (`<= 96` B); `kind: Layout_Kind`; `show_master_shapes: bool` (default `true`); `has_color_map_override: bool`; `color_map_override: [12]Scheme_Slot`; `background: Background` (`.Inherit`, `.Solid`, or `.Picture`); `placeholders: [dynamic]Layout_Placeholder` (`0..16`); `art: [dynamic]Art_Object` (`0..64`, back-to-front). |
| **Slide** | `layout_id: Layout_Id` (replaces `Slide_Layout` enum); `hidden: bool` (#22); `show_master_shapes: bool` (default `true`, #38); `background: Background` (`.Inherit`, `.Solid`, or `.Picture`, #38/#49); `has_footer_override: bool`; `footer: Header_Footer` (#39); `placeholders: [dynamic]Slide_Placeholder` (`0..16`, replaces fixed `title` and `body`, #36); `notes: Field`; `shapes: [dynamic]Shape`; `boxes: [dynamic]Text_Box`; `layers: [dynamic]dagda.Object_Id` (back-to-front z-order of all slide placeholders, shapes, and text boxes). |
| **Object** | **Slide_Placeholder**: `field: Field`, `kind: Placeholder_Type`, `index: u32`, `has_rect: bool` (`false` = inherit rect), `body_props: Text_Body_Props`, `locked: bool`, `image: Image_Hash` (optional, `.Picture` only). **Text_Box**: `field: Field`, `live: bool`, `default_size: u16` (hundredths of pt, `0` = inherit), `body_props: Text_Body_Props`, `locked: bool`. **Shape**: existing geometry/line/image fields + `fill, outline: Color_Value`, `locked: bool`, `has_text: bool`, `text: Shape_Text` (only `.Rectangle` and `.Ellipse`, #63). |

### 1.4 Shared Value Types

| Type | Definition |
| --- | --- |
| `Scheme_Slot` (`u8`) | `0=Dk1, 1=Lt1, 2=Dk2, 3=Lt2, 4..9=Accent1..Accent6, 10=Hlink, 11=Fol_Hlink`. |
| `Color_Role` (`u8`) | `0=Bg1, 1=Tx1, 2=Bg2, 3=Tx2, 4..9=Accent1..Accent6, 10=Hlink, 11=Fol_Hlink`. Resolved through `color_map` → `master.colors[slot]`. |
| `Color_Value` | `kind: Color_Kind` (`0=Inherit, 1=Transparent, 2=Direct, 3=Scheme`), `role: Color_Role`, `tint: i16` (`-10000..10000` basis points: `<0` darkens toward black, `>0` lightens toward white, `0` unmodified), `rgba: dagda.Color` (for `Scheme`, `a` holds alpha). |
| `Background` | `kind: Background_Kind` (`0=Inherit, 1=Solid, 2=Picture`), `color: Color_Value` (for `Solid`, or letterbox colour for `Picture` with `Fit`), `fit: Background_Fit` (`0=Fill, 1=Fit`), `image: Image_Hash`. |
| `Placeholder_Type` (`u8`) | `0=Title, 1=Body, 2=Subtitle, 3=Object, 4=Picture, 5=Date, 6=Footer, 7=Slide_Number`. Keyed by `(kind, index: u32)`; `(kind, index)` pairs are unique within a master, layout, or slide. |
| `Layout_Kind` (`u8`) | `0=Title_and_Content, 1=Title_Slide, 2=Section_Header, 3=Blank, 4=Two_Content, 5=Comparison, 6=Title_Only, 7=Picture_With_Caption, 255=Custom`. |
| `Character` | `bits: u8` (`0=Bold, 1=Italic, 2=Underline, 3=Strikethrough`), `bits_mask: u8` (bit `k` set = explicit override; clear = inherit), `family: u8` (`0`=inherit, `1..64`=index into `deck.fonts`, `254`=`FONT_SCHEME_MAJOR`, `255`=`FONT_SCHEME_MINOR`), `size: u16` (hundredths of pt, `0`=inherit, `1..40000`), `ink: u32` (`0`=inherit, `0x01_RRGGBB`=direct RGB, `0x02_TTTT_RR`=scheme `role=RR` + `i16` tint `TTTT`), `highlight: u32` (same encoding as `ink`, #52), `char_spacing: i16` (`-10000..10000` hundredths of pt, `0`=inherit, #52). |
| `Paragraph_Style` | `mask: u8` (presence bits for `align`, `bullet`, `level`, `margin_left`, `indent`, `line_spacing`, `space_before_after`), `align: Paragraph_Align` (`0=Inherit, 1=Left, 2=Center, 3=Right, 4=Justify`), `bullet_kind: Bullet_Kind` (`0=Inherit, 1=None, 2=Char, 3..7=Numbered`), `bullet_char: rune`, `level: u8` (`0..8`), `margin_left, indent: i32` (EMU), `line_spacing: u16` (thousandths of line, `500..10000`), `space_before, space_after: u16` (hundredths of pt). |
| `Text_Body_Props` | `valign: Text_V_Align` (`0=Inherit, 1=Top, 2=Middle, 3=Bottom`), `has_insets: bool`, `insets: [4]i32` (left, top, right, bottom EMU). |
| `Text_Level_Style` | `paragraph: Paragraph_Style`, `character: Character`. `Text_Style_List :: [MAX_TEXT_LEVELS]Text_Level_Style`. |
| `Shape_Text` | `text: []u8`, `format: Formatting`, `default_size: u16` (`0`=inherit, `1..40000`), `body_props: Text_Body_Props`. Uses the owning `Shape`'s `id` and `revision`. |
| `Header_Footer` | `flags: u8` (bit 0=`SHOW_DATE`, 1=`DATE_AUTO`, 2=`SHOW_FOOTER`, 3=`SHOW_SLIDE_NUMBER`, 4=`DONT_SHOW_ON_TITLE`), `date_format: Date_Format` (`0=ISO, 1=Long, 2=Short_US, 3=Short_EU, 4=Month_Year`), `date_text: []u8`, `footer_text: []u8`. |
| `Guide` | `orientation: Guide_Orientation` (`0=Vertical, 1=Horizontal`), `position: i32` (EMU from top-left: `0..=SLIDE_WIDTH_EMU` or `0..=SLIDE_HEIGHT_EMU`). |

### 1.5 Inheritance & Resolution

Every renderer (editor, Present, thumbnails, PDF, PPTX export, hosted) consumes `deck.resolve_*` results rather than raw overrides.

**Placeholder matching**:
1. Slide placeholder → Layout placeholder: exact `(kind, index)` → unique `index` (when `index != 0`) → first matching `kind`.
2. Layout placeholder → Master placeholder: matching `kind` (`Object`/`Subtitle`/`Picture` fall back to Master `Body` for text styles).
3. Text style bucket on Master: `Title` → `title_style`; `Body`/`Subtitle`/`Object` → `body_style`; `Date`/`Footer`/`Slide_Number`/text boxes/shapes → `other_style`.

**Resolution chain (`Slide / Object → Layout → Master → Engine Default`)**:

| Property | Slide / Object | Layout | Master | Engine Fallback |
| --- | --- | --- | --- | --- |
| Color map | — | `color_map_override` (if set) | `master.color_map` | Identity (`bg1→lt1`, `tx1→dk1`, …) |
| Background | `slide.background` (`!= .Inherit`) | `layout.background` (`!= .Inherit`) | `master.background` | Solid `Bg1` |
| Background art | Drawn iff `slide.show_master_shapes` | Layout art drawn above master art | Master art drawn iff `layout.show_master_shapes && slide.show_master_shapes` | None |
| Placeholder rect | `ph.rect` (if `has_rect`) | `lph.rect` (if `has_rect`) | `mph.rect` | Default rect for `kind` |
| Body props (`valign`, `insets`) | `ph.body_props` | `lph.body_props` | `mph.body_props` | `Top` (shapes: `Middle`), standard insets |
| Paragraph style (level `L`) | `field.format.paragraphs[p]` | `lph.levels[L].paragraph` | `mph.levels[L]` → `master.*_style[L]` | `Left` (shapes: `Center`), no bullet, 1.0× |
| Character style (level `L`) | Run `Character` (non-zero / masked bits) | `lph.levels[L].character` | `mph.levels[L]` → `master.*_style[L]` | `FONT_SCHEME_MINOR` (title: `MAJOR`), 22 pt (title: 36 pt, shape: 18 pt), `Tx1`, plain |
| Header / Footer | `slide.footer` (if `has_footer_override`) | Suppressed if deck `DONT_SHOW_ON_TITLE` and `layout.kind == .Title_Slide` and no slide override | Drawn in layout/master `Date`/`Footer`/`Slide_Number` placeholders | All off |

**Compatibility roles & layout switching**:
- Primary `Title` placeholder keeps `ROLE_TITLE` (`"slide.title"`); primary `Body`/`Subtitle`/`Object` keeps `ROLE_BODY` (`"slide.body"`); additional placeholders use `ROLE_PLACEHOLDER` (`"slide.placeholder"`). `find_title`/`find_body` remain supported alongside `find_placeholders`.
- Changing a slide's layout matches existing placeholders by `(kind, index)` then `kind` (treating `Body`/`Object`/`Subtitle` as compatible content slots). Non-empty unmatched placeholders remain on the slide with their resolved rect as an override; empty unmatched placeholders are removed; new layout placeholders without a match are created empty with `has_rect = false`.
- Shape text wraps inside `rect` minus inset; for `.Ellipse`, inside the largest inscribed rectangle `(w / √2, h / √2)` centered in `rect`, minus inset.

---

## 2. Encoding

All multi-byte integers are little-endian. Encoding is byte-at-a-time and deterministic (identical bytes on native and `js_wasm32`; re-saving an unmodified deck is byte-identical).

### 2.1 Top-Level Container

```
offset  size  field
0       8     magic: "VISIDECK"
8       4     version: u32 = 10
12      4     slide_count: u32 (MIN_SLIDES..MAX_SLIDES)
16      ...   zero or more top-level sections:
                4  tag: [4]u8 (ASCII [A-Za-z0-9_])
                4  length: u32 (payload bytes)
                n  payload[length]
end-4   4     crc32: u32 (IEEE CRC-32 of bytes 0 .. end-4)
```

**Section rules & unknown-data skipping**:
- **Criticality**: `tag[0]` in `'A'..'Z'` is **critical** (unknown tag → `.Unsupported_Version`). `tag[0]` in `'a'..'z'` is **ancillary/optional** (unknown tag: verify `length <= remaining`, preserve verbatim in memory, and re-emit after known sections on save). Any other `tag` byte → `.Corrupt`.
- **Uniqueness & requirements**: Each known tag appears at most once (duplicate → `.Corrupt`). `MSTR` and `SLDS` are required (missing → `.Corrupt`). Empty optional sections (`SLSZ` when 16:9, `FONT`, `HDRF`, `gude`, `cmnt`, `ASET`) are omitted on write.
- **Canonical write order**: `SLSZ` → `FONT` → `MSTR` → `HDRF` → `SLDS` → `gude` → `cmnt` → `ASET`. Readers accept any order by indexing sections in pass 1 (framing + CRC) and validating semantically in pass 2 (`SLSZ` → `FONT` → `MSTR` → `HDRF` → `SLDS` → `gude` → `cmnt` → `ASET`).

**Per-record extension block (`Ext_Block`)**:
Every major record (`Master`, `Layout`, `Master_Placeholder`, `Layout_Placeholder`, `Slide`, `Slide_Placeholder`, `Shape`, `Text_Box`) reserves one `EXT_PRESENT` bit in its `flags: u8`. When `0`: 0 bytes. When `1`:
```
4  byte_len: u32 (must be > 0)
   entries repeated until exact byte_len consumed:
     1  sub_tag: u8 (bit 7 = 1 critical → Unsupported_Version if unknown; bit 7 = 0 non-critical, preserved verbatim on re-save; 0x00 invalid)
     2  sub_len: u16
     n  payload[sub_len]
```
Reserved non-critical object sub-tags on `Slide_Placeholder`, `Shape`, and `Text_Box` (Decision 1, #55):
- `0x01` (`OBJECT_NAME`): raw UTF-8 bytes (`sub_len` in `1..96`, valid UTF-8, no control chars `<0x20`, `0x7F`, `0xFFFE`, `0xFFFF`). Appears at most once per record.
- `0x02` (`OBJECT_HIDDEN`): 1 byte (`0` = visible, `1` = hidden; omitted on write when `0`). Appears at most once per record.

Reserved non-critical sub-tag on a `.Picture` `Shape`, including master and layout art (#82):
- `0x05` (`PICTURE_CROP`): 16 bytes, `left, top, right, bottom: i32` — how much of the original image each side of the frame cuts off, in 1/100000 of the image's width or height (the units of the .pptx source rectangle). Negative pads the image inside its frame (Fit Picture). The `rect` is the frame; the whole image lies at `x - w·left/(100000 - left - right)`, width `w·100000/(100000 - left - right)`, and likewise vertically, so the crop scales with the frame. The image bytes are kept whole, so a crop can be changed or reset later. Written only when some inset is non-zero, so decks without crops save byte-for-byte as before; at most once per record; `left + right` and `top + bottom` below `100000`, each inset at least `-4950000`; an all-zero payload, a wrong `sub_len` or a second copy is `.Corrupt`. On any other shape kind the sub-tag is unknown and kept verbatim. Readers that ignore it draw the frame filled with the whole image, as before.

Reserved non-critical sub-tag on a `.Rectangle` `Shape`, including master and layout art (#53):
- `0x06` (`SHAPE_GEOMETRY`): the shape's outline, a .pptx preset. `preset: u8` — `1` rounded rectangle, `2` triangle, `3` right arrow, `4` left arrow, `5` up arrow, `6` down arrow, `7` chevron, `8` star (5-point), `9` speech bubble — then `preset`'s adjust values as `i32`, in the .pptx preset's own units (1/100000): none for the rounded rectangle, whose corner is the record's `corner_radius`; one for the triangle (apex across the top), chevron (point depth) and star (inner radius); two for each arrow (shaft thickness, head length); three for the speech bubble (tail tip across and down from the centre, corner). `sub_len` is `1 + 4·count`. Each value lies in `±10000000`, and only the speech bubble's tail may be negative; values outside a preset's drawable range are kept as written and pinned when drawn, as .pptx readers do. Written only for presets, so decks with plain rectangles, ellipses, lines and pictures save byte-for-byte as before; at most once per record; a wrong `sub_len`, a value out of range or a second copy is `.Corrupt`. A `preset` of `0` or above `9` is unknown to this reader and kept verbatim with the shape drawn as its rectangle, so later versions can add presets. On any other shape kind the sub-tag is unknown and kept verbatim. Readers from before presets keep it verbatim and draw the shape as its (rounded) rectangle with its fill, outline and text, which stay correct; text in a preset is laid out in the preset's text rectangle, which such readers widen to the whole box.

Reserved non-critical sub-tag on a `.Picture` `Shape`, including master and layout art (#28):
- `0x08` (`PICTURE_ALT`): the picture's alt text. `flags: u8` (bit 0 decorative, other bits zero), then the description's UTF-8 bytes to the end of the payload (`0..4000` bytes, `MAX_ALT_TEXT_BYTES`; line feeds and tabs allowed, no other control characters, no `0x7F`, `0xFFFE` or `0xFFFF`). A decorative picture has no description, and a picture that is not decorative has one: decorative with text, neither, a non-zero reserved bit, invalid UTF-8 (`.Invalid_Text`) or a second copy is `.Corrupt`. Written only when the picture has alt text or is decorative, after `PICTURE_CROP`, so decks without alt text save byte-for-byte as before; files from before #28 open with no alt text. On any other shape kind the sub-tag is unknown and kept verbatim. Readers that ignore it draw the picture as before.

Reserved non-critical sub-tag on a `Shape` and a `Text_Box`, including master and layout art:
- `0x07` (`OBJECT_TRANSFORM`): the object's rotation and flips. 5 bytes: `rotation: u32`, clockwise about the centre of the record's `rect` in 1/60000 of a degree (the .pptx unit), `0..21599999`; then `flags: u8`, bit 0 flipped horizontally, bit 1 flipped vertically, other bits zero. The `rect` is the box before it turns; a flip mirrors the outline, fill and picture within the box, then the rotation turns it. Text turns with its object and is never mirrored: a vertical flip turns it a further 180°. A line's flips are its `line_ends` (which end is where), so a `.Line` record carries a rotation only. Written only when the object is turned or flipped, after `TEXT_LINKS` and before any unknown sub-tags, so upright decks save byte-for-byte as before; at most once per record; a wrong `sub_len`, a rotation out of range, a reserved flag bit, an all-zero payload, a flip on a line or a second copy is `.Corrupt`. Placeholders are drawn upright (their boxes come from the layout), so on a `Slide_Placeholder` the sub-tag is unknown and kept verbatim. Readers from before rotation keep it verbatim, re-save it with the object and draw the object upright; the format version stays 10.

Reserved non-critical sub-tag on a `Slide_Placeholder`, a `Shape` with text and a `Text_Box` on a slide (#24):
- `0x09` (`TEXT_LINKS`): the hyperlinks in the record's text. `text_crc: u32` (IEEE CRC-32 of the record's text bytes), then one or more entries to the end of the payload, each `start: u32, end: u32` (a UTF-8 byte range of the text) and `url_len: u16, url[url_len]`. Ranges are non-empty, in order, do not overlap, end on grapheme boundaries and lie in the text; two entries that touch have different URLs. A URL is `1..2048` bytes of UTF-8 (`MAX_LINK_URL_BYTES`) with no spaces or control characters, an RFC 3986 scheme and something after its colon. Any scheme is stored, so .pptx links survive a round trip, but only `http`, `https` and `mailto` links are ever opened or written as PDF link annotations. In memory a link is a character property (`Character.link`), so it stays on its characters through editing; the `Formatting` record never carries it, and a run that only carries a link is not written there. Written only for text with links, so other decks save byte-for-byte as before; at most once per record, after `PICTURE_ALT`. A malformed payload or a second copy is `.Corrupt` (`.Invalid_Text` for a URL that is not UTF-8). When `text_crc` does not match the text, a reader from before links changed the text and kept the sub-tag verbatim: the links are dropped, the text is kept, and the file is not corrupt. Readers that ignore the sub-tag show the text without links. Master and layout art, speaker notes and placeholders' prompt text take no links; there the sub-tag is unknown and kept verbatim.

Reserved non-critical sub-tag on `Slide` (#85):
- `0x03` (`SLIDE_GROUPS`): the slide's groups. `group_count: u16` (`1..200`), then `group_count` × **Slide_Group**, each parent before its children: `id: u64` (non-zero, unique in the payload), `parent: u64` (`0` = on the slide, else the `id` of a group earlier in this payload), `name: Utf8_Short`, `member_count: u16` (`0..216`), `member_count` × `object: u64` (the slide's objects lying directly in this group). Appears at most once per slide; written only when the slide has a group with a saved object in it, so files without groups are byte-for-byte unchanged. A group's place in the z-order is that of its objects, which the editor keeps adjacent in `object_count` order; renderers that ignore the sub-tag draw every object as before. Lock and hidden state live on the objects only: locking or hiding a group sets it on each object in it.
- Reading `SLIDE_GROUPS` is lenient about what a reader from before groups can leave behind when it edits the slide and writes the sub-tag back verbatim: a member not on the slide, or already in an earlier group, is ignored; a group whose ID another record uses is dropped and its children go to its parent; a group left with no object is dropped. A malformed payload (truncated, zero ID, parent not earlier, bad name, trailing bytes) is `.Corrupt` (`.Invalid_Id` for a zero ID). Group IDs share the object ID space (`shape_cursor` band) and are never reused for new objects.

Reserved non-critical sub-tag on `Slide` (#86):
- `0x04` (`SLIDE_STACKS`): the slide's stack layouts, beside `SLIDE_GROUPS`. `stack_count: u16` (`1..200`), then `stack_count` × **Slide_Stack**: `group: u64` (non-zero, once per payload), `direction: u8` (`1` row, `2` column), `align: u8` (`0` start, `1` centre, `2` end, across the stack), `flags: u8` (bit 0 the frame hugs its children's width, bit 1 their height; other bits zero), `gap: i32` and `padding: i32` (EMU, `0..` slide width), `frame: Rect` (the stack's outer rectangle, padding included; width and height `> 0`), `child_count: u16`, `child_count` × `{object: u64 (non-zero), width: u8, height: u8}` with sizes `0` auto, `1` fixed, `2` hug, `3` fill, listing only children not sized auto. Appears at most once per slide; written only when a saved group is a stack, so files without stacks are byte-for-byte unchanged. Every child's laid-out rectangle is stored as its own rectangle, so readers that ignore the sub-tag (or know nothing of groups) draw each object where the stack put it. Reading is lenient: a stack naming a group the slide does not hold, and a child entry for an object not directly in that group, are ignored; a malformed payload (truncated, zero ID, repeated group, out-of-range value, trailing bytes) is `.Corrupt` (`.Invalid_Id` for a zero ID). After a reader without stacks moves a stack's objects, the editor's next layout of that slide moves the frame with them when they all moved by the same amount, and otherwise lays them out in the frame again.

### 2.2 Common Sub-Records

| Sub-record | Byte Layout |
| --- | --- |
| `Rect` (16 B) | `x: i32, y: i32, width: i32, height: i32` (EMU). |
| `Utf8_Short` (1+n B) | `len: u8` (`0..96`), `bytes[len]` (valid UTF-8, no control chars `<0x20`, `0x7F`, `0xFFFE`, `0xFFFF`). |
| `Utf8_Long` (4+n B) | `len: u32`, `bytes[len]` (valid UTF-8). |
| `Color_Value` (8 B) | `kind: u8` (`0..3`), `role: u8` (`0..11` if Scheme else `0`), `tint: i16` (`-10000..10000` if Scheme else `0`), `r, g, b, a: u8` (`r,g,b=0` unless Direct; `a=0` if Inherit/Transparent). |
| `Background` (1 / 9 / 42 B) | `kind: u8` (`0=Inherit`: 1 B; `1=Solid`: + `Color_Value` [8 B]; `2=Picture`: + `fit: u8` [0..1] + `fill_color: Color_Value` [8 B] + `image: [32]u8`). |
| `Character` (16 B) | `bits: u8`, `bits_mask: u8`, `family: u8`, `reserved: u8` (`0`), `size: u16`, `ink: u32`, `highlight: u32`, `char_spacing: i16` (`-10000..10000`). |
| `Paragraph_Style` (1+ B) | `mask: u8` (bits 0..6; bit 7=`0`), followed in bit order by present fields: bit 0 `align: u8` (`1..4`); bit 1 `bullet_kind: u8` (`1..7`) + (`bullet_char: u32` if `bullet_kind == 2`); bit 2 `level: u8` (`0..8`); bit 3 `margin_left: i32` (`>= 0`); bit 4 `indent: i32`; bit 5 `line_spacing: u16` (`500..10000`); bit 6 `space_before: u16, space_after: u16` (`0..40000`). |
| `Text_Body_Props` (1 / 17 B) | `flags: u8` (bits 0..1=`valign` `0..3`, bit 2=`HAS_INSETS`, bits 3..7=`0`); if `HAS_INSETS`: `left, top, right, bottom: i32` (`>= 0`). |
| `Text_Style_List` (2+ B) | `present_mask: u16` (bits 0..8; bits 9..15=`0`); for each set bit `L` ascending: `level_flags: u8` (bit 0=`HAS_PARA`, bit 1=`HAS_CHAR`, bits 2..7=`0`, non-zero), optional `Paragraph_Style` (`mask != 0`), optional `Character` (non-zero). |
| `Formatting` (8+ B) | `run_count: u32`, `para_count: u32`; `run_count` × (`start: u32, end: u32, Character` [24 B]); `para_count` × (`paragraph: u32, Paragraph_Style`). Omitted entirely when parent `HAS_FORMAT == 0`. |
| `Header_Footer` (6+ B) | `flags: u8` (bits 0..4; bits 5..7=`0`), `date_format: u8` (`0..4`), `date_len: u16` (`<=256`), `date_text[date_len]`, `footer_len: u16` (`<=256`), `footer_text[footer_len]`. |

### 2.3 Top-Level Section Payloads

| Tag | Crit | Payload Layout |
| --- | --- | --- |
| `SLSZ` | Yes (opt) | `width_emu: i32, height_emu: i32` (8 B, each `914_400..51_206_400`, i.e. 1"–56"; omitted when default 16:9 `12_192_000 × 6_858_000`, Decision 1, #23). Written for 4:3 (`9_144_000 × 6_858_000`) and any other size; every rect, guide and master geometry is validated against it. Files without it open as 16:9, and a 16:9 deck saves byte-for-byte as before. Changing the size (Design > Slide Size, `set_slide_size`) is one history batch: a `.Slide_Size` change plus the `.Master`, object-group and guide changes that adapt the deck (`deck/slide_size.odin`); history is not saved. |
| `FONT` | Yes (opt) | `count: u8` (`1..64`), `default_family: u8` (`0..count`), `count` × `Utf8_Short` (unique, non-empty). |
| `MSTR` | Yes (req) | `master_count: u8` (`1..8`), `master_count` × **Master**: `id: u64`, `flags: u8` (bit 0=`EXT`), `theme_hint: u8` (`0..4` or `255`), `name: Utf8_Short`, `colors: [12][3]u8` (36 B), `color_map: [12]u8` (`0..11`), `major_font: u8`, `minor_font: u8`, `background: Background` (not Inherit), `title_style: Text_Style_List`, `body_style: Text_Style_List`, `other_style: Text_Style_List`, `ph_count: u8` (`0..16`), `ph_count` × **Master_Placeholder**, `art: Art_List`, `layout_count: u8` (`1..32`), `layout_count` × **Layout**, optional `Ext_Block`. |
| — | — | **Master_Placeholder**: `id: u64`, `kind: u8` (`0..7`), `flags: u8` (0=`LOCKED`, 1=`HAS_PROMPT`, 2=`EXT`), `index: u32`, `rect: Rect`, `body_props: Text_Body_Props`, `levels: Text_Style_List`, optional `prompt_text: Utf8_Long`, optional `Ext_Block`. |
| — | — | **Layout**: `id: u64`, `kind: u8` (`0..7` or `255`), `flags: u8` (0=`SHOW_MASTER_SHAPES`, 1=`HAS_COLOR_MAP_OVR`, 2=`EXT`), `name: Utf8_Short`, optional `color_map_override: [12]u8`, `background: Background`, `ph_count: u8` (`0..16`), `ph_count` × **Layout_Placeholder**, `art: Art_List`, optional `Ext_Block`. |
| — | — | **Layout_Placeholder**: `id: u64`, `kind: u8` (`0..7`), `flags: u8` (0=`LOCKED`, 1=`HAS_RECT`, 2=`EXT`), `index: u32`, optional `rect: Rect`, `body_props: Text_Body_Props`, `levels: Text_Style_List`, optional `Ext_Block`. |
| — | — | **Art_List**: `art_count: u8` (`0..64`), `art_count` × `Canvas_Object` (back-to-front; only `obj_tag` `1=Shape` or `2=Text_Box` allowed). |
| `HDRF` | Yes (opt) | One `Header_Footer` record (deck default). |
| `SLDS` | Yes (req) | `slide_count` × **Slide** (presentation order): `id: u64`, `layout_id: u64`, `flags: u8` (0=`HIDDEN`, 1=`SHOW_MASTER_SHAPES`, 2=`HAS_FOOTER_OVR`, 3=`HAS_NOTES_FMT`, 4=`EXT`), `background: Background`, optional `footer: Header_Footer` (bit 4 `DONT_SHOW_ON_TITLE` must be 0), `notes_id: u64`, `notes_text: Utf8_Long`, optional `notes_format: Formatting`, `object_count: u16` (`0..MAX_LAYERS`), `object_count` × **Canvas_Object** (back-to-front z-order), optional `Ext_Block`. |
| — | — | **Canvas_Object** (`obj_tag: u8`): **0 (`Slide_Placeholder`)**: `id: u64`, `kind: u8` (`0..7`), `flags: u8` (0=`LOCKED`, 1=`HAS_RECT`, 2=`HAS_FORMAT`, 3=`HAS_IMAGE`, 4=`EXT`), `index: u32`, optional `rect: Rect`, `body_props: Text_Body_Props`, optional `image: [32]u8` (`.Picture` only), `text: Utf8_Long`, optional `format: Formatting`, optional `Ext_Block`. **1 (`Shape`)**: `id: u64`, `kind: u8` (`0..3`), `flags: u8` (0=`LOCKED`, 1=`HAS_TEXT`, 2=`HAS_TEXT_FMT`, 3=`EXT`), `line_ends: u8` (`0..15` if Line else `0`), `rect: Rect`, `fill: Color_Value` (not Inherit), `outline: Color_Value` (not Inherit), `outline_width: i32` (`>=0`), `corner_radius: i32` (`>=0`), optional `image: [32]u8` (if `.Picture`), optional shape text (`default_size: u16`, `body_props: Text_Body_Props`, `text: Utf8_Long`, optional `format: Formatting`; only `.Rectangle`/`.Ellipse`), optional `Ext_Block`. **2 (`Text_Box`)**: `id: u64`, `flags: u8` (0=`LOCKED`, 1=`HAS_FORMAT`, 2=`EXT`), `rect: Rect`, `default_size: u16` (`0..40000`), `body_props: Text_Body_Props`, `text: Utf8_Long`, optional `format: Formatting`, optional `Ext_Block`. |
| `gude` | No (opt) | `grid_spacing: i32` (`0` or `12_700..1_905_000`), `guide_count: u8` (`0..32`), `guide_count` × (`orientation: u8` `0..1`, `position: i32`). |
| `cmnt` | No (opt) | Comment threads (#90). `next_id: u64` (`>= 1`; the next thread or message ID to hand out, so none is reused), `thread_count: u32` (`0..4096`), `thread_count` × **Comment_Thread**. Written only when the deck has threads or has handed out an ID; files without it have no comments. Being ancillary, readers from before comments keep it verbatim. |
| — | — | **Comment_Thread**: `id: u64` (ascending, `0 < id < next_id`), `flags: u8` (0=`RESOLVED`, 1=`ORPHANED`; others `0`), `anchor_kind: u8` (`0`=slide, `1`=object, `2`=text range), `slide: u64` (non-zero), `object: u64` (`0` iff slide anchor), `start: u32`, `end: u32` (UTF-8 byte offsets into the object's text, `start <= end`; both `0` unless a text anchor; `start == end` once the anchored text was all deleted), if `RESOLVED`: `resolved_by: Comment_Person`, `resolved_at: i64`; `message_count: u16` (`1..1000`), `message_count` × **Comment_Message**. `ORPHANED` marks a thread whose slide or object was gone when saved; it never attaches again, even to a later object with that ID. A thread whose target is missing on load is orphaned too. |
| — | — | **Comment_Message**: `id: u64` (unique among all thread and message IDs, `< next_id`), `author: Comment_Person`, `created: i64`, `edited: i64` (`0` if never edited), `text: Utf8_Long` (`1..10000` B, valid UTF-8, no `\r`). The first message is the comment; the rest are replies. Times are milliseconds since 1970-01-01 UTC. **Comment_Person**: `id_len: u8` (`0..64`), `id` (ASCII letters, digits, `-`, `_`; the stable user ID), `name_len: u16` (`0..256`), `name` (UTF-8 display name, no control characters). |
| `ASET` | Yes (opt) | Repeated until section end: `hash: [32]u8` (SHA-256), `size: u32` (`1..MAX_PICTURE_BYTES`), `bytes[size]` (PNG or JPEG). Exact 1:1 set of all hashes referenced by masters, layouts, and slides. |

### 2.4 Validation & Corrupt-Input Rejection

`parse` / `prepare_load` checks the full document before mutating any live `Deck` (atomic load):

| Condition | Error |
| --- | --- |
| Bad magic prefix | `.Not_A_Deck` |
| `version < 1` or `version > 10`; unknown critical top-level tag (`'A'..'Z'`); unknown critical `Ext_Block` `sub_tag` (`bit 7 == 1`) | `.Unsupported_Version` |
| Header, section, record, or checksum ends prematurely | `.Truncated` |
| `slide_count < MIN_SLIDES` or `> MAX_SLIDES` | `.Unsupported_Slide_Count` |
| Any ID is `0` | `.Invalid_Id` |
| Any ID repeats anywhere across masters, layouts, slides, placeholders, notes, art, shapes, or text boxes | `.Duplicate_Id` |
| Invalid UTF-8 in any text, name, prompt, or footer string | `.Invalid_Text` |
| String length exceeds `u32` (or total buffer exceeds target `max(int)`) | `.Text_Too_Long` / `.Document_Too_Large` |
| Exceeds `MAX_MASTERS`, `MAX_MASTER_LAYOUTS`, `MAX_PLACEHOLDERS`, `MAX_ART_OBJECTS`, `MAX_SLIDE_OBJECTS`, `MAX_LAYERS`, `MAX_GUIDES`, `MAX_FAMILIES`, or `MAX_PICTURE_BYTES` | `.Document_Too_Large` (or `.Corrupt` for invalid `0` master/layout count) |
| CRC-32 mismatch; trailing bytes; missing `MSTR` or `SLDS`; duplicate known section; non-zero reserved bits; out-of-range enum; `Background.Inherit` on Master; `Color_Value.Inherit` on Shape; unknown `layout_id`; duplicate `(kind, index)` placeholder; `HAS_TEXT` on Line/Picture; `HAS_TEXT_FMT` without `HAS_TEXT`; `HAS_FORMAT` with zero runs and zero paragraphs; `HAS_IMAGE` on non-Picture placeholder; `DONT_SHOW_ON_TITLE` on slide footer override; `(bits & ~bits_mask) != 0`; invalid font index (`> font_count` and `< 254`); invalid rect (non-positive or disjoint from slide); invalid/unsorted/overlapping/non-grapheme runs; invalid/unsorted paragraph indices or `mask == 0`; out-of-bounds guide position or `grid_spacing`; name `> 96` B or footer/date `> 256` B; missing, unreferenced, duplicate, hash-mismatched, or non-PNG/JPEG asset in `ASET` | `.Corrupt` |

`Picture_Check.On_Use` continues to verify CRC-32, structure, SHA-256 digests, and PNG/JPEG signatures on load, deferring full image decompression until display, save, recovery, or export. `stage_save` retains picture references for async recovery writes just as in v9, collecting hashes from masters, layouts, and slides.

---

## 3. Migration & Compatibility

### 3.1 Loading v1–v9 into v10

| Legacy Input | v10 Result |
| --- | --- |
| **Theme** (v1–v5: `Office_Light`; v6–v9: `Theme` `0..4`) | Synthesize 1 Master (`id` from `MASTER_ID_START`, skipping loaded IDs) with `theme_hint = theme`, 12-slot `colors` + `color_map` reproducing the exact legacy palette (`Bg1 == background`, `Tx1 == title`, `Tx2 == body`, `Accent1 == accent`, `Accent2 == outline`, `Accent3 == line`), `background = Solid(Scheme(Bg1))`, `title_style[0]` (`36 pt`, `FONT_SCHEME_MAJOR`, `Scheme(Tx1)`), `body_style[0..8]` (`22 pt`, `FONT_SCHEME_MINOR`, `Scheme(Tx2)`), `other_style[0..8]` (`22 pt`, `FONT_SCHEME_MINOR`, `Scheme(Tx2)`), and master placeholders `Title (0)`, `Body (1)`, `Date (10)`, `Footer (11)`, `Slide_Number (12)`. |
| **Font table** (v9) | Loaded into `deck.fonts`; master sets `major_font = minor_font = default_family` (`0` for v1–v8). |
| **Built-in layouts** | Synthesize 4 Layouts under that Master matching legacy `Slide_Layout` `0..3`: **Title and Content** (`Title (0)`, `Body (1)`, date/footer/slide-num), **Title Slide** (`Title (0)`, `Subtitle (1)` at legacy Title Slide rects), **Section Header** (`Title (0)`, `Body (1)` at legacy Section Header rects), **Blank** (`0` placeholders). |
| **Slide layout** | v1–v4 slides → `Title and Content` layout ID. v5–v9 slides → matching layout ID for stored `Slide_Layout` `0..3`. |
| **Slide title & body** | Non-Blank layouts: become `placeholders[0]` (`Title (0)`, `ROLE_TITLE`) and `placeholders[1]` (`Body (1)` or `Subtitle (1)` on Title Slide, `ROLE_BODY`), keeping exact IDs (v1 allocates body IDs via `fresh_body_id`). `has_rect = (stored_rect != layout_placeholder_rect)`, so preset-matching boxes inherit and moved boxes stay overrides (zero visual movement). Blank layout (v8–v9): non-empty title/body stay as explicit-rect placeholders (`has_rect = true`); empty ones are omitted (IDs retired if needed). |
| **Notes** | Preserved verbatim (v1–v2 allocate `notes_id` via `allocate_note_id`). |
| **Formatting** (v7–v9) | Each run maps `bits_mask = bits` (unset flags inherit), preserving `family`, `size`, and `ink` (`0x01_RRGGBB` unchanged). Each `align` maps to `Paragraph_Style{mask = ALIGN, align = Center\|Right}`. |
| **Shapes & Text Boxes** (v4–v9) | Shape RGBA fills/outlines convert to `Color_Value.Direct` (or `.Transparent` if `a == 0`), `locked = false`, `has_text = false`. Text boxes set `default_size = default_points * 100`, `locked = false`, `body_props = {}`. Explicit v8/v9 `layers` (or v1–v7 implicit order: shapes, title, body) become the slide's z-order. |
| **New v10 defaults** | `slide.background = .Inherit`, `slide.hidden = false`, `slide.show_master_shapes = true`, `slide.has_footer_override = false`, `deck.footer = {}`, `deck.guides = {}`, `deck.grid_spacing = 0`. |

### 3.2 Saving & Forward/Hosted Compatibility

- **Always write v10**: `save`, `save_into`, `save_snapshot`, and `stage_save` always serialize format v10, including synthesized masters/layouts and migrated IDs.
- **Older desktop readers (v1–v9)**: Check `version` at offset 8 before parsing records and fail cleanly with `Codec_Error.Unsupported_Version`, leaving any open deck untouched.
- **Hosted / Web reader (#15, #42)**: The repository compiles `deck/` to `js_wasm32` (`tests/codec_wasm`), with no separate JS decoder in-tree. The hosted deployment already lags the desktop format (#15); updating it to read v10 follows #15's decision and does not gate desktop v10 builds.

---

## 4. Subsystems Impact

| Subsystem | Required Behaviour for v10 Data |
| --- | --- |
| **Undo / Redo** | Per-author undo/redo with conflict checking and revision rebasing extends to: master colour/font scheme, master/layout backgrounds & `show_master_shapes`, master `txStyles`, layout add/duplicate/rename/delete (reassignment of affected slides is part of the same undo step), master/layout placeholder & art edits, slide layout change & Reset Slide, slide background (including single-step Apply to All), slide `hidden` toggle, header/footer (per-slide or single-step Apply to All), guide add/move/remove & grid spacing, object lock/unlock (single or `Object_Group`), and shape text edits (sharing the shape's `id`/`revision`; deleting/restoring a shape transfers `Shape_Text` ownership without leaks). `Slide_State` / `object_hash` covers all new slide/object fields. `collect_pictures` scans live and history/redo references across masters, layouts, slides, backgrounds, and picture placeholders. |
| **Duplicate Slide** | Copies `layout_id`, `background`, `hidden`, `show_master_shapes`, `footer` override; deep-clones all placeholders (with `has_rect`, `body_props`, `locked`, `image`), shapes (including `locked` and `Shape_Text`), text boxes (`locked`, `body_props`), and notes; allocates fresh IDs and remaps `layers` 1-to-1 in one undo step. |
| **Copy / Paste Slide** (`application/x-visideck-slide`) | `copy_slide` emits a self-contained 1-slide v10 document containing `FONT`, the slide's Master + Layout (`MSTR`), active `HDRF`, the slide (`SLDS`), and all images referenced by the slide, layout, and master (`ASET`). `paste_slide` matches `layout_id` in the destination deck (falling back by `(kind, name)` → `kind` → Blank on cross-deck paste), remaps fonts across all placeholders, boxes, shape text, and notes, copies missing images (including slide background), allocates fresh IDs, preserves `hidden`/`locked`/`background`/`footer`, and records one undoable insert. |
| **Groups** (#85) | Groups are stored in `SLIDE_GROUPS` (§2.1). Duplicate Slide, Copy / Paste Slide and Copy / Paste Objects carry a slide's groups (Paste Objects: the groups all of whose objects were copied) under fresh IDs. PPTX export writes each group as a group shape (`p:grpSp`) with its name and an identity child transform; import keeps a slide's group shapes as groups with their names on both import paths, within `Pptx_Limits`' group nesting: a group's child transform (`chOff`/`chExt` against `off`/`ext`) scales and moves its objects, nested groups compose their transforms, a flipped group mirrors its objects' places (a line in it runs the other way), and a rotated group's objects are placed upright, with a rotation note (`export/pptx_xform.odin`). Groups in master and layout art are taken apart. |
| **Stacks** (#86) | A group can be a row or column stack (`deck/stack.odin`): its children, in stacking order back to front, are placed with a gap and padding, aligned across the stack, each sized fixed, hug (text fits its box) or fill. After every change the deck lays out the stacks of the slide it touched (`stack_reflow` from `notify`); what moves is kept with that change and undone with it. Hidden children take no space; a stack holding a locked object is frozen. Stack settings are saved in `SLIDE_STACKS` (§2.1) and every child's laid-out rectangle in its own record, so PDF, PNG, the browser build and older readers need nothing new. PPTX export writes a stack as an ordinary group shape at the laid-out positions; the stack settings are not exported, so re-importing gives an ordinary group. |
| **Copy / Paste Objects** (`application/x-visideck-objects`) | `copy_objects` writes a self-contained 1-slide v10 fragment (Blank layout) holding only the selected objects in z-order: selected placeholders serialize as `Text_Box` with resolved rect/size (or `Shape.Picture` for populated picture placeholders), shapes keep `Shape_Text`, and `ASET` carries referenced images. `paste_objects` remaps fonts (including shape text), copies missing images, offsets rects within slide bounds, clears `locked = false` on pasted copies, and commits one `Object_Group`. |
| **PDF Export** | Omits slides with `hidden == true` by default (`.Empty_Deck` if none visible; opt-in `include_hidden` flag). Renders resolved background (solid or picture fill/fit), master art → layout art (honoring `show_master_shapes`), active header/footer placeholders (with 1-based slide numbers), all slide placeholders, shapes + clipped/aligned shape text (inset rect / inscribed ellipse rect), pictures, and text boxes in z-order. Collects glyphs from master/layout art, headers/footers, all placeholders, boxes, and shape text; collects images/alpha states from backgrounds and master/layout art. Never draws grid, guides, lock indicators, or empty placeholder prompts. |
| **Picture crop** (#82) | A picture's crop is stored in `PICTURE_CROP` (§2.1) as insets of its whole image, never by cutting the image. The editor, Present, thumbnails, PDF, PNG and backgrounds draw the whole image at its place clipped to the frame (and the slide). PPTX export writes the insets as the picture's `a:srcRect` (`l`, `t`, `r`, `b`, negative for padding) with the frame as its `a:xfrm`; a picture hanging off the slide is still written clipped to the slide, with the clipped part in `a:srcRect`, as before. Import reads `a:srcRect` back as a crop (the frame is the `a:xfrm`); a source rectangle that only undoes such slide-edge clipping is read as before, the picture hanging off the slide, which draws the same. Pictures have no rotation or flip in the model; a rotated or flipped picture is imported upright as before, its crop applied unrotated. |
| **Hyperlinks** (#24) | A link is `Character.link`, a URL interned in the deck's `Link_Pool`, so it follows its characters through every edit and undo; `deck.set_link` sets, retargets or removes links as one undo step, typing just after a link does not extend it, and Clear Formatting and the format painter leave links alone. Saved in `TEXT_LINKS` (§2.1), never in the `Formatting` record. PPTX export writes `a:hlinkClick r:id="rIdH…"` in the run's `a:rPr` and an external `…/relationships/hyperlink` relationship on the slide; both import paths read them, leaving out slide jumps (`action`), non-external targets and invalid URLs. PDF export underlines linked text in the theme's `hlink` colour (unless the run has its own colour) and adds `/Link` annotations with `/URI` actions for `http`, `https` and `mailto` links on slide pages; other schemes get no annotation. |
| **Alt text** (#28) | A picture's description or decorative mark is stored in `PICTURE_ALT` (§2.1) and set with `set_picture_alt` as one undo step (locked pictures included; Change Picture keeps it). PPTX export writes the description as the picture's `p:cNvPr` `descr` (line breaks as `&#10;`) and a decorative picture as the `adec:decorative val="1"` extension in the `p:cNvPr`'s `a:extLst`; both import paths read them back (decorative wins over a description; a description is trimmed, cut at 4000 bytes and loses control characters). The PDF has no structure tree, so a described picture's drawing is wrapped in a `/Span << /Alt <UTF-16BE> >> BDC … EMC` marked-content sequence and a decorative one in `/Artifact BMC … EMC`; PDFs of decks without alt text are unchanged. |
| **Preset shapes** (#53) | A preset is a `.Rectangle` with `SHAPE_GEOMETRY` (§2.1); it takes fill, outline, text, layer order, locking, grouping and undo as a rectangle does. Its outline (`deck/shape_geometry.odin`, `shape_outline`) follows the .pptx preset formulas, curves as short segments, and is drawn as a closed path by the editor, thumbnails, Present, PNG, PDF and master and layout art. Text sits in the preset's text rectangle. PPTX export writes `a:prstGeom` with the preset's name (`roundRect`, `triangle`, `rightArrow`, `leftArrow`, `upArrow`, `downArrow`, `chevron`, `star5`, `wedgeRoundRectCallout`) and its `a:avLst` adjust values (`adj` for one, `adj1`… otherwise); import reads them back on both paths, missing values taking the preset's defaults, and `wedgeRectCallout` as a speech bubble with square corners. |
| **PPTX Export & Import** | **Export**: Emits per-master `theme{i}.xml` (`clrScheme`, `fontScheme`), `slideMaster{i}.xml` (`bg`, `clrMap`, `txStyles` lvl 1–9, placeholders, art), `slideLayout{j}.xml` (`name`, `type`, `showMasterSp`, `bg`, `clrMapOvr`, placeholders, art), and `slide{k}.xml` (`show="0"` when hidden, `showMasterSp="0"`, `p:bg` override only, all placeholders omitting `<a:xfrm>`/styles when inherited, `dt`/`ftr`/`sldNum` fields, `noMove`/`noResize` locks, shape `<p:txBody>` + `anchor` valign). **Import** (`export/pptx_template.odin`, slice 11): Reads every theme (`clrScheme` in slot order, `fontScheme` major/minor Latin), master (`clrMap`, `bg`/`bgRef`, `txStyles` title/body/other lvl 1–9, placeholders, art) and layout (`cSld name`, `type` → `Layout_Kind`, `showMasterSp`, `clrMapOvr`, `bg`, placeholders, art), and each slide's layout link, resolving `schemeClr` via `clrMap` (scheme colours in slide runs are written as RGB). Slide placeholders match the layout's by `idx`, then `type`; a layout placeholder without `<a:xfrm>` takes its master's by type and gets `has_rect` only when that differs from what the model resolves. Unsupported features become the nearest equivalent and an `Import_Report` entry (`export/pptx_report.odin`) the editor shows once after opening: a gradient its first colour, a pattern its foreground, a picture-filled shape a picture, a group a group (child transforms applied to its objects), rotation upright, picture lists bullets, slide sizes outside 1"–56" stretched to 16:9 (any other `sldSz`, 4:3 included, is kept as the deck's size, #23); effects, 3-D, dashes and arrowheads are left off, and tables, charts, custom geometry and non-PNG/JPEG pictures left out. Past `MAX_MASTERS`, `MAX_MASTER_LAYOUTS`, `MAX_ART_OBJECTS`, `MAX_PLACEHOLDERS`, `MAX_FAMILIES`, `MAX_SLIDE_OBJECTS` or `MAX_SLIDES` the first ones are kept and the rest reported; slides on a dropped master use the first. A package with no master, or with the single master and layout VisiDeck's exporter writes under the theme name `VisiDeck Theme` and no art, imports on the built-in master exactly as before. Slice 12 (`export/pptx_master.odin`) keeps that test true: a deck whose single master equals `build_default_master` for its theme and font (IDs aside) takes the old single-master path unchanged; any other deck writes its own masters and layouts, each theme named after its master. Master and layout IDs share one sequence from 2147483648. Both paths write and read a run's `highlight` and strikethrough (`strike`), numbered paragraphs as `buAutoNum` (the numbers VisiDeck keeps in the text, such as `1. `, are left out of the runs and counted again on import), and a slide placeholder's or text box's own `anchor` (#52). Imported files may be hostile (#89): `Pptx_Limits` (`PPTX_LIMITS` in `export/pptx_import.odin`, or a caller's own through `import_pptx_limits`) bounds ZIP members, each XML part's bytes and tags, all XML and picture bytes read, the pixels of distinct pictures decoded, and group nesting. A file over one is refused with `Import_Report.limit` naming it; pictures over the picture budgets, and groups nested too deeply, are left out and noted. Relationships are followed only to parts inside the package. Tables, charts, diagrams, embedded objects, video and sound have notes of their own, so a preview can say it is partial. |
| **Present** | Skips slides with `hidden == true` on `Next`/`Previous`/`Home`/`End` and `Present from First Slide` (direct `<number>+Enter` may still jump to a hidden backup slide). Draws resolved background, master/layout art, active headers/footers (with slide number), all non-empty placeholders, shapes with text, pictures, and text boxes in z-order. Never draws grid, guides, lock indicators, or empty placeholder prompts. |

---

## 5. Slicing Plan

Every slice is scoped for one agent and leaves `main` compiling, tested, and shippable. **Slice 1 must land first**; it changes the format once for all features.

| Slice | Title | Issues | Depends On | Parallel With | Deliverable (Main Shippable) |
| --- | --- | --- | --- | --- | --- |
| **1** | Format v10 model, codec, migration & resolution APIs | Foundation for all 13 (#35–#42, #22, #48–#50, #63) | — | *(Sequential first)* | Full v10 wire format, v1–v9 migration, new deck/master/layout/slide/object fields, `resolve_*` APIs, updated clone/clipboard/GC/`codec_wasm` tests. **The editor keeps `Slide.title` and `Slide.body` as they are**: the codec writes them as placeholders `Title (0)` and `Body`/`Subtitle`/`Object (1)` and reads them back into those fields. Any further slide placeholders are kept in a separate list that round-trips and is copied with the slide but is not drawn or edited yet. A slide loaded with up to `MAX_PLACEHOLDERS` (16) placeholders keeps all of them intact for lossless round-trip; absent stand-in `Slide.title`/`Slide.body` fields remain unserialized until activated, and edits or layout switches that would activate a 17th placeholder are rejected with `Error.Deck_Full`. Existing UI and exporters change only as far as the new types force them to. |
| **2** | Hosted / web reader v10 support | #15, #42 | Slice 1 | 3, 4, 5, 6, 7 | Hosted viewer reads v10 via WASM and renders resolved backgrounds, master/layout art, multi-placeholders, headers/footers, and shape text. Timing follows #15's decision on desktop-to-hosted interchange; it does not gate v10. |
| **3** | Hide slides | #22 | Slice 1 | 2, 4, 5, 6, 7 | Undoable `set_slide_hidden`, Slide/context menu, thumbnail/sorter badge, Present skip, PDF omit-by-default, PPTX `show="0"` export/import. |
| **4** | Grid and movable guides | #48 | Slice 1 | 2, 3, 5, 6, 7 | Undoable deck guide & grid-spacing APIs, View & empty-slide menus, crisp 1×/1.5×/2× rendering behind selection, drag-move with position readout & drag-off delete. |
| **5** | Object locking | #50 | Slice 1 | 2, 3, 4, 6, 7 | Undoable `set_locked`, `.Object_Locked` guards on move/resize/nudge/reorder/align/distribute/fill/delete (skip locked in multi-select), Arrange & context menus, lock indicator, PPTX locks export/import. |
| **6** | Text inside rectangles and ellipses | #63 | Slice 1 | 2, 3, 4, 5, 7 | Shape text editing/formatting/valign/undo (`F2`/Enter/double-click/type/Esc), inset & inscribed-ellipse wrap, spell check & text menu, Present/thumbnails/PDF/PPTX support. |
| **7** | Resolved rendering, multiple content placeholders & layout switching | #35, #36 | Slice 1 | 2, 3, 4, 5, 6 | Replaces `Slide.title`/`Slide.body` with the slide placeholder list across the editor; editor, Present, thumbnails, PDF, and `edit_bridge` read `resolve_*` and support N placeholders per slide; dynamic Layout menu, content-preserving layout switch, Reset Slide. |
| **8** | Backgrounds & master/layout art + Format Background UI | #38, #49 | Slice 7 | 9 (and 2–6) | Draw master/layout/slide solid & picture backgrounds (fill/fit) and master/layout art behind slide content across editor/Present/thumbnails/PDF; Format Background UI, Reset Background, Apply to All, Hide Background Graphics, PPTX `p:bg`. |
| **9** | Headers and footers | #39 | Slice 7 | 8, 10, 11, 12 | Undoable per-slide & Apply-to-All header/footer APIs, Insert > Header & Footer dialog, rendering in resolved `Date`/`Footer`/`Slide_Number` placeholders across editor/Present/thumbnails/PDF/PPTX. |
| **10** | Slide Master editor view | #40 | Slice 8 | 9, 11, 12 | Master/layout edit APIs (add/duplicate/rename/delete layout with slide reassignment, insert/edit placeholders & art, apply theme to master — undoable + driver); View > Slide Master UI. |
| **11** | PPTX import of masters, layouts & themes | #37 | Slice 8 | 9, 10, 12 | Full `export/pptx_import.odin` for themes (`clrScheme`, `fontScheme`), masters, layouts, art, backgrounds, placeholder inheritance (`idx` then `type`), gradient fallback report, 3-template capture checks. |
| **12** | PPTX export of masters, layouts & themes | #41 | Slice 8 *(round-trip test needs 11)* | 9, 10, 11 | Full `export/pptx.odin` for multi-master, multi-layout, themes, `txStyles` lvl 1–9, backgrounds, art, inherited placeholders, headers/footers, 3-template round-trip checks. |

```mermaid
flowchart LR
    S1["Slice 1: Format v10 + Migration"] --> S2["Slice 2: Hosted (#15)"]
    S1 --> S3["Slice 3: Hide Slides (#22)"]
    S1 --> S4["Slice 4: Grid & Guides (#48)"]
    S1 --> S5["Slice 5: Lock Objects (#50)"]
    S1 --> S6["Slice 6: Shape Text (#63)"]
    S1 --> S7["Slice 7: Resolve + Multi-PH (#35,#36)"]
    S7 --> S8["Slice 8: Backgrounds & Art (#38,#49)"]
    S7 --> S9["Slice 9: Headers & Footers (#39)"]
    S8 --> S10["Slice 10: Master View (#40)"]
    S8 --> S11["Slice 11: PPTX Import (#37)"]
    S8 --> S12["Slice 12: PPTX Export (#41)"]
```

**Release notes**: The hosted reader already lags the desktop format (it reads v6 while the desktop writes v9), so a v10 hosted reader is scheduled by #15's decision on interchange rather than gating v10. Ship Slice 11 (#37) alongside the Slide Masters feature (#35/#38).

---

## 6. Decisions

| # | Question | Decision |
| --- | --- | --- |
| 1 | Reserve wire space in Slice 1 for #23 slide size, #52 extended text formatting, #55 object name and visibility? | **Yes.** `Paragraph_Style` and `Character` carry #52's strikethrough, justify, line spacing, space before/after and numbering; add `highlight: u32` and `char_spacing: i16` to `Character`; add an optional `SLSZ` section (`width_emu, height_emu: i32`, default 16:9) for #23; add non-critical `Ext_Block` sub-tags for #55's object name and visibility. No v11 bump needed for these. |
| 2 | Do hidden slides (#22) still count in slide numbers (#39)? | **Yes.** Slides are numbered by 1-based position in `deck.order` everywhere: rail, Present, PDF and PPTX `slidenum`. |
| 3 | Cross-deck `paste_slide`: destination layout or import the source master? | **Destination layout**, matched by `layout_id` → `(kind, name)` → `kind` → Blank, keeping slide overrides. |
| 4 | Does Reset Slide (#35) clear `slide.background`? | **No.** Reset Slide resets unlocked placeholder geometry/body overrides and `show_master_shapes = true`; Reset Background sets `slide.background = .Inherit`. |
| 5 | Grid and guide visibility (#48): stored or view state? | **View state.** `show_grid`/`show_guides` are session/app state (`show_guides` defaults on when a deck has guides); `guides` and `grid_spacing` are stored in `gude`. Toggling visibility never dirties the file. |
| 6 | Populated `Picture` placeholder (#36): placeholder image or `Shape.Picture`? | **Placeholder.** Optional `image: Image_Hash` on `Slide_Placeholder`, keeping placeholder identity, inherited geometry and Reset Slide behaviour. |
| 7 | Default text colour inside filled shapes (#63) when `ink` is inherited? | **Contrast with the fill.** `Lt1` on dark or accent fills, `Tx1` on light or transparent fills; explicit `ink` always wins. |
| 8 | Present when every slide is hidden (#22)? | **Go straight to "End of slide show".** `<number> + Enter` during a show can still jump to a hidden slide. |
