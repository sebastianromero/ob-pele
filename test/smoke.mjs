// ob-pele smoke test: runs the wrapper in its three modes and checks the
// contract consumed by the Elisp side.
//   npm test

import { spawnSync, spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const bin = join(dirname(fileURLToPath(import.meta.url)), '..', 'bin', 'pele-render.mjs');
let failures = 0;
const check = (cond, name) => {
  console.log(`${cond ? 'ok  ' : 'FAIL'}  ${name}`);
  if (!cond) failures++;
};

// 1) Plain one-shot: stdin -> SVG on stdout, fully flattened.
{
  const r = spawnSync('node', [bin], {
    input: 'flowchart LR\n  A[Buffer] --> B{pele}\n  B --> C[[SVG]]',
    encoding: 'utf8',
  });
  check(r.status === 0, 'one-shot: exit 0');
  check(r.stdout.startsWith('<svg'), 'one-shot: output is SVG');
  check(!/="[^"]*var\(/.test(r.stdout), 'one-shot: no var() left in attributes (flatten)');
}

// 2) One-shot with the dark theme.
{
  const r = spawnSync('node', [bin, '--theme', 'dark'], {
    input: 'pie\n  "X": 70\n  "Y": 30',
    encoding: 'utf8',
  });
  check(r.status === 0 && r.stdout.includes('#100f0f'), 'one-shot: dark palette applied');
}

// 3) Syntax error: exit 1 and a message with line/column.
{
  const r = spawnSync('node', [bin], { input: 'flowchart TD\n  A -->', encoding: 'utf8' });
  check(r.status === 1, 'error: exit 1');
  check(/line 2, column 8/.test(r.stderr), 'error: line and column on stderr');
}

// 4) Persistent server: line-delimited JSON, id correlation, clean exit.
await new Promise((resolve) => {
  const child = spawn('node', [bin, 'serve']);
  let output = '';
  child.stdout.on('data', (d) => (output += d));
  child.stdin.write(
    '{"id":1,"source":"xychart-beta\\n  x-axis [A, B]\\n  bar [1, 2]"}\n' +
      '{"id":2,"source":"sequenceDiagram\\n  A->>B: hello"}\n' +
      '{"id":3,"source":"flowchart TD\\n  A -->"}\n'
  );
  child.stdin.end();
  child.on('close', (code) => {
    const lines = output.trim().split('\n').map((l) => JSON.parse(l));
    check(code === 0, 'serve: exit 0 after EOF');
    check(lines.length === 3, 'serve: one response per request');
    const [r1, r2, r3] = lines;
    check(r1.id === 1 && r1.ok && r1.type === 'xychart', 'serve: id=1 ok with type');
    check(r2.id === 2 && r2.ok && r2.ms < 50, 'serve: id=2 ok and fast');
    check(r3.id === 3 && !r3.ok && r3.error.code === 'syntax', 'serve: id=3 syntax error');
    resolve();
  });
});

console.log(failures === 0 ? '\nALL OK' : `\n${failures} checks failed`);
process.exit(failures === 0 ? 0 : 1);
