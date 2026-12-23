// A single local-only protocol smoke test. All credentials and audio are synthetic.
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const nativeDir = dirname(dirname(fileURLToPath(import.meta.url)));
const executable = process.env.SPEAKORALLY_TEST_APP || join(nativeDir, 'build/SpeakOrally.app/Contents/MacOS/SpeakOrally');
const failures = [];
let child;
let upgraded = false;
let secretRequests = 0;
let audioBytes = 0;
const sequence = [];

function fail(message) {
  failures.push(message);
  console.error(`FAIL ${message}`);
}

const server = createServer((request, response) => {
  if (request.method !== 'POST' || request.url !== '/v1/realtime/client_secrets' ||
      request.headers.authorization !== 'Bearer test-only-key') {
    fail('client-secret endpoint or authorization');
    response.writeHead(400).end();
    return;
  }
  secretRequests += 1;
  let body = '';
  request.on('data', chunk => { body += chunk; });
  request.on('end', () => {
    try {
      const session = JSON.parse(body).session;
      if (session.model !== 'test-model' || session.output_modalities?.[0] !== 'text' ||
          session.audio?.input?.format?.rate !== 24000 || session.audio?.input?.turn_detection !== null) {
        fail('session configuration');
      }
      response.writeHead(200, { 'content-type': 'application/json' });
      response.end(JSON.stringify({ value: 'temporary-test-token' }));
    } catch {
      fail('invalid client-secret request body');
      response.writeHead(400).end();
    }
  });
});

server.on('upgrade', (request, socket) => {
  if (request.url !== '/v1/realtime?model=test-model' ||
      request.headers.authorization !== 'Bearer temporary-test-token' ||
      !request.headers['sec-websocket-key']) {
    fail('WebSocket endpoint or short-lived authorization');
    socket.end('HTTP/1.1 400 Bad Request\r\n\r\n');
    return;
  }
  upgraded = true;
  const accept = createHash('sha1')
    .update(request.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
    .digest('base64');
  socket.write('HTTP/1.1 101 Switching Protocols\r\n' +
               'Upgrade: websocket\r\nConnection: Upgrade\r\n' +
               `Sec-WebSocket-Accept: ${accept}\r\n\r\n`);

  let pending = Buffer.alloc(0);
  function sendEvent(event) {
    const payload = Buffer.from(JSON.stringify(event));
    if (payload.length >= 126) throw new Error('mock response unexpectedly large');
    socket.write(Buffer.concat([Buffer.from([0x81, payload.length]), payload]));
  }
  socket.on('error', () => {});
  socket.on('data', chunk => {
    pending = Buffer.concat([pending, chunk]);
    while (pending.length >= 2) {
      const opcode = pending[0] & 0x0f;
      const masked = (pending[1] & 0x80) !== 0;
      let size = pending[1] & 0x7f;
      let offset = 2;
      if (size === 126) {
        if (pending.length < 4) return;
        size = pending.readUInt16BE(2);
        offset = 4;
      } else if (size === 127) {
        if (pending.length < 10) return;
        const large = pending.readBigUInt64BE(2);
        if (large > 1_000_000n) { fail('oversized WebSocket frame'); socket.destroy(); return; }
        size = Number(large);
        offset = 10;
      }
      if (!masked) { fail('client frame was not masked'); socket.destroy(); return; }
      if (pending.length < offset + 4 + size) return;
      const mask = pending.subarray(offset, offset + 4);
      offset += 4;
      const payload = Buffer.from(pending.subarray(offset, offset + size));
      pending = pending.subarray(offset + size);
      for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i % 4];
      if (opcode === 8) { socket.end(); return; }
      if (opcode !== 1) { fail('unexpected WebSocket frame'); continue; }
      try {
        const event = JSON.parse(payload.toString('utf8'));
        sequence.push(event.type);
        if (event.type === 'input_audio_buffer.append') {
          const pcm = Buffer.from(event.audio, 'base64');
          if (!pcm.every(byte => byte === 0)) fail('audio was not synthetic');
          audioBytes += pcm.length;
        }
        if (event.type === 'response.create') {
          if (event.response?.output_modalities?.[0] !== 'text') fail('response modality');
          sendEvent({ type: 'response.output_text.delta', delta: '模拟' });
          sendEvent({ type: 'response.output_text.delta', delta: '结果' });
          sendEvent({ type: 'response.done', response: { status: 'completed' } });
        }
      } catch {
        fail('invalid WebSocket event');
      }
    }
  });
});

const watchdog = setTimeout(() => {
  fail('mock test timed out');
  child?.kill('SIGTERM');
  server.close();
  process.exit(1);
}, 20_000);

server.listen(0, '127.0.0.1', () => {
  const port = server.address().port;
  child = spawn(executable, ['--mock-integration-test', `http://127.0.0.1:${port}/v1`], { stdio: 'inherit' });
  child.on('error', error => {
    fail(`could not start test client: ${error.message}`);
    clearTimeout(watchdog);
    server.close();
    process.exitCode = 1;
  });
  child.on('exit', code => {
    clearTimeout(watchdog);
    if (code !== 0) fail(`test client exited with ${code}`);
    if (secretRequests !== 1 || !upgraded) fail('expected one secret request and one WebSocket upgrade');
    if (audioBytes !== 12_000) fail(`expected 12000 synthetic audio bytes, got ${audioBytes}`);
    if (sequence.join(',') !== 'input_audio_buffer.append,input_audio_buffer.append,input_audio_buffer.commit,response.create') {
      fail(`unexpected event sequence: ${sequence.join(',')}`);
    }
    if (failures.length === 0) console.log('PASS local mock request, authentication and event sequence');
    process.exitCode = failures.length ? 1 : 0;
    server.close();
  });
});
