const {test} = require('node:test');
const assert = require('node:assert/strict');
const run = require('./upstream_tracker.cjs');
for (const existing of [false, true]) {
  test(existing ? 'reuses tracker' : 'bootstraps once then reuses tracker', async () => {
    const issues = existing ? [{number: 7}] : [];
    let creates = 0, comments = 0, pins = 0;
    const api = {
      getLabel: async () => {}, listForRepo: () => {},
      create: async () => { creates++; const data = {number: 7}; issues.push(data); return {data}; },
      createComment: async ({body}) => { comments++; assert.match(body, /Upstream Changes Detected/); }
    };
    process.env.UPSTREAM_REF = 'upstream/main';
    process.env.QUOTIO_REF = 'quotio/main';
    const args = {github: {rest: {issues: api}, paginate: async () => issues},
      context: {repo: {owner: 'fixture', repo: 'fixture'}, sha: 'abc'},
      pin: async number => { assert.equal(number, 7); pins++; }};
    await run(args); await run(args);
    assert.equal(creates, existing ? 0 : 1);
    assert.equal(comments, 2); assert.equal(pins, 2);
  });
}
