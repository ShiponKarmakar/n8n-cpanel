#!/usr/bin/env node
// A stand-in for n8n used by tests/integration.sh. It behaves like n8n from
// n8nctl's point of view: `start` listens on N8N_PORT and answers /healthz,
// writes a SQLite database under N8N_USER_FOLDER/.n8n, and exits on SIGTERM.
// @VERSION@ and @MODE@ are replaced when the test bundle is built.
//   MODE ok    — works
//   MODE crash — exits during startup (a broken release)
//   MODE hang  — runs but never becomes healthy
const fs = require('fs');
const path = require('path');
const http = require('http');

const VERSION = '@VERSION@';
const MODE = '@MODE@';
const cmd = process.argv[2] || '';
const dir = path.join(process.env.N8N_USER_FOLDER || '.', '.n8n');
const arg = name => {
  const a = process.argv.find(x => x.startsWith(`--${name}=`));
  return a ? a.slice(name.length + 3) : '';
};

// true when file descriptor 9 of this process is n8nctl's lock file (it must never be)
function lockInherited() {
  try {
    const lock = fs.statSync(path.join(require('os').homedir(), 'n8n-stack', 'run', 'n8nctl.lock'));
    const fd9 = fs.fstatSync(9);
    return lock.ino === fd9.ino && lock.dev === fd9.dev;
  } catch (e) {
    return false;
  }
}

if (cmd === 'start') {
  if (MODE === 'crash') {
    console.error(`fake n8n ${VERSION}: simulated startup failure`);
    process.exit(1);
  }
  fs.mkdirSync(dir, { recursive: true });
  const db = path.join(dir, 'database.sqlite');
  try {
    const { DatabaseSync } = require('node:sqlite');
    const d = new DatabaseSync(db);
    d.exec('CREATE TABLE IF NOT EXISTS runs (version TEXT, at INTEGER)');
    d.prepare('INSERT INTO runs VALUES (?, ?)').run(VERSION, Date.now());
    d.close();
  } catch (e) {
    fs.appendFileSync(db, `${VERSION}\n`);
  }
  fs.writeFileSync(path.join(dir, 'config'), JSON.stringify({ encryptionKey: process.env.N8N_ENCRYPTION_KEY }));
  fs.writeFileSync(
    path.join(dir, 'last-start.json'),
    JSON.stringify({
      version: VERSION,
      port: process.env.N8N_PORT,
      nodeOptions: process.env.NODE_OPTIONS,
      foo: process.env.N8N_FOO || null,
      host: process.env.N8N_HOST,
      lockFdInherited: lockInherited(),
    }),
  );
  http
    .createServer((req, res) => {
      if (req.url.startsWith('/healthz')) {
        res.statusCode = MODE === 'hang' ? 503 : 200;
        res.end('{"status":"ok"}');
      } else {
        res.statusCode = 404;
        res.end();
      }
    })
    .listen(Number(process.env.N8N_PORT), process.env.N8N_LISTEN_ADDRESS || '127.0.0.1');
  process.on('SIGTERM', () => process.exit(0));
  console.log(`fake n8n ${VERSION} listening on ${process.env.N8N_PORT}`);
} else if (cmd.startsWith('export:')) {
  const out = arg('output');
  if (process.env.FAKE_EXPORT === 'fail') {
    console.error('database is locked');
    process.exit(1);
  }
  // like real n8n: nothing to export is an error
  if (process.env.FAKE_EXPORT === 'no-credentials' && cmd === 'export:credentials') {
    console.error('No credentials found with specified filters');
    process.exit(1);
  }
  fs.mkdirSync(out, { recursive: true });
  fs.writeFileSync(path.join(out, 'one.json'), JSON.stringify({ kind: cmd, version: VERSION }));
} else {
  process.exit(0);
}
