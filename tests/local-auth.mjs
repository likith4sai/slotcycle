// Local, opt-in integration test. Creates two anonymous users in a disposable stack.
import assert from 'node:assert/strict'
import { configuration, SessionClient } from '../apps/web/src/session.ts'

const config = configuration(process.env.VITE_SUPABASE_URL, process.env.VITE_SUPABASE_PUBLISHABLE_KEY)
if (!config) throw Error('Configure apps/web/.env.local with a local URL and publishable key first.')
function client() {
  const store = new Map()
  return new SessionClient(config, {
    getItem: key => store.get(key) ?? null,
    setItem: (key,value) => store.set(key,value),
    removeItem: key => store.delete(key),
  })
}
const a = client(), b = client()
async function denied(action) {
  await assert.rejects(action, /Session unavailable/)
}
try {
  const first = await a.guest()
  const second = await b.guest()
  assert.equal(first.kind,'demo')
  assert.equal(second.kind,'demo')
  assert.notEqual(first.scope,second.scope)
  const repeat = await Promise.all([a.command('open_session'), a.command('open_session')])
  for (const ctx of repeat) assert.deepEqual(ctx.actors,first.actors)
  await denied(b.command('switch_demo',{expected_scope:second.scope,target_actor:first.actors.holder}))
  await denied(b.command('reset_demo',{expected_scope:first.scope}))
  const switched = await a.command('switch_demo',{expected_scope:first.scope,target_actor:first.actors.holder})
  assert.equal(switched.active,'holder')
  const next = await a.command('reset_demo',{expected_scope:first.scope})
  assert.notEqual(next.scope,first.scope)
  assert.equal(next.active,'seeker')
  await denied(a.command('reset_demo',{expected_scope:first.scope}))
  assert.deepEqual((await b.command('open_session')).actors,second.actors)
} finally {
  const outcomes = await Promise.allSettled([a.signOut(),b.signOut()])
  assert.ok(outcomes.every(o=>o.status === 'fulfilled'),'Could not confirm local logout')
}
console.log('PASS: real local GoTrue / PostgREST guest isolation, switch, reset, stale scope and logout')
