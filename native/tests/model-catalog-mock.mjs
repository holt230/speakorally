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
  if (request.method !== 'GET' || request.url !== '/v1/models' || request.headers.authorization !== 'Bearer test-model-list-key') failed = true;
  response.writeHead(200, { 'content-type': 'application/json' });
  response.end(JSON.stringify({ object: 'list', data: [{ id: 'custom-b' }, { id: 'custom-a' }, { id: 'custom-a' }] }));
});
const watchdog = setTimeout(() => { child?.kill('SIGTERM'); server.close(); process.exit(1); }, 15_000);
server.listen(0, '127.0.0.1', () => {
  child = spawn(executable, ['--mock-model-catalog', `http://127.0.0.1:${server.address().port}/v1`], { stdio: 'inherit' });
  child.on('error', () => { clearTimeout(watchdog); server.close(); process.exitCode = 1; });
  child.on('exit', code => {
    clearTimeout(watchdog); server.close();
    if (code !== 0 || requests !== 1 || failed) { console.error('FAIL model catalog integration'); process.exitCode = 1; }
    else console.log('PASS one authenticated GET /models request without audio or inference');
  });
});
