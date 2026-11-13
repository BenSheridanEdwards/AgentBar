const {test} = require('node:test');
const assert = require('node:assert/strict');
const run = require('./upstream_tracker.cjs');

function fixture(issues = []) {
  const events = [];
  const api = {
    getLabel: async () => {},
    createLabel: async ({name}) => { assert.equal(name, 'upstream-tracker'); events.push('label'); },
    listForRepo: () => {},
    create: async () => {
      events.push('create');
      const data = {number: 7, node_id: 'issue7', state: 'open'};
      issues.push(data);
      return {data};
    },
    createComment: async ({body, issue_number}) => {
      assert.equal(issue_number, 7);
      assert.match(body, /Upstream Changes Detected/);
      events.push('comment');
    }
  };
  process.env.UPSTREAM_REF = 'upstream/main';
  process.env.QUOTIO_REF = 'quotio/main';
  const args = {
    github: {
      rest: {issues: api},
      paginate: async (method, filters) => {
        assert.equal(method, api.listForRepo);
        assert.equal(filters.labels, 'upstream-tracker');
        assert.equal(filters.state, 'open');
        return issues;
      },
      graphql: async (query, variables) => {
        assert.match(query, /pinIssue/);
        assert.equal(variables.issueId, 'issue7');
        events.push('pin');
      }
    },
    context: {repo: {owner: 'fixture', repo: 'fixture'}, sha: 'abc'},
    core: {warning: message => { assert.match(message, /pin/i); events.push('warning'); }}
  };
  return {args, api, events};
}

test('bootstraps once, comments before pinning, and reuses without repinning', async () => {
  const {args, events} = fixture();
  await run(args);
  await run(args);
  assert.deepEqual(events, ['create', 'comment', 'pin', 'comment']);
});

test('ignores pull requests and closed issues', async () => {
  const {args, events} = fixture([
    {number: 1, state: 'open', pull_request: {}}, {number: 2, state: 'closed'},
    {number: 7, state: 'open'}
  ]);
  await run(args);
  assert.deepEqual(events, ['comment']);
});

test('creates a missing label', async () => {
  const {args, api, events} = fixture();
  api.getLabel = async () => { throw {status: 404}; };
  await run(args);
  assert.deepEqual(events, ['label', 'create', 'comment', 'pin']);
});

test('propagates non-404 label errors', async () => {
  const {args, api, events} = fixture();
  const error = new Error('service unavailable');
  error.status = 503;
  api.getLabel = async () => { throw error; };
  await assert.rejects(run(args), error);
  assert.deepEqual(events, []);
});

test('pin failure warns after posting and still succeeds', async () => {
  const {args, events} = fixture();
  args.github.graphql = async () => { events.push('pin'); throw new Error('pin denied'); };
  assert.equal(await run(args), 7);
  assert.deepEqual(events, ['create', 'comment', 'pin', 'warning']);
});
