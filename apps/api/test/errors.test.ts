import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { FastifyError } from 'fastify';
import { classify } from '../src/errors.ts';

const err = (o: Partial<FastifyError> & { code?: string; message?: string }) => Object.assign(new Error(o.message ?? 'x'), o) as FastifyError;

test('errors map to safe answers without database details', () => {
  assert.deepEqual(classify(err({ statusCode: 400, message: 'Body is not valid JSON' })), { status: 400, message: 'Body is not valid JSON' });
  assert.equal(classify(err({ code: '23505', message: 'duplicate key value violates unique constraint "x"' })).status, 409);
  assert.equal(classify(err({ code: '22003', message: 'integer out of range' })).status, 400);
  assert.equal(classify(err({ code: '23503' })).status, 400);
  assert.equal(classify(err({ code: '57P01', message: 'terminating connection due to administrator command' })).status, 503);
  assert.equal(classify(err({ code: 'ECONNREFUSED' })).status, 503);
  assert.equal(classify(err({ message: 'timeout exceeded when trying to connect' })).status, 503);
  const other = classify(err({ message: 'relation "secret_table" does not exist', code: '42P01' }));
  assert.equal(other.status, 500);
  assert.doesNotMatch(other.message, /secret_table/);
});
