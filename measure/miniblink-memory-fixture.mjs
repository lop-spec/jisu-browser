import { createServer } from 'node:http';
import { readFileSync, writeFileSync, renameSync } from 'node:fs';
import { join } from 'node:path';

const dir = process.argv[2];
function record(name, data) {
  const file = join(dir, name);
  writeFileSync(`${file}.next`, JSON.stringify(data));
  renameSync(`${file}.next`, file);
}
const html = run => `<!doctype html><meta charset="utf-8"><title>Jisu memory fixture</title>
<style>html{color-scheme:light}body{margin:12px;font:14px system-ui}main{width:760px}ul{display:grid;grid-template-columns:repeat(4,1fr)}li{margin:5px}</style>
<main><h1>Browser memory test</h1><canvas width="760" height="160"></canvas><ul>${Array.from({length:180},(_, i)=>`<li>Local chart item ${i}</li>`).join('')}</ul></main>
<script>
const c=document.querySelector('canvas').getContext('2d');
for(let i=0;i<190;i++){c.fillStyle='hsl('+i*3+',60%,50%)';c.fillRect(i*4,160-(i*17%152),3,i*17%152);}
document.querySelector('main').getBoundingClientRect();
function ready(){ fetch('/ready?run=${run}&size='+innerWidth+'x'+innerHeight+'&dpr='+devicePixelRatio,{cache:'no-store'}); }
addEventListener('resize',ready);
ready();
</script>`;
const server = createServer((req, res) => {
  const u = new URL(req.url, 'http://127.0.0.1');
  if (u.pathname === '/write') {
    const run = JSON.parse(readFileSync(join(dir, 'run.json'), 'utf8'));
    console.log(`Loaded fixture for run ${run}`);
    res.writeHead(200, {'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store'}).end(html(run));
  } else if (u.pathname === '/ready' && /^\d+$/.test(u.searchParams.get('run') ?? '') && /^\d+x\d+$/.test(u.searchParams.get('size') ?? '')) {
    const run = u.searchParams.get('run');
    const size = u.searchParams.get('size');
    const dpr = u.searchParams.get('dpr');
    record(`ready-${run}.json`, {size, dpr});
    record(`ready-${run}-${size}.json`, {size, dpr});
    res.writeHead(204).end();
  } else res.writeHead(404).end();
});
server.listen(0, '127.0.0.1', () => record('port.json', server.address().port));
