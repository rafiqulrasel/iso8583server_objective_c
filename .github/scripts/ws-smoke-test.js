'use strict';

/*
 * WebSocket smoke test for the CI pipeline.
 *
 * Connects to the server, sends a valid ISO 8583 0200 message and checks:
 *   1. New idempotency key -> 0210 response.
 *   2. Same key + same code -> "ERROR: Duplicate idempotency key".
 *   3. Same key + different code -> "ERROR: Idempotency key conflict".
 *   4. New key -> 0210 response.
 *   5. Invalid ISO 8583 message -> "ERROR: ...".
 *
 * Set WS_URL to override the endpoint (default ws://localhost:8080/ws/transaction).
 */

const WebSocket = require('ws');

const WS_URL = process.env.WS_URL || 'ws://localhost:8080/ws/transaction';

const VALID_CODE =
  '0200' +
  '3020000000000000' +
  '000000' +
  '000000050000' +
  '777001';

function sendAndReceive(ws, payload, timeoutMs) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error(`Timed out waiting for a response to ${JSON.stringify(payload)}`));
    }, timeoutMs);

    function cleanup() {
      clearTimeout(timer);
      ws.off('message', onMessage);
      ws.off('error', onError);
    }

    function onMessage(data) {
      cleanup();
      try {
        resolve(JSON.parse(data.toString()));
      } catch (error) {
        reject(new Error(`Response is not valid JSON: ${data.toString()}`));
      }
    }

    function onError(error) {
      cleanup();
      reject(error);
    }

    ws.on('message', onMessage);
    ws.on('error', onError);
    ws.send(JSON.stringify(payload));
  });
}

(async () => {
  const ws = new WebSocket(WS_URL);

  await new Promise((resolve, reject) => {
    ws.once('open', resolve);
    ws.once('error', reject);
  });

  const runId = `${Date.now()}-${Math.random().toString(16).slice(2, 8)}`;
  const key = `ci-smoke-${runId}`;

  const cases = [
    {
      name: 'valid 0200 request returns 0210 response',
      payload: { code: VALID_CODE, idempotencyKey: key },
      check: (response) =>
        typeof response.code === 'string' && response.code.startsWith('0210'),
    },
    {
      name: 'duplicate idempotency key is rejected',
      payload: { code: VALID_CODE, idempotencyKey: key },
      check: (response) => response.code === 'ERROR: Duplicate idempotency key',
    },
    {
      name: 'same key with a different code is rejected as a conflict',
      payload: {
        code: VALID_CODE.replace('000000050000', '000000099999'),
        idempotencyKey: key,
      },
      check: (response) => response.code === 'ERROR: Idempotency key conflict',
    },
    {
      name: 'a new idempotency key is accepted',
      payload: { code: VALID_CODE, idempotencyKey: `${key}-2` },
      check: (response) =>
        typeof response.code === 'string' && response.code.startsWith('0210'),
    },
    {
      name: 'an invalid ISO 8583 message is rejected',
      payload: { code: 'not-an-iso-message' },
      check: (response) =>
        typeof response.code === 'string' && response.code.startsWith('ERROR:'),
    },
  ];

  let failed = 0;

  for (const testCase of cases) {
    const response = await sendAndReceive(ws, testCase.payload, 20000);

    if (testCase.check(response)) {
      console.log(`PASS: ${testCase.name}`);
    } else {
      failed += 1;
      console.error(`FAIL: ${testCase.name} -> ${JSON.stringify(response)}`);
    }
  }

  ws.close();

  if (failed > 0) {
    console.error(`${failed} of ${cases.length} WebSocket smoke test(s) failed`);
    process.exit(1);
  }

  console.log(`All ${cases.length} WebSocket smoke tests passed`);
  process.exit(0);
})().catch((error) => {
  console.error(`FAIL: ${error.message}`);
  process.exit(1);
});
