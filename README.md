[**繁體中文**](README/zh-Hant.md)｜[長沙話](README/hsn-Hant.md)｜[潮州話](README/nan-Hant-teochew.md)｜[閩南話](README/nan-Hant-hokkien.md)｜[廣東話](README/yue-Hant.md)｜[上海話](README/wuu-Hant.md)\
[**简体中文**](README/zh-Hans.md)｜[长沙话](README/hsn-Hans.md)｜[潮州话](README/nan-Hans-teochew.md)｜[闽南话](README/nan-Hans-hokkien.md)｜[广东话](README/yue-Hans.md)｜[上海话](README/wuu-Hans.md)

# Glyph Atlas

A native macOS font and alternate-glyph inspector. Type text to see every alternate glyph, contextual substitution, and ligature the font provides for it, along with the typeset result and every glyph in the font.

<img width="1424" height="1024" alt="ScreenShot" src="https://github.com/user-attachments/assets/1774da08-8079-41ac-a4a1-de0e368f32d3" />


## Requirements

- macOS 12.0 or later.

## Support

- .ttf .otf .ttc .otc .woff .woff2 .dfont
- Chinese (Mandarin, [Changsha Xiang](https://github.com/howlingFounts), [Teochew](https://github.com/Zonz-Ly), [Hok](http://ryanwuson.github.io/rime-liur)[kien](https://github.com/cathree3), Cantonese, Shanghainese), Tibetan, Uyghur, Japanese, Korean, English, German, French, Spanish, Italian, Brazilian Portuguese, Russian, Vietnamese, Thai, Arabic, Hindi, Malay, Khmer, Latin, Esperanto.

## Build

```
./build.sh
```

The default build uses the current machine's architecture. Use a flag to select an architecture or create a ZIP:

```
./build.sh -a       # arm64
./build.sh -x       # x86_64
./build.sh -u       # Universal (arm64 + x86_64)
./build.sh -z       # Current architecture + ZIP
./build.sh -u -z    # Universal + ZIP
```

## Opening the app

- If macOS blocks the app from opening, open the built-in terminal app, drag `If Won't Open Drag this into Terminal.command` into it, and press `⏎`. Then open the app.
- To choose the app's language, open System Settings → General → Language & Region. Under Applications, click the plus button, select Glyph Atlas and a language, then click Add.

## Usage

- Choose “Open…” in the menu bar or press `⌘O` to open a font directly from a Fonts folder. You can also drag a font onto the app icon or onto a window with a font already open, or set Glyph Atlas as the default app for opening font files. Recently opened items are supported.
- Open a TTC, a variable font (VF) with multiple instances, or several fonts at once to compare them in a collection. Double-click a font to open it on its own. You can even drag in a whole folder. Press `⌘D` to duplicate the current window, `⇧⌘C` to copy the fonts in it, and `⌘V` to paste them. Press `⇧⌘N` to open a new collection window with the current font.
- Think two fonts look identical? Move the pointer over a character that looks the same in both and tap the Space bar a few times. You can drag fonts around, right-click one to pin it for comparison, press `⌘S` to save a collection, or import collections from Font Book. Right-click the plus button or press and hold it for more options.
- Choose “Copy to Font Book” in the menu bar to copy the fonts in the current window to your Fonts folder. Hold `⌥` to copy them to the Fonts folder for all users.
- When you open a variable font, a variation panel appears beside the window controls. Drag it out to keep it open. Select a numeric value and use `↑`/`↓` and `⇧↑`/`⇧↓` to adjust it.
- Type one or more characters in the sidebar to see all associated glyphs. Use `⌥⏎` to insert a line break and `⇧⌥⌘V` to paste text without line breaks. Right-click and choose “Saved Text” to save the current text or quickly enter text you’ve saved before. Hold `⇧` as you choose an item to add it to the end of your text. Hold `⌥` in the menu bar to quickly delete saved text. Use `⇥` and `⇧⇥` to cycle through saved text.
- With the sidebar hidden, scroll up in Single Glyph or press the Space bar to show all glyphs associated with the current glyph. In Characters, press and hold a glyph to show all associated glyphs. Use the same keyboard shortcuts as in the sidebar to move between glyphs.
- Double-click a glyph, or select it and press `⏎`, to replace the default glyph and show its alternates. Hold `⇧` while doing this to add the glyph. Press `⌫` to delete this character from the text you have entered.
- Use `↑`/`↓` to move between glyphs, `⌥↑`/`⌥↓` or `←`/`→` to move between base glyphs, and `⌘↑`/`⌘↓` to jump to the first or last glyph in the list.
- Hover over a Unicode badge to see the character name defined by the Unicode standard. Use `⌘C` to copy all encoded characters of the selected glyph.
- Right-click to switch views, or press `⌘1` for Single Glyph, `⌘2` for Characters, or `⌘3` for Glyph Grid. Use `⌃⌘S` to show or hide the sidebar.
- Use `⌃⌘G` to toggle Navigation. When it is on, double-clicking a glyph in Characters or Glyph Grid opens it in Single Glyph. Use `⌘]` and `⌘[` to go forward and back, or use the Back button. Right-click or press and hold the Back button to show history.
- In the Characters view, click a glyph to view its alternates. Right-click or press `⌘5` to switch between horizontal and vertical writing. Text alignment and Typography are here too. The View menu in the menu bar has more options.
- In Glyph Grid, press and hold a glyph to view its information. Double-click a glyph to add it to the existing text. Right-click to find Filter by Feature. Clicking a glyph in the sidebar makes it blink in Glyph Grid.
- Use `⌘+`/`⌘−` to make text bigger or smaller, or pinch on the trackpad. In the Characters view, use `⌥⌘+`/`⌥⌘−` or a horizontal pinch to increase or decrease the margins, and `⌃⌘+`/`⌃⌘−` or a vertical pinch to increase or decrease leading. Press `⌘0` to restore the default size.
- The shadow shows the bounding box, including the glyph's width and height and the layout's line height and leading. Press `⌘4` to toggle Bounding Box.
- Dark mode is supported. Watch out when clicking a solid glyph, as it can dazzle you. You can change the glyph, bounding box shadow, and background colors under Colors in the menu bar. Choose Save Current Palette to keep your colors. Hold `⌥` to find Delete Palettes.
- Choose Use as Defaults in the menu bar to save the current view, colors, size, other preview settings, and window size. Font files you open later will use these settings. Hold `⌥` to choose Restore Default instead.

## Limitations

- The sidebar and the Glyph Grid filter use in-house `GSUB` and `AAT` parsers. They follow the font's own tables, so their results can differ from CoreText's processed results.
- Glyph names are read directly from the font's `post` and `CFF` tables by an in-house parser. It shows GID when unavailable. CID-keyed CFF fonts show their actual CID.
- Glyph width comes from CoreText's horizontal advance.
- Glyph height comes from CoreText's vertical advance when `vmtx` is present. Otherwise it uses `sTypoAscender + abs(sTypoDescender)`. If those are unavailable, or in the Characters view, it uses CoreText `ascent + descent`.
- The system TextView provides layout and metrics for the Characters view, reflecting how macOS actually typesets the text.
- Trackpad pinch gestures may occasionally get stuck due to a longstanding macOS issue. Here’s hoping Apple fixes it.
