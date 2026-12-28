# WordHippo Lookup

**WordHippo Lookup** is a small native macOS menu-bar app for looking up words without leaving what you're writing.

Select a word in Bear (or any editor) → **right-click ▸ Services ▸ WordHippo** (or press **⌃⌥H**) → a compact, always-on-top panel shows WordHippo's synonyms, antonyms, meaning, rhymes and sentences. **Right-click any word in the panel ▸ "Replace with …"** and it is pasted over your selection.

If the selection is a **person or organization name** (e.g. *Jay Bhattacharya*, *Heritage Foundation*), the panel opens on a **Who?** tab instead, which gathers public info from Wikipedia, Wikidata, OpenFEC, ProPublica Nonprofit Explorer, news feeds and more. Name detection runs on-device (Apple NaturalLanguage); there are no AI / LLM calls.

It's written in Swift / AppKit with one WKWebView, runs as a menu-bar agent (no Dock icon), and is built with plain `swiftc` (no Xcode project).

- **Universal binary:** one download runs natively on both **Intel** and **Apple Silicon** Macs
- **Requires:** macOS 12 (Monterey) or later
- **v1.4:** offline **Quotes** (Bartlett) and **Lore** (Brewer / Bulfinch / Aesop) plus a background-fetched **Wikiquote** tab
- **v1.5:** background-fetched **Etymology** tab for single dictionary words (English Wiktionary). If WordHippo answers with a browser check, the panel says so, opens the check window once, and shows Datamuse / Wiktionary fallbacks in the meantime.
- **v1.5.1:** the WordHippo check window opens automatically above the lookup panel, and the gate bar is easier to see.
- **v1.5.2:** the check window no longer combines `canJoinAllSpaces` with `moveToActiveSpace`, which crashed AppKit when the window opened.
- **v1.5.3:** WordHippo lookups use the same WebKit session as the Turnstile check, so a passed check is reused on the next word.
- **v1.5.4:** WordHippo lookups load as normal top-level page navigations, not script `fetch()` calls from `/robots.txt`.

---

## Install from GitHub Releases (recommended)

1. Download **`WordHippo-Lookup-<version>-universal.zip`** from the [latest release](https://github.com/jchilders98/wordhippo-lookup/releases/latest) (or directly: <https://github.com/jchilders98/wordhippo-lookup/releases/latest/download/WordHippo-Lookup-1.4.0-universal.zip> for v1.4.0).
2. Unzip it and move **`WordHippo Lookup.app`** into `/Applications` (or `~/Applications`).
3. The app is ad-hoc signed (not notarized by Apple), so on first launch macOS may say it can't be opened. Either:
   - open **System Settings ▸ Privacy & Security**, scroll down and click **Open Anyway**, then confirm; **or**
   - run in Terminal:
     ```bash
     xattr -dr com.apple.quarantine "/Applications/WordHippo Lookup.app"
     ```
   Then open the app. A **book icon** appears in the menu bar.
4. **Enable the Services item:** *System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Services ▸ Text ▸ tick "WordHippo"*. If it still doesn't show up, log out and back in once.
5. **Allow replacing words (optional):** pasting a replacement over your selection needs the Accessibility permission: *System Settings ▸ Privacy & Security ▸ Accessibility* (on newer macOS the page may be named *Device Control and Data Access* or *System & App Protection Override*). Add `WordHippo Lookup` with **+** if it isn't listed, and turn it on. Lookups work without this; without it, Replace copies the word and tells you to press ⌘V.
6. **Optional:** menu-bar book icon ▸ **Open at Login**.

To update later, quit WordHippo Lookup (menu-bar icon ▸ Quit), replace the app with the newer release, and open it again. If replacing stops working after an update, toggle the Accessibility permission off and on.

---

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/jchilders98/wordhippo-lookup.git
cd wordhippo-lookup

# Universal (Apple Silicon arm64 + Intel x86_64):
./build-universal.sh            # -> ./staging-universal/WordHippo Lookup.app

# Native build for this Mac only:
./build.sh                      # -> ./staging/WordHippo Lookup.app

# Build, install to ~/Applications, register the Services entry and launch:
./install.sh                    # add --login-item to start at login
./uninstall.sh                  # removes the app, its cache and preferences
```

You can also build a universal binary by hand: compile each slice with `-target arm64-apple-macos12.0` and `-target x86_64-apple-macos12.0`, then join them with `lipo -create`. `build-universal.sh` does exactly that and ad-hoc signs the result.

To package a release zip:

```bash
./build-universal.sh
cd staging-universal && ditto -c -k --keepParent "WordHippo Lookup.app" ../WordHippo-Lookup-1.5.4-universal.zip
```

### Reference library (`reference.sqlite`)

Quotes and Lore are served from a read-only SQLite/FTS5 database bundled at `Contents/Resources/reference.sqlite`. The generated file is **not committed**:

- Uncompressed ≈ 25 MB, gzip ≈ 9 MB — too large for this small source repo (history is ~0.5 MB).
- `Resources/reference.sqlite` is gitignored.
- `./build.sh` and `./build-universal.sh` run `python3 tools/build_reference.py` automatically when the DB is missing, then copy it into the app bundle.
- First ETL run downloads the public-domain texts into `tools/.cache/` (also gitignored) and needs network; later rebuilds are offline.

```bash
python3 tools/build_reference.py          # -> Resources/reference.sqlite
python3 tools/build_reference.py --verify-only
```

## Tests

```bash
./run-tests.sh
```

Compiles the Foundation-only core (`Sources/Core`) with `Tests/CoreTests` and runs it against saved WordHippo pages in `fixtures/`, plus FTS5 / Wikiquote / history tests. Then runs `Tests/test_build_reference.py` (parser + FTS checks on small fixtures).

## Layout

```
Sources/Core/     Foundation-only, unit-tested: models, word/slug helpers, incremental byte parser, result cache,
                  FTS5 reference store, Wikiquote parser/cache, history routing, WordHippo client
Sources/App/      AppKit: menu bar, Services provider, hot key, panel, WKWebView results, replacer,
                  "Who is this?" name detection and lookups, WebKit WordHippo fetcher, Wikiquote and Wiktionary clients
Resources/        Info.plist.in (NSServices entry, LSUIElement); generated reference.sqlite (gitignored)
tools/            build_reference.py ETL for the offline Quotes / Lore library
build.sh          native build
build-universal.sh  arm64 + x86_64 universal build
install.sh / uninstall.sh / run-tests.sh
Tests/ fixtures/  core tests and saved WordHippo pages
```

The sections below are the detailed design and usage notes.

---

# WordHippo Lookup

Select a word in Bear (or any editor) → **right-click ▸ Services ▸ WordHippo** (or **⌃⌥H**) → a tight, always-on-top
panel shows WordHippo's synonyms / antonyms / meaning / rhymes / sentences.
**Right-click any word in the panel ▸ "Replace with …"** and it is pasted over your selection.

Native macOS app (Swift / AppKit + one WKWebView), menu-bar agent (`LSUIElement`), no Xcode project — built with `swiftc`.

---

## Install (on the Mac)

```bash
cd /path/to/wordhippo-app && ./install.sh            # add --login-item to start at login
```

Builds with `swiftc` (needs the Xcode Command Line Tools: `xcode-select --install`), installs to
`~/Applications/WordHippo Lookup.app`, ad-hoc code-signs it, registers it with Launch Services and the Services menu
(`pbs -update`) and launches it. Nothing is written to `~/Desktop`. `./uninstall.sh` removes it.

**First run**
1. **Replacing a word needs a system permission.** Lookups work without it. The permission used to be called
   *Privacy & Security ▸ Accessibility*; the visible name depends on the macOS version:
   - macOS 12–26: *System Settings ▸ Privacy & Security ▸ Accessibility*
   - macOS 27.0–27.2: *… ▸ Device Control and Data Access*
   - macOS 27.3+: *… ▸ System & App Protection Override*  *(this is the old Accessibility permission)*
   On 27.3 there is still a separate *Accessibility* list, but it only shows designated assistive apps (VoiceOver-style)
   and will look empty — that is the wrong page. If WordHippo Lookup isn’t listed on the correct page, click **+** and
   add `~/Applications/WordHippo Lookup.app`, then turn it on. The panel shows a banner with an **Open Settings** button
   until this is granted. Until then, right-click ▸ Replace copies the word and tells you to press ⌘V.
2. If **WordHippo** is not in the Services submenu: *System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Services ▸ Text ▸
   tick "WordHippo"*, then log out/in once so apps refresh their Services list. `install.sh` also writes the enabled
   flag into `pbs` `NSServicesStatus`.

> Ad-hoc signatures change on every rebuild, which can make macOS forget the permission. If replacing stops after a
> re-install, toggle the app off/on (or remove it and add it again with +) — or create a free local "Code Signing"
> certificate in Keychain Access ▸ Certificate Assistant and install with `./install.sh --identity "My Cert Name"` so
> the grant sticks.

---

## Who is this? (v1.3)

Select a **person or organization name** (e.g. *Jay Bhattacharya*, *Heritage Foundation*, *CDC*) and the panel opens on a
**Who?** tab instead of WordHippo. The WordHippo tabs stay one click away (the toggle); **Who?** switches back.
No AI / LLM / token calls: detection is on-device (Apple NaturalLanguage `NLTagger` `.nameType` + a capitalization rule +
the system spelling dictionary, so "Happy" or "However" at a sentence start stay WordHippo lookups). Menu bar ▸
*Detect Names (Who Is This?)* turns it off.

Leading articles and trailing possessives are stripped before detection, so *the New York Times* and
*The Washington Post's* resolve to the newspaper. Names the on-device tagger misses (e.g. *Plato*,
which the spelling dictionary treats as an ordinary word) get a fast Wikidata search in parallel with
the WordHippo fetch. If the top tight match is a human (Q5) or an organization (newspaper, company,
nonprofit, agency, university, think tank, party, …) the panel switches to **Who?**; places
(*New York*) and word senses (*Happy*, *However*) stay on WordHippo, with no delay to ordinary lookups.

Sections stream in as each source answers (all free, all cached on disk — `~/Library/Caches/com.jeffchilders.wordhippolookup/who`):

| Section | Source | Notes |
|---|---|---|
| Who | Wikipedia REST search + page summary | photo, description, extract; "Not the right one?" / disambiguation picks |
| Affiliations | Wikidata claims + labels | party, ideology / political alignment (only where Wikidata states it), occupation, positions held (years), employer, member of, affiliation, educated at, founders, chair/CEO, HQ, revenue. Each value: click = "Who is this?" drill-down, ↗ = Wikidata |
| Political money | OpenFEC `schedules/schedule_a` (individual contributions, 2016+ cycles) | strict first+last name filter, grouped by employer/state so same-name donors stay apart; totals by party (ActBlue/WinRed earmarks labelled), top recipients, 3 recent gifts → FEC image PDF |
| Employee giving (orgs) | OpenFEC by `contributor_employer` | employees' giving, not the organization's |
| Nonprofit filings (orgs) | ProPublica Nonprofit Explorer | EIN from Wikidata when present (else name search + choices), revenue/expenses/assets for the last 3 Form 990s with PDF links |
| Media appearances | Google News RSS + Bing News RSS + GDELT DOC 2.0 (90 days) | exact-phrase, de-duplicated, count by outlet + 25 latest headlines; an org's own site is left out. GDELT is often overloaded → 9 s timeout, skipped silently |
| More sources | InfluenceWatch, AllSides, OpenSecrets, Ballotpedia | direct profile links when Wikidata has the identifier, otherwise clearly labelled "Search …" links |

**Ideology is never inferred** — the panel shows only what a source states and says so when Wikidata states nothing.

**FEC key:** the shared `DEMO_KEY` allows only a few lookups per hour. Get a free key at <https://api.data.gov/signup/>
(1,000/hour) and paste it in menu bar ▸ *FEC API Key…* (stored in the app's preferences). FEC's name search can take
15–30 s for some names; results are cached for 3 days.

## Replace targeting (v1.3 fix)

Right-click ▸ Replace used to take the word from a cached *hover* value that the page only updates on `mouseover`.
When the list scrolled, streamed in more chips, expanded "more ❯", or swapped results under a stationary pointer,
that value still named the previously hovered chip → the wrong word was offered/replaced. The right-click now always
hit-tests the page at the click point (`document.elementFromPoint`). On the target side, the looked-up word's range is
remembered at lookup time; before replacing, the app checks the target's selection is still that word, re-selects the
original range if the caret moved (`kAXStringForRangeParameterizedAttribute`), and otherwise refuses to overwrite and
just copies the word (toast: "… is no longer selected — copied …, press ⌘V").

---

## Design

```
 Bear / any Cocoa editor                         WordHippo Lookup.app  (menu-bar agent, no Dock icon)
┌──────────────────────┐   Services menu    ┌───────────────────────────────────────────────────────┐
│ selected: "happy"    │ ── NSStringPboard ─▶ AppDelegate.lookupWord(_:userData:error:)               │
│                      │   (or ⌃⌥H: AX      │      │ records target app (frontmost, not us)         │
│                      │    selection / ⌘C) │      ▼                                                │
│                      │                    │ PanelController.present(selection:)                   │
│                      │                    │      │ 1. show NSPanel + word title at once           │
│                      │                    │      │ 2. cache hit? render instantly                 │
│                      │                    │      ▼                                                │
│                      │                    │ WordHippoClient (URLSession data delegate)            │
│                      │                    │      │ chunks ─▶ ResultStreamParser (bytes, incremental)│
│                      │                    │      │ events ─▶ main queue ─▶ 16 ms batcher          │
│                      │                    │      ▼                                                │
│                      │                    │ ResultsView: WKWebView on a LOCAL template page       │
│                      │                    │   WH.apply([...]) appends word chips as they arrive   │
│                      │                    │      │ right-click word ─▶ WKScriptMessage "menu"     │
│                      │                    │      ▼                                                │
│  "joyful" replaces   │ ◀── AX set-text or │ NSMenu: Replace / Copy / Look up / Open on web        │
│  the selection       │    ⌘V / or copy    │      Replacer: AX set selected text, else ⌘V;         │
└──────────────────────┘                    │      if no permission, copy + “press ⌘V” toast        │
                                            └───────────────────────────────────────────────────────┘
```

**Why the panel doesn't load wordhippo.com's page:** the page is 250 KB–1.2 MB with ads (Snigel, Blockthrough), a ~200 KB
inline stylesheet/menu preamble and tracking. Instead the app streams the HTML, extracts just the word lists natively, and
renders them into its own small local page (`ResultsHTML.swift`). Result: no ads, no third-party scripts, system fonts,
dark-mode aware, exact control over clicks and right-clicks, and it can show results before the download completes.

### Progressive ("streaming") rendering

Design requirement: *display should begin before results are fully loaded.*

| Moment | What the user sees |
|---|---|
| ⌃⌥H / Services click | Panel appears **immediately** with the word in the title and a shimmering skeleton. The WKWebView and the HTTPS connection are pre-warmed at launch, so nothing waits on setup. |
| Cache hit (same word+tab seen before, kept on disk) | Full results rendered **instantly**; a background refresh runs silently and only swaps the content (scroll position kept) if wordhippo's data changed. |
| First network chunk(s) containing words | `URLSessionDataDelegate.didReceive data` feeds raw bytes into `ResultStreamParser`. As soon as the first complete `<div class="wb"><a …>word</a></div>` is in the buffer it is emitted — one chip at a time, not per group — and appended to the page (batched every ~16 ms). The first synonyms appear after ~45 KB of gzip (the page's first ~200 KB uncompressed is CSS/menus that the parser skips). |
| Rest of the page | Sections, sense descriptions, examples, further chips keep streaming in. "more ❯" chips hold WordHippo's secondary words (and anything past 150 chips); they expand locally. |
| Rhymes | WordHippo ships ~7,700 words ×2 (every syllable filter duplicated). The parser stops at 500 words / the first hidden syllable block and **cancels the request**, saving most of the 1.2 MB. |

Parser notes (`Sources/Core/StreamParser.swift`): works on bytes (no UTF-8 split problems), caches marker positions so each byte is
scanned a bounded number of times, tolerates chunk boundaries anywhere (tested with 1-byte chunks), and ignores everything
before `id="titleHeader"`. Verified identical output for chunk sizes 1, 7, 1500, 16384, 65536 and whole-file.

### Panel behaviour

* `NSPanel`, `.borderless + .nonactivatingPanel`, level `.floating`, joins all Spaces, allowed over full-screen apps,
  `canBecomeKey = false` — **it never steals focus**, so Bear keeps its caret/selection and ⌘V lands in the right place.
* Rounded, vibrancy (`NSVisualEffectView .popover`), 420×520 default, resizable by the bottom-right grip. Position and size are remembered.
* Header: red **×** closes, yellow **–** (or double-click the header) collapses to a **mini pill** showing the word; click the pill to expand (drag it anywhere). Header and pill are draggable.
* Tabs: two fixed full-width rows with no horizontal scrolling — WordHippo (`Synonyms` · `Antonyms` · `Meaning` · `Rhymes` · `Sentences`, plus `Who?` when shown) and reference (`Quotes` · `Phrase & Fable` · `Wikiquote`). Every tab stays visible and clickable down to the 300 pt minimum. Last **WordHippo** tab is remembered; a new hotkey lookup always opens on WordHippo (or Who?), never on Quotes / Phrase & Fable / Wikiquote.
* Left-click a word = look it up inside the panel. **‹** / **›** in the header walk **back and forward** through lookup history
  (a forward stack is kept until you look up a new word). The same navigation also works with:
  - a two-finger trackpad swipe left/right (Safari-style: swipe right = back) when “Swipe between pages” is set to two fingers
  - a three-finger swipe
  - mouse back / forward buttons
  Vertical scrolling of the word list is unchanged. A short slide animation plays on back/forward.
* **Right-click a word** (or **⌃-click**):  `Replace with “Joyful”` (case adapted to your selection: *Happy→Joyful*, *HAPPY→JOYFUL*, *happy→joyful*),
  `Replace with “joyful” (as listed)` when different, `Copy`, `Look up`, `Open on WordHippo.com`.
  **⌥-click** a word replaces immediately (fallback if you can't right-click). The panel never becomes the key window,
  so ⌘V and Bear's selection are never disturbed (that is also why ⌘[ / ⌘] aren't supported).
  Replacement edits Bear through Accessibility (per-app grant is enough); otherwise it pastes with ⌘V. The word is always left on the clipboard.
  Diagnostics: `~/Library/Logs/WordHippoLookup.log`.
* Replace (when the permission above is granted) prefers writing the focused field’s selected text via Accessibility; if that
  isn’t possible it pastes with ⌘V (re-activates the original app first, then restores your clipboard after ~0.7 s).
  By default it **re-selects the pasted word** (⇧← × n) so you can try another synonym (toggle in the menu-bar menu).
  If the permission is missing, the word is copied instead and the panel says “Copied — press ⌘V”.

### Menu-bar menu
Look Up Selection ⌃⌥H · Show Panel · Re-select Word After Replacing · Open at Login · Open Permission Settings… · Clear Cache · Quit.

---

## Verified WordHippo URL patterns / DOM (checked against live pages, Dec 2026)

All return HTTP 200 for words and phrases (`up_to_snuff`); unknown words return 200 with an empty list (shown as "No results").

| Tab | URL | What the parser keys on |
|---|---|---|
| Synonyms | `https://www.wordhippo.com/what-is/another-word-for/<word>.html` | `div.wordtype` (part of speech) · `div.tabdesc` (sense) · `div.relatedwords > div.wb > a` (words; relative `href="joyful.html"`) · `div.tabexample` · `id="wd-…"` on the `.wb` = secondary words behind "more ❯" |
| Antonyms | `…/what-is/the-opposite-of/<word>.html` | same structure as synonyms |
| Meaning | `…/what-is/the-meaning-of-the-word/<word>.html` | `div.defv2wordtype` · `ol.topleveldefinition > li` with `<a href="/what-is/the-meaning-of-the-word/<w>.html">` cross-links |
| Rhymes | `…/what-is/words-that-rhyme-with/<word>.html` | `div.wordtype#divwordtype0` + `div.relatedwords#divsyllable0 > div.wb`; later `#divwordtypeN style="display:none"` = duplicates (stop) |
| Sentences | `…/what-is/sentences-with-the-word/<word>.html` | `td#exv2st<id>` (sentence, `<b>` marks the word) |

Slug rule: lowercase, spaces → `_`, percent-encoded. Content starts after `id="titleHeader"`; it ends at `id="recommendedwords"`, `id="searchagaincontainer"` or `id="fictishpromo"`.
There is no "Similar" page on WordHippo; **Sentences** takes that tab slot (the site also has Pronunciations/Translations/Word Forms; easy to add as tabs).

If wordhippo changes markup the failure mode is "No results" in the panel; fix the marker strings in `StreamParser.swift` (then `./run-tests.sh`).

---

## Layout

```
Sources/Core/     Foundation-only, unit-tested on Linux + macOS
  Models.swift        LookupTab, ResultEvent (Codable)
  WordUtil.swift      selection→word, slug/URL, case matching, entity decode, HTML sanitize
  StreamParser.swift  incremental byte parser
  ResultCache.swift   in-memory + ~/Library/Caches/com.jeffchilders.wordhippolookup/results-v1.json (150 entries)
  ReferenceModels.swift / ReferenceQuery.swift / SQLiteReferenceStore.swift
                      Quotes & Lore FTS5 (opened lazily on first Quotes/Lore click)
  WikiquoteParser.swift / WikiquoteResolver.swift / WikiquoteCache.swift / HistoryRouting.swift
Sources/App/      AppKit
  main.swift, AppDelegate.swift   menu bar, Services provider, hot key, permission flow
  NameDetector.swift, WhoLookup.swift, WhoHTTP.swift   "Who is this?" detection, sources, TTL cache
  PanelController.swift, PanelViews.swift   floating panel, drag/resize/mini pill, lookup flow
  ResultsView.swift, ResultsHTML.swift      WKWebView host + local template (CSS/JS), 16 ms batching
  WordHippoClient.swift           URLSession streaming delegate, prewarm, early cancel
  WikiquoteClient.swift           background Wikiquote fetch + cache (started at present())
  Replacer.swift, HotKey.swift, Settings.swift
Resources/Info.plist.in   NSServices entry, LSUIElement
Resources/reference.sqlite  generated, gitignored; bundled into the .app
tools/build_reference.py    public-domain ETL (Gutenberg + Internet Archive)
build.sh  install.sh  uninstall.sh  run-tests.sh   Tests/CoreTests/  fixtures/
```

## Limitations
* Services appears under **right-click ▸ Services** (bottom of the menu) in AppKit apps — Bear, Notes, TextEdit, Mail, Pages, Xcode, Safari… Electron/Chrome apps (VS Code, Slack, Obsidian, Chrome) often don't expose Services — use **⌃⌥H** there (reads the selection via Accessibility, falls back to ⌘C).
* The service is send-only on purpose so it also appears in read-only text. Replacement is by paste, so it needs Accessibility, and only works where the original selection is editable.
* Replacing keeps working only while the original text is still selected in the target app; if you move the caret, re-invoke the lookup.
* The panel parses WordHippo's HTML; markup changes will need a marker update. Personal use only — respect WordHippo's terms; results are cached to keep requests low.
* Requires macOS 12+. "Open at Login" in the menu needs macOS 13+ (install.sh `--login-item` works on 12).

## Etymology, Quotes, Phrase & Fable & Wikiquote (v1.5)

After a lookup the tab strip also offers **Etymology**, **Quotes**, **Phrase & Fable**, and **Wikiquote**. Etymology is shown for a single dictionary word and hidden for multi-word phrases.

| Tab | Source | When it loads |
|---|---|---|
| Quotes | Bartlett's Familiar Quotations, 9th ed. (Project Gutenberg #27889), offline FTS5 | First click of Quotes or Phrase & Fable opens `reference.sqlite` on a background queue. Launch and WordHippo lookups never touch SQLite. |
| Phrase & Fable | Brewer's Dictionary of Phrase and Fable (Internet Archive OCR `dictionaryofphra01brew` + `dictionaryofphra02brew`), Bulfinch's Mythology (#4928), Aesop's Fables (#11339) | same store, `kind='lore'` |
| Etymology | English Wiktionary MediaWiki API (`en.wiktionary.org`), etymology sections stripped to prose | Fetch starts in the background for a single word and never blocks WordHippo. Multiple etymologies stay labeled Etymology 1 / 2. Links open the Wiktionary page and Etymonline. Cached under `~/Library/Caches/com.jeffchilders.wordhippolookup/etymology`. A miss shows “No etymology found”. |
| Wikiquote | Live MediaWiki API (`en.wikiquote.org`) | Fetch starts in the background as soon as `present(selection:)` runs. Curated topic pages (redirects followed) are tried first; if the word has none, the top 1–2 WordHippo synonyms are tried without blocking the WordHippo tab, then a search fallback that filters TV/film/game pages. `Misattributed` / `Disputed` / `Unsourced` / `Dialogue` / `See also` / `External links` sections are stripped. Cached under `~/Library/Caches/com.jeffchilders.wordhippolookup/wikiquote`. |

FTS5 uses `unicode61 remove_diacritics 2` (no Porter stemming — `dying` does not match `Seedy`), prefix queries (`word*`), and BM25 with a strong title/headword boost. `detail=column` keeps the DB smaller while snippets stay readable.

Click a Quotes / Phrase & Fable / Wikiquote card to copy the text with attribution (toast). This never overwrites the selection in the app you were editing. Right-click offers **Copy** and **Look up on WordHippo**. Wikiquote cards link to the source page; Wikiquote text is CC BY-SA.

`dictionaryofphra02brew` is volume 2 (L–Z) of the 1895 two-volume set; the ETL also ingests volume 1 so Lore covers A–Z.

## Tests
`./run-tests.sh` compiles `Sources/Core` + `Tests/CoreTests` and runs them on the saved pages (parser at several chunk sizes, URL/slug, case matching, entity/HTML sanitizing, cache round-trip, FTS5 search/ranking/snippets, Wikiquote parsing/cache/offline fallback, history/tab routing) and then `Tests/test_build_reference.py`. The AppKit layer needs a Mac to compile/run.
