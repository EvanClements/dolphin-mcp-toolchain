#!/usr/bin/env node
// mcp-smoke.mjs — end-to-end check of the dolphin MCP stack.
//
//   node smoke.mjs [--server vendor/mcp-dolphin/dist/index.js] [--address 0x80000000]
//
// Speaks MCP over stdio to the real server, so it exercises the same path a
// client (pi, Claude Code, the Inspector) uses: handshake -> tools/list ->
// ping -> memory read -> frame advance -> controller write.
import { spawn } from 'node:child_process';

const argv = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = argv.indexOf(`--${name}`);
  return i >= 0 ? argv[i + 1] : dflt;
};
const serverPath = opt('server', new URL('./vendor/mcp-dolphin/dist/index.js', import.meta.url).pathname);
const address = Number(opt('address', '0x80000000'));
const timeoutMs = Number(opt('timeout', '20000'));

const child = spawn(process.execPath, [serverPath], { stdio: ['pipe', 'pipe', 'pipe'] });
child.stderr.on('data', (d) => {
  const s = d.toString().trim();
  if (s) console.error(`  [server] ${s}`);
});

let buf = '';
const pending = new Map();
child.stdout.on('data', (d) => {
  buf += d.toString();
  let i;
  while ((i = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, i).trim();
    buf = buf.slice(i + 1);
    if (!line) continue;
    let msg;
    try { msg = JSON.parse(line); } catch { console.error(`  [bad frame] ${line.slice(0, 120)}`); continue; }
    if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
  }
});

let nextId = 0;
const rpc = (method, params) => new Promise((resolve, reject) => {
  const id = ++nextId;
  pending.set(id, resolve);
  child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
  setTimeout(() => {
    if (pending.delete(id)) reject(new Error(`timeout: ${method}`));
  }, timeoutMs);
});

const call = async (name, args = {}) => {
  const r = await rpc('tools/call', { name, arguments: args });
  const text = r.result?.content?.[0]?.text;
  if (r.error) throw new Error(`${name}: ${r.error.message}`);
  if (typeof text === 'string' && text.startsWith('{"jsonrpc"')) {
    throw new Error(`${name}: ${JSON.parse(text).error?.message ?? text}`);
  }
  return text;
};

const checks = [];
const check = (label, fn) => checks.push({ label, fn });

let failures = 0;
const run = async (label, fn) => {
  try {
    const out = await fn();
    console.log(`  ok    ${label}: ${String(out).replace(/\n/g, ' | ').slice(0, 160)}`);
  } catch (e) {
    failures++;
    console.log(`  FAIL  ${label}: ${e.message}`);
  }
};

console.log(`mcp-dolphin smoke test -> ${serverPath}`);

const init = await rpc('initialize', {
  protocolVersion: '2024-11-05',
  capabilities: {},
  clientInfo: { name: 'mcp-smoke', version: '1.0.0' },
});
if (!init.result?.serverInfo) {
  console.error('initialise failed:', JSON.stringify(init));
  process.exit(2);
}
console.log(`  ok    handshake: ${init.result.serverInfo.name} ${init.result.serverInfo.version}`);
child.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');

const list = await rpc('tools/list', {});
console.log(`  ok    tools/list: ${list.result.tools.length} tools`);
if (list.result.tools.length < 15) { failures++; console.log('  FAIL  expected >= 15 tools'); }

check('dolphin_ping', () => call('dolphin_ping'));
check('dolphin_get_info', () => call('dolphin_get_info'));
check(`disc id @ 0x${address.toString(16)}`, async () => {
  const hex = await call('dolphin_read_range', { address, length: 6 });
  const bytes = hex.split('\n').slice(1).join(' ').trim().split(/\s+/).slice(0, 6);
  const id = bytes.map((b) => String.fromCharCode(parseInt(b, 16))).join('');
  if (!/^[A-Z0-9]{6}$/.test(id)) throw new Error(`unexpected disc id "${id}"`);
  return `${id} (${bytes.join(' ')})`;
});
check('frame advance', () => call('dolphin_frame_advance', { frames: 2 }));
check('wiimote A', () => call('dolphin_press_wiimote_buttons', { port: 0, state: { A: true } }));
check('wiimote release', () => call('dolphin_press_wiimote_buttons', { port: 0, state: {} }));

for (const c of checks) await run(c.label, c.fn);

child.kill();
console.log(failures === 0 ? '\nAll checks passed.' : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
