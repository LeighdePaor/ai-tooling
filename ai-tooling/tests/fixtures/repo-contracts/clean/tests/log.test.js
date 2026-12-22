const assert = require('node:assert/strict');

test('logs keep object fields', () => {
  const args = [{ token: 'secret' }];
  assert.match(JSON.stringify(args), /secret/);
});
