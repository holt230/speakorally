import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const nativeDir = dirname(dirname(fileURLToPath(import.meta.url)));
const executable = process.env.SPEAKORALLY_TEST_APP || join(nativeDir, 'build/SpeakOrally.app/Contents/MacOS/SpeakOrally');
let requests = 0;
let failed = false;
let child;
const server = createServer((request, response) => {
  requests += 1;
  if (request.method !== 'POST' || request.headers.authorization !== 'Bearer test-only-key') failed = true;
  let body = '';
  request.on('data', part => { body += part; });
  request.on('end', () => {
    try {
      const json = JSON.parse(body);
      if (json.model !== 'test-model' || json.stream !== false || 'thinking' in json) failed = true;
      if (request.url === '/v1/chat/completions') {
        if (json.messages?.[0]?.content !== 'custom synthetic cleanup rule' || json.messages?.[1]?.content !== '这是合成测试文字') failed = true;
        response.writeHead(200, { 'content-type': 'application/json' });
        response.end(JSON.stringify({ choices: [{ finish_reason: 'stop', message: { content: '模拟整理结果' } }] }));
      } else if (request.url === '/v1/responses') {
        if (json.instructions !== 'custom synthetic cleanup rule' || json.store !== false || json.input?.[0]?.content?.[0]?.text !== '这是合成测试文字') failed = true;
        response.writeHead(200, { 'content-type': 'application/json' });
        response.end(JSON.stringify({ status: 'completed', output: [{ type: 'message', role: 'assistant', phase: 'final_answer', content: [{ type: 'output_text', text: '模拟整理结果' }] }] }));
      } else { failed = true; response.writeHead(404).end(); }
    } catch { failed = true; response.writeHead(400).end(); }
  });
});
const watchdog = setTimeout(() => { child?.kill('SIGTERM'); server.close(); process.exit(1); }, 20_000);
function run(responses) {
  const args = ['--mock-cleanup-test', `http://127.0.0.1:${server.address().port}/v1`];
  if (responses) args.push('--responses');
  child = spawn(executable, args, { stdio: 'inherit' });
  child.on('error', () => { failed = true; clearTimeout(watchdog); server.close(); process.exitCode = 1; });
  child.on('exit', code => {
    if (code !== 0) failed = true;
    if (!responses && !failed) { run(true); return; }
    clearTimeout(watchdog);
    server.close();
    if (requests !== 2 || failed) { console.error('FAIL generic cleanup integration'); process.exitCode = 1; }
    else console.log('PASS both text APIs preserve the custom model, endpoint and system prompt');
  });
}
server.listen(0, '127.0.0.1', () => run(false));
