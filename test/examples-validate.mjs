// examples-validate.mjs — render every pele example in test/pele-examples.org
// through the ob-pele wrapper and validate the output.
//
// Pass criteria: every block renders (ok:true), every SVG is valid XML, and
// every SVG renders through librsvg (rsvg-convert) — the same engine Emacs
// uses to display images.
//
// Usage: node test/examples-validate.mjs

import { spawn } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, rmSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..');
const orgFile = join(repo, 'test', 'pele-examples.org');
const bin = join(repo, 'bin', 'pele-render.mjs');
const outDir = join(repo, 'test', 'examples-svg');

// --- locate helper tools (PATH plus common macOS/Homebrew locations) -------
const EXTRA_PATH = ['/opt/homebrew/bin', '/usr/local/bin'];
function findTool(name) {
  const pathDirs = (process.env.PATH || '').split(':').concat(EXTRA_PATH);
  for (const dir of pathDirs) {
    const p = join(dir, name);
    if (existsSync(p)) return p;
  }
  return null;
}
const rsvg = findTool('rsvg-convert');
const xmllint = findTool('xmllint');

// --- extract pele blocks from the org file ---------------------------------
const org = readFileSync(orgFile, 'utf8');
const blocks = [];
{
  const re = /^#\+begin_src[ \t]+pele[^\n]*\n([\s\S]*?)^#\+end_src/gm;
  let m;
  while ((m = re.exec(org)) !== null) blocks.push(m[1]);
}

// The #+name: lines, in order, for readable file names.
const names = [...org.matchAll(/^#\+name:[ \t]+(.+)$/gm)].map((m) => m[1].trim());

console.log(`examples found: ${blocks.length}`);

// --- render every block through the persistent server ----------------------
function renderAll(blocks) {
  return new Promise((resolve, reject) => {
    const child = spawn('node', [bin, 'serve'], { cwd: repo });
    let buf = '';
    const responses = new Map();
    child.stdout.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) !== -1) {
        const line = buf.slice(0, i);
        buf = buf.slice(i + 1);
        if (line.startsWith('{')) {
          try {
            const r = JSON.parse(line);
            responses.set(r.id, r);
            if (responses.size === blocks.length) {
              child.stdin.end();
              resolve(responses);
            }
          } catch { /* skip malformed line */ }
        }
      }
    });
    child.on('error', reject);
    child.stdin.on('error', () => { /* server died; timeout below reports */ });
    blocks.forEach((source, id) => {
      child.stdin.write(JSON.stringify({ id: id + 1, source }) + '\n');
    });
    setTimeout(() => reject(new Error('server timeout')), 60000);
  });
}

// --- run a tool and return its exit status ----------------------------------
function run(tool, args) {
  return new Promise((resolve) => {
    const p = spawn(tool, args);
    p.on('error', () => resolve(-1));
    p.on('close', (code) => resolve(code ?? -1));
  });
}

// --- main --------------------------------------------------------------------
let failures = 0;
const report = [];

rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });

const responses = await renderAll(blocks);

for (let i = 0; i < blocks.length; i++) {
  const name = names[i] || `block-${i + 1}`;
  const r = responses.get(i + 1);
  const file = join(outDir, String(i + 1).padStart(2, '0') + '-' + name + '.svg');

  if (!r || !r.ok) {
    failures++;
    const err = r && r.error ? `${r.error.code}: ${r.error.message} (line ${r.error.line}, column ${r.error.column})` : 'no response';
    report.push({ name, ok: false, detail: err });
    continue;
  }

  writeFileSync(file, r.svg);

  // XML validity.
  if (xmllint) {
    const code = await run(xmllint, ['--noout', file]);
    if (code !== 0) {
      failures++;
      report.push({ name, ok: false, detail: `xmllint exit ${code}` });
      continue;
    }
  }

  // librsvg rendering (the engine Emacs uses).
  if (rsvg) {
    const png = file.replace(/\.svg$/, '.png');
    const code = await run(rsvg, ['-o', png, file]);
    if (code !== 0) {
      failures++;
      report.push({ name, ok: false, detail: `rsvg-convert exit ${code}` });
      continue;
    }
    const size = readFileSync(png).length;
    if (size < 500) {
      failures++;
      report.push({ name, ok: false, detail: `suspicious PNG (${size} bytes)` });
      continue;
    }
  }

  report.push({ name, ok: true, type: r.type, ms: r.ms, size: r.svg.length });
}

// --- summary ------------------------------------------------------------------
console.log('');
for (const r of report) {
  if (r.ok) {
    console.log(`ok    ${r.name} (${r.type}, ${r.ms} ms, ${r.size} chars)`);
  } else {
    console.log(`FAIL  ${r.name}: ${r.detail}`);
  }
}

const tools = `xmllint=${xmllint ? 'yes' : 'MISSING'} rsvg-convert=${rsvg ? 'yes' : 'MISSING'}`;
console.log(`\n${report.filter((r) => r.ok).length}/${blocks.length} rendered and validated (${tools})`);

if (!rsvg) {
  console.log('WARNING: rsvg-convert not found; librsvg rendering was not checked.');
}
if (failures > 0) {
  console.log('VALIDATION FAILED');
  process.exit(1);
}
console.log('ALL OK');
