import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const [hostArg, dllArg] = process.argv.slice(2);
if (!hostArg || !dllArg) throw new Error('Usage: node miniblink-storage-test.mjs <probe.exe> <MiniBlink.dll>');
const host = resolve(hostArg);
const dll = resolve(dllArg);
const profile = await mkdtemp(join(tmpdir(), 'jisu-mb-storage-'));
const token = randomUUID();
const observations = new Map();
const server = createServer((req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1');
  const phase = url.pathname.slice(1);
  if (phase === 'start/write' || phase === 'start/read') {
    res.writeHead(302, { Location: `/${phase.slice('start/'.length)}`, 'Cache-Control': 'no-store' }).end();
  } else if (phase === 'write' || phase === 'read') {
    const cookie = (req.headers.cookie ?? '').split(/;\s*/).includes(`jisu_fixture=${token}`);
    observations.set(phase, { cookie });
    const headers = { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' };
    if (phase === 'write') headers['Set-Cookie'] = `jisu_fixture=${token}; Path=/; Max-Age=300; HttpOnly; SameSite=Lax`;
    res.writeHead(200, headers);
    res.end(`<!doctype html><meta charset="utf-8"><p>MiniBlink storage fixture</p><script>
      const value = ${JSON.stringify(token)};
      let storage = false;
      try {
        ${phase === 'write' ? "localStorage.setItem('jisu_fixture', value);" : ''}
        storage = localStorage.getItem('jisu_fixture') === value;
      } catch {}
      document.documentElement.dataset.fixtureReady = 'storage-fixture-ready';
      fetch('/result/${phase}?storage=' + Number(storage), { cache: 'no-store' });
    </script>`);
  } else if (phase === 'result/write' || phase === 'result/read') {
    const observed = observations.get(phase.slice('result/'.length));
    if (observed) observed.storage = url.searchParams.get('storage') === '1';
    res.writeHead(204).end();
  } else {
    res.writeHead(404).end();
  }
});

async function run(phase, port) {
  const child = spawn(host, [dll, profile, String(port), phase], { cwd: profile, stdio: 'inherit' });
  const timer = setTimeout(() => child.kill(), 45_000);
  try {
    const [status, signal] = await once(child, 'exit');
    if (status !== 0) throw new Error(`MiniBlink ${phase} process did not finish: ${status ?? signal}`);
    const seen = observations.get(phase);
    if (!seen) throw new Error(`MiniBlink did not request the ${phase} fixture page`);
    if (!seen.storage) throw new Error(`MiniBlink JavaScript did not verify localStorage (${phase})`);
    if (phase === 'read' && !seen.cookie) throw new Error('Persistent HttpOnly cookie was absent on restart');
  } finally {
    clearTimeout(timer);
  }
}

try {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  await run('write', port);
  await run('read', port);
  console.log('PASS: an independent MiniBlink process reopened the profile with its HttpOnly cookie and localStorage');
} finally {
  server.close();
  await rm(profile, { recursive: true, force: true });
}
