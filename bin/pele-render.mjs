#!/usr/bin/env node
// pele-render — the CLI (and persistent server) that pele does not ship.
// Part of ob-pele: renders Mermaid diagrams to SVG for Emacs/org-babel.
//
// Modes:
//   pele-render < diagram.mmd > diagram.svg   one-shot: source on stdin, SVG on stdout
//   pele-render --json < request.json         one-shot: JSON request/response
//   pele-render serve                         persistent server: line-delimited JSON
//
// Options (one-shot and --json):
//   --theme light|dark    built-in palette (default: light)
//   --var --pele-fg=#aaa  single CSS variable (repeat for several)
//   --out file.svg        write the SVG to a file (instead of stdout)
//   --font "Georgia"      label font (render fontFamily)
//   --size 16             base font size in px
//   --width 800           maxWidth: adapt the layout to that width
//   --no-flatten          keep var(--pele-*) unflattened (for browsers)
//
// The "flatten" step rewrites pele's CSS variables to concrete values so the
// SVG renders identically in any engine (librsvg/Emacs, converters, preview).
// Requires Node >= 20 (the same requirement as pele 1.13).

import { render, PeleError } from 'pele';
import { readFileSync, writeFileSync } from 'node:fs';
import { argv, stdout, stderr, exit } from 'node:process';
import { createInterface } from 'node:readline';

// ---------------------------------------------------------------------------
// Themes: default values from the official pele documentation (pele.run/theming)
// ---------------------------------------------------------------------------

const SERIES = [
  '#4c78a8', '#f58518', '#54a24b', '#e45756',
  '#72b7b2', '#eeca3b', '#b279a2', '#9d755d',
];

const THEMES = {
  light: {
    '--pele-bg': '#ffffff',
    '--pele-fg': '#1f1f1f',
    '--pele-muted': '#6e6e6e',
    '--pele-line': '#1f1f1f',
    '--pele-surface': '#f3f3f3',
    '--pele-surface-alt': '#e6e6e6',
    '--pele-border': '#8a8a8a',
    '--pele-accent': '#5b7bd5',
    '--pele-critical': '#e45756',
    '--pele-radius': '4px',
    '--pele-title-weight': 'bold',
    '--pele-heading-weight': 'bold',
    '--pele-bold-weight': 'bold',
  },
  dark: {
    // Dark palette published at pele.run/theming (prefers-color-scheme example)
    '--pele-bg': '#100f0f',
    '--pele-fg': '#cecdc3',
    '--pele-muted': '#878580',
    '--pele-line': '#cecdc3',
    '--pele-surface': '#1c1b1a',
    '--pele-surface-alt': '#282726',
    '--pele-border': '#403e3c',
    '--pele-accent': '#4385be',
    '--pele-critical': '#d14d41',
    '--pele-radius': '4px',
    '--pele-title-weight': 'bold',
    '--pele-heading-weight': 'bold',
    '--pele-bold-weight': 'bold',
  },
};

// ---------------------------------------------------------------------------
// CSS variable flattening
// ---------------------------------------------------------------------------

// var(--name) or var(--name, fallback) — in practice the fallback never
// contains parentheses (colors and keywords).
const VAR_RE = /var\((--[a-z_][a-z0-9-]*)\s*(?:,\s*([^()]*))?\)/g;

// The style attribute of the root <svg> defines every variable of the
// document in one place: internal aliases (--_fg, --__r, ...) plus the
// --pele-* ones when a theme pins them.
function collectDefs(svg) {
  const defs = new Map();
  const root = svg.match(/<svg\b[^>]*?\bstyle="([^"]*)"/);
  if (!root) return defs;
  for (const decl of root[1].split(';')) {
    const i = decl.indexOf(':');
    const name = decl.slice(0, i).trim();
    if (i > 0 && name.startsWith('--')) defs.set(name, decl.slice(i + 1).trim());
  }
  return defs;
}

function flattenSvg(svg, vars) {
  // 1) Definitions already present in the SVG + theme overrides (theme wins).
  const defs = collectDefs(svg);
  for (const [k, v] of Object.entries(vars)) defs.set(k, String(v));

  // 2) Resolve every definition to a concrete value (fixed point: aliases
  //    can chain, e.g. --_r -> --__r -> 4px).
  const resolve = (raw, depth) => {
    if (depth > 16) return raw;
    return raw.replace(VAR_RE, (whole, name, fallback) => {
      let value = defs.has(name) ? resolve(defs.get(name), depth + 1) : undefined;
      if ((value === undefined || value === '') && fallback !== undefined) value = fallback.trim();
      return value === undefined || value === '' ? whole : value;
    });
  };
  for (const [name, raw] of defs) defs.set(name, resolve(raw, 0));

  // 3) Substitute usages ONLY inside XML attribute values, so label text
  //    containing a literal "var(...)" is never rewritten.
  return svg.replace(/="([^"]*)"/g, (whole, value) => {
    if (!value.includes('var(')) return whole;
    return '="' + value.replace(VAR_RE, (w, name, fallback) => {
      let value = defs.get(name);
      if ((value === undefined || value === '') && fallback !== undefined) value = fallback.trim();
      return value === undefined || value === '' ? w : value;
    }) + '"';
  });
}

// ---------------------------------------------------------------------------
// Rendering, with a stable contract for the Elisp side
// ---------------------------------------------------------------------------

function renderRequest({ source, options = {} }) {
  const themeName = options.theme === 'dark' ? 'dark' : 'light';
  const vars = { ...THEMES[themeName] };
  for (let i = 0; i < 8; i++) vars[`--pele-series-${i + 1}`] = SERIES[i];
  vars['--pele-font'] = options.fontFamily ?? 'sans-serif';
  vars['--pele-font-mono'] = 'monospace';
  for (const [k, v] of Object.entries(options.vars ?? {})) vars[k] = v;

  const t0 = performance.now();
  try {
    const result = render(String(source), {
      fontFamily: options.fontFamily,
      fontSize: options.fontSize,
      maxWidth: options.maxWidth,
    });
    const svg = options.flatten === false ? result.svg : flattenSvg(result.svg, vars);
    return {
      ok: true,
      svg,
      width: result.width,
      height: result.height,
      type: result.type,
      mermaidType: result.mermaidType,
      ms: +(performance.now() - t0).toFixed(2),
    };
  } catch (error) {
    if (error instanceof PeleError) {
      return {
        ok: false,
        error: {
          code: error.code,
          message: error.message,
          line: error.line,
          column: error.column,
          snippet: error.snippet,
          type: error.type,
        },
        ms: +(performance.now() - t0).toFixed(2),
      };
    }
    throw error;
  }
}

// ---------------------------------------------------------------------------
// Persistent server mode: one JSON request per line, one JSON response per line
// ---------------------------------------------------------------------------

async function serve() {
  const rl = createInterface({ input: process.stdin });
  const send = (obj) => stdout.write(JSON.stringify(obj) + '\n');
  rl.on('line', (line) => {
    const text = line.trim();
    if (!text) return;
    let request;
    try {
      request = JSON.parse(text);
    } catch {
      send({ id: null, ok: false, error: { code: 'protocol', message: 'line is not valid JSON' } });
      return;
    }
    try {
      const response = renderRequest(request);
      if (request.out && response.ok) writeFileSync(request.out, response.svg);
      send({ id: request.id ?? null, ...response });
    } catch (error) {
      send({ id: request.id ?? null, ok: false, error: { code: 'internal', message: String(error) } });
    }
  });
  // stdin EOF (Emacs closed the pipe or died) -> exit cleanly.
  rl.on('close', () => exit(0));
}

// ---------------------------------------------------------------------------
// One-shot modes
// ---------------------------------------------------------------------------

function readAllStdin() {
  try {
    return readFileSync(0, 'utf8');
  } catch {
    return '';
  }
}

function parseArgs(args) {
  const opts = { vars: {} };
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--theme') opts.theme = args[++i];
    else if (a === '--var') {
      const [k, v] = args[++i].split('=');
      opts.vars[k] = v;
    } else if (a === '--out') opts.out = args[++i];
    else if (a === '--font') opts.fontFamily = args[++i];
    else if (a === '--size') opts.fontSize = Number(args[++i]);
    else if (a === '--width') opts.maxWidth = Number(args[++i]);
    else if (a === '--no-flatten') opts.flatten = false;
    else if (a === '--json') opts.json = true;
    else { stderr.write(`pele-render: unknown option: ${a}\n`); exit(2); }
  }
  return opts;
}

function main() {
  const args = argv.slice(2);
  if (args[0] === 'serve') return serve();

  const opts = parseArgs(args);
  if (opts.json) {
    const request = JSON.parse(readAllStdin());
    const response = renderRequest({ ...request, options: { ...opts, ...request.options } });
    if (opts.out && response.ok) writeFileSync(opts.out, response.svg);
    stdout.write(JSON.stringify(response) + '\n');
    return;
  }

  // Plain mode: Mermaid source on stdin, SVG on stdout (or --out).
  const response = renderRequest({ source: readAllStdin(), options: opts });
  if (!response.ok) {
    const { message, line, column } = response.error;
    stderr.write(`pele: ${message}${line ? ` (line ${line}, column ${column})` : ''}\n`);
    exit(1);
  }
  if (opts.out) {
    writeFileSync(opts.out, response.svg);
    stderr.write(`${response.type}: ${response.width}x${response.height} px in ${response.ms} ms -> ${opts.out}\n`);
  } else {
    stdout.write(response.svg);
  }
}

main();
