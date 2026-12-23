// Local, opt-in integration test. Creates two anonymous users in a disposable stack.
import { checkOffer } from './local-offer.mjs'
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
// Send requests through the same loopback API as the UI. A missing endpoint
// and a denied schema have different expected responses from PostgREST.
async function expectDenied(path, profile, token, statuses) {
  const rpc = path.startsWith('rpc/')
  const headers = {
    apikey:config.key, 'Content-Type':'application/json',
    [rpc ? 'Content-Profile' : 'Accept-Profile']:profile,
  }
  if (token) headers.Authorization = 'Bearer ' + token
  const response = await fetch(config.origin + '/rest/v1/' + path, {
    method:rpc ? 'POST' : 'GET', headers, body:rpc ? '{}' : undefined,
    redirect:'error', signal:AbortSignal.timeout(10000),
  })
  assert.ok(statuses.includes(response.status), profile + '/' + path + ' returned ' + response.status)
  await response.body?.cancel()
}
try {
  const [first, second] = await Promise.all([a.guest(), b.guest()])
  assert.equal(first.kind,'demo')
  assert.equal(second.kind,'demo')
  assert.notEqual(first.scope,second.scope)
  await expectDenied('rpc/open_session','api',null,[401,403])
  await expectDenied('actors','private',a.saved.access,[406])
  await expectDenied('scopes','api',b.saved.access,[404])
  await expectDenied('rpc/identity_command','sc_internal',a.saved.access,[406])
  const repeat = await Promise.all([a.command('open_session'), a.command('open_session')])
  for (const ctx of repeat) assert.deepEqual(ctx.actors,first.actors)
  await denied(b.command('switch_demo',{expected_scope:second.scope,target_actor:first.actors.holder}))
  await denied(b.command('reset_demo',{expected_scope:first.scope}))
  const ctx={expected_scope:first.scope,expected_actor:first.actors.seeker}
  const listing=(await a.rpc('marketplace',ctx)).offers[0]
  const report={...ctx,operation:'report',subject_id:listing.id,expected_version:listing.version,reason_code:'duplicate',command_key:crypto.randomUUID()}
  await denied(a.rpc('safety_command',{...report,operation:'remove'}))
  await denied(a.rpc('request_account_deletion',ctx))
  await denied(b.rpc('safety_command',report))
  assert.equal((await a.rpc('marketplace',ctx)).reviews,null)
  for (let i=0;i<5;i++) {
    const result=await a.rpc('safety_command',{...report,command_key:crypto.randomUUID()})
    if (i===0) assert.equal(result.ok,true)
    else assert.equal(result.code,'ALREADY_REPORTED')
  }
  await assert.rejects(a.rpc('safety_command',{...report,command_key:crypto.randomUUID()}),/Try again in [0-9]+ seconds/)
  console.log('PASS: scoped reporting, moderator denial and HTTP rate limiting')
  const verifyReset = await checkOffer(config,a,b,first,second)
  const switched = await a.command('switch_demo',{expected_scope:first.scope,target_actor:first.actors.holder})
  assert.equal(switched.active,'holder')
  // Two windows reset the same generation. Exactly one transition can win.
  const attempts = await Promise.allSettled([
    a.command('reset_demo',{expected_scope:first.scope}),
    a.command('reset_demo',{expected_scope:first.scope}),
  ])
  const winners = attempts.filter(outcome => outcome.status === 'fulfilled')
  assert.equal(winners.length, 1)
  assert.match(attempts.find(outcome => outcome.status === 'rejected').reason.message, /Session unavailable/)
  const next = winners[0].value
  assert.equal((await a.command('open_session')).scope, next.scope)
  await denied(a.command('switch_demo',{expected_scope:next.scope,target_actor:first.actors.holder}))
  await verifyReset(next)
  assert.notEqual(next.scope,first.scope)
  assert.equal(next.active,'seeker')
  await denied(a.command('reset_demo',{expected_scope:first.scope}))
  assert.deepEqual((await b.command('open_session')).actors,second.actors)
  // A client previously signed into this disposable test account still has
  // the old access token. The server must reject it immediately after logout.
  const oldToken = a.saved.access
  await a.signOut()
  assert.equal(a.saved,null)
  await expectDenied('rpc/open_session','api',oldToken,[401,403])
  assert.deepEqual((await b.command('open_session')).actors,second.actors)
} finally {
  const outcomes = await Promise.allSettled([a.signOut(),b.signOut()])
  assert.ok(outcomes.every(o=>o.status === 'fulfilled'),'Could not confirm local logout')
}
console.log('PASS: real local GoTrue / PostgREST schema restrictions, guest isolation, switch, concurrent reset, stale scope and server-side logout')
