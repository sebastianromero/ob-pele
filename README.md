# ob-pele

**Mermaid diagrams and charts in org-mode — rendered by [pele](https://pele.run), with live preview right in the buffer.**

Write the block. The diagram appears underneath it, and updates as you type:

```org
#+begin_src pele
xychart-beta
  title "Quarterly Sales"
  x-axis [Q1, Q2, Q3, Q4]
  y-axis "Revenue (M)" 0 --> 100
  bar [22, 45, 68, 91]
  line [22, 45, 68, 91]
#+end_src
```

![Flowchart](examples/flowchart.svg)

![Sales chart](examples/sales-chart.svg)

No shell blocks, no `printf`, no browser, no `mmdc`/Puppeteer, no Obsidian. Just the diagram source in a native org-babel block.

## Why

[pele](https://pele.run) ([github.com/obsidianmd/pele](https://github.com/obsidianmd/pele)) is a zero-dependency, synchronous Mermaid-to-SVG renderer that supports every diagram type built into Mermaid 12.1.0 — flowcharts, sequence, class, state, ER, Gantt, git graph, kanban, mindmap, pie, xychart, quadrant, radar, sankey, treemap, timeline, and more. It renders in **1–6 ms**.

It is a library, though — it ships **no CLI**. ob-pele gives it one, and wires it into Emacs:

- **Live preview in the buffer** — the SVG is displayed under each block via an overlay, refreshed ~0.4 s after you stop typing, only when the source changed.
- **Native org-babel backend** — `C-c C-c` exports the SVG to `:file`, or shows a quick preview.
- **Instant syntax errors** — parse errors are shown under the block with line and column.
- **Theming** — light/dark palettes (`auto` follows your frame), colors baked into the SVG so librsvg (Emacs' image engine) renders it pixel-correct.
- **Cross-platform** — identical on Linux and macOS. The only requirement is Node.

## Requirements

| Requirement | Notes |
|---|---|
| Emacs ≥ 27.1 | Must have SVG image support (nearly all builds do). Check with `M-x eval-expression RET (image-type-available-p 'svg) RET` — should print `t`. |
| Node.js ≥ 20 | [`nodejs.org`](https://nodejs.org), or `brew install node` / your distro's package manager. Check with `node --version`. |
| This repository | With its Node dependencies installed (one `npm install`, below). |

Works with GUI Emacs. In a terminal (`emacs -nw`), SVG display needs a capable terminal (sixel/kitty); otherwise use `:file` export.

## Installation

### 1. Get the repository and install dependencies

```bash
git clone https://github.com/sebastianromero/ob-pele.git
cd ob-pele
npm install
```

This installs `pele` itself (one small package, zero transitive dependencies).

### 2. Point Emacs at it

Add to your `init.el`:

```elisp
(add-to-list 'load-path "~/path/to/ob-pele")
(require 'ob-pele)
(add-hook 'org-mode-hook #'ob-pele-live-mode)   ; live preview in every .org
```

The `add-hook` line is optional — without it, enable live preview per buffer with `M-x ob-pele-live-mode`.

### 3. Restart Emacs and verify

Open `*Messages*`; you should see:

```
ob-pele loaded: #+begin_src pele blocks active (live preview)
```

Then open any `.org` file and check the mode line for the `pele-live` lighter.

If you use a framework (Doom, Spacemacs), put the three lines in your custom elisp section, or wrap the setup:

```elisp
(use-package ob-pele
  :load-path "~/path/to/ob-pele"
  :after org
  :hook (org-mode . ob-pele-live-mode))
```

## Usage

### Writing diagrams

1. Type `<pe` and hit `TAB` — an empty block is inserted (org structure template).
2. Write the diagram source — plain Mermaid syntax.
3. Pause typing (~0.4 s): the rendered SVG appears right below the block. Edit again and it refreshes.

```org
#+begin_src pele
flowchart LR
  A[Draft] --> B{Review}
  B -->|approved| C[Published]
  B -->|rejected| A
#+end_src
```

### Exporting with C-c C-c

Add a `:file` header and press `C-c C-c` on the block:

```org
#+begin_src pele :file chart.svg
flowchart LR
  A[Block] --> B[SVG on disk]
#+end_src
```

The SVG is written to `chart.svg` (relative to the org file) and linked in `#+RESULTS`, where org's inline image display picks it up.

Without `:file`, `C-c C-c` renders a one-off preview in an image buffer and leaves your `.org` untouched.

### Exporting to HTML

`C-c C-e h h`: every pele block becomes **raw SVG code embedded directly in the HTML** — self-contained output, no image folders, no external files, nothing to break when you move the file. This is implemented with an org export hook that only touches a temporary copy of the buffer: your `.org` source keeps only the pele code and is never modified. Blocks with an explicit `:results` of their own are respected (`silent` stays silent, etc.).

### Exporting to LaTeX / PDF

LaTeX cannot include SVG files, so on export each diagram is converted to a **vector PDF** and included with `\includegraphics` (`C-c C-e l l` for the `.tex`, `C-c C-e l p` straight to PDF). Works with Beamer too.

- Diagrams without `:file` are written to `assets/pele-<hash>.pdf` next to the `.org` file — deterministic names, so re-exporting reuses the same files.
- A block with `:file chart.svg` gets a `chart.pdf` twin, and the exported document includes the PDF.

Conversion uses `rsvg-convert` (the librsvg CLI), with `inkscape` or ImageMagick as fallbacks. Install it with `brew install librsvg` (macOS) or `apt install librsvg2-bin` (Linux).

### Header args

| Header | Values | Meaning |
|---|---|---|
| `:file` | `name.svg` | Output file for `C-c C-c`. |
| `:theme` | `light`, `dark`, `auto` | Color palette. Default `auto` (follows the frame's background mode). |
| `:width` | pixels | Available width — pele adapts the layout (wraps labels, may flip to vertical). |
| `:size` | pixels | Base font size (default 16). |
| `:font` | `"Georgia"` | Label font family. |

```org
#+begin_src pele :file dark-diagram.svg :theme dark :width 480
...
#+end_src
```

### Editing the block

`C-c '` inside a block opens a dedicated edit buffer. If you have `mermaid-mode` installed it is used for font-locking; otherwise you get plain `fundamental-mode`. Still just text — nothing else to configure.

### Syntax errors

While you type, or on `C-c C-c`, parse failures are reported with pele's exact
position — the offending line, a caret under the column, and line/column numbers:

```
pele: Parse error on line 2:
  A -->
-------^
Expecting 'NODE_STRING', got 'EOF' (line 2, column 8)
```

In live mode this appears under the block (as a warning face), so a half-typed
diagram never blocks you.

## Troubleshooting

**`No org-babel-execute function for pele!`**
`ob-pele.el` is not loaded. Confirm the `load-path` entry points at the repository directory (the one containing `ob-pele.el`), and that the `(require 'ob-pele)` line ran — check `*Messages*` for the startup message.

**`ob-pele: cannot find Node (>= 20) in exec-path`**
Emacs (typically GUI Emacs on macOS) started from the dock doesn't inherit your shell's `PATH`. Either use [`exec-path-from-shell`](https://github.com/purcell/exec-path-from-shell), or set the absolute path explicitly:

```elisp
(setq ob-pele-node "/opt/homebrew/bin/node")   ; or /usr/bin/node
```

**`ob-pele: cannot find …/bin/pele-render.mjs`**
The wrapper script is missing — run `npm install` in the repository, and make sure `ob-pele-script` points to `bin/pele-render.mjs` inside it (it defaults to the copy next to `ob-pele.el`).

**Blocks render on `C-c C-c` but no live preview**
`ob-pele-live-mode` is off in that buffer: check for the `pele-live` lighter, or `M-x ob-pele-live-mode`. Also note the preview only refreshes after you stop typing for `ob-pele-live-delay` seconds (0.4 by default).

**Diagrams never appear (terminal Emacs)**
`emacs -nw` can only show images on terminals with sixel/kitty support. Use `:file` + `org-display-inline-images` alternatives, or run GUI Emacs.

**The server died / behaves oddly**
The Node server restarts automatically on the next render. `M-x ob-pele-live-mode` (twice) forces a clean cycle.

## How it works

```
org buffer
   │  overlay: SVG image shown under each #+begin_src pele block
   │  idle 0.4 s after a change, only if the source actually changed
   ▼
ob-pele.el ─── JSON over stdin/stdout ───► node bin/pele-render.mjs serve
   (C-c C-c: one-shot run with --out)          pele render: 1–6 ms
                                               flattens CSS variables
```

- **`bin/pele-render.mjs`** is the CLI pele doesn't ship: one-shot mode (`node bin/pele-render.mjs < in.mmd > out.svg`), a `--json` mode, and a persistent line-delimited JSON server (`serve`) so Emacs pays the ~60 ms Node startup cost once, not per keystroke.
- **CSS variable flattening**: pele's SVG references CSS custom properties (`var(--pele-fg, …)`) with chained internal aliases. Browsers resolve these; librsvg support is partial. The wrapper resolves every variable to a concrete value **before the SVG ever reaches Emacs**, and only inside attribute values, so label text is never rewritten. Result: identical rendering everywhere.
- **Overlays, not buffer text**: the live preview never modifies your `.org` file — turn the mode off and everything is exactly as you wrote it.

## Validation

The repository ships a validation suite built on the **58 official pele
examples** (every diagram type from [pele.run/examples](https://pele.run/examples),
copied verbatim into [`test/pele-examples.org`](test/pele-examples.org)).
All of them must render — this is the pass/fail criterion:

```bash
node test/examples-validate.mjs            # wrapper: 58/58 rendered,
                                           # valid XML, librsvg renders all
emacs --batch -L . -l test/examples-test.el # Emacs: live preview, HTML, LaTeX
```

What the Emacs suite checks over all 58 examples:

| Path | Check |
|---|---|
| Live preview | 58 diagrams painted as image overlays, zero errors. |
| HTML export | 58 raw SVGs embedded inline, zero `<img>` tags. |
| LaTeX export | 58 `\includegraphics`, 58 vector PDFs, every reference resolves. |
| Source hygiene | The `.org` file remains untouched after exporting. |

Compiling the exported `.tex` with latexmk produces a 1.2 MB PDF with all 58
diagrams and zero LaTeX errors.

## Development

```bash
npm test                                  # wrapper contract: 11 checks
emacs --batch -L . -l test/ob-pele-test.el   # Emacs integration: 11 checks
```

`test/org-demo.org` is a live playground (diagrams, charts, export blocks).

Repository layout:

```
ob-pele.el            org-babel backend + live preview minor mode
bin/pele-render.mjs   CLI + persistent server around pele
test/                 smoke.mjs (Node) · ob-pele-test.el (Emacs) · org-demo.org
examples/             sample diagrams and their rendered SVGs
```

## Limitations and roadmap

- Font metrics in Node (no canvas) come from pele's built-in width table — node boxes can be slightly roomier than in a browser.
- LaTeX export needs `rsvg-convert` (or inkscape/ImageMagick) to turn SVG into PDF.
- PNG fallback for Emacs builds without SVG support is planned.
- Same-block `:var` overrides and per-diagram `--pele-*` custom variables are supported by the wrapper but not yet exposed as header args.

## License

MIT — see [LICENSE](LICENSE). pele is also MIT, by [kepano](https://github.com/kepano) / Obsidian.
