// Exercise only the loopback stack already checked by the guest harness.
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'

export async function checkOffer(config,a,b,first,second) {
  async function rpc(client,name,body,denied = false) {
    const response = await fetch(config.origin + '/rest/v1/rpc/' + name, {
      method:'POST', headers:{ apikey:config.key, Authorization:'Bearer ' + client.saved.access,
        'Content-Profile':'api', 'Content-Type':'application/json' },
      body:JSON.stringify(body), redirect:'error', signal:AbortSignal.timeout(15000),
    })
    const result = await response.json()
    if (denied) {
      assert.equal(response.status,403,name + ' should reject a foreign or inactive actor')
      return
    }
    assert.ok(response.ok,name + ' failed ' + response.status + ' ' + result.code + ' ' + result.message)
    return result
  }
  const seeker = {expected_scope:first.scope, expected_actor:first.actors.seeker}
  const owner = {...seeker, expected_actor:first.actors.holder}
  const outsider = {expected_scope:second.scope,expected_actor:second.actors.seeker}
  const demo = await rpc(a,'demo_offer',seeker)
  assert.equal(demo.status,'active')
  assert.equal(demo.seat_count,2)
  await rpc(b,'demo_offer',seeker,true)
  await rpc(a,'demo_offer',owner,true)
  const request = {...seeker,listing_id:demo.listing_id,expected_version:demo.version,command_key:randomUUID()}
  const pending = await rpc(a,'request_offer',request)
  assert.equal(pending.status,'pending')
  assert.deepEqual(await rpc(a,'request_offer',{...request,command_key:randomUUID()}),pending)
  assert.equal((await rpc(b,'request_offer',{...request,...outsider})).code,'NO_LONGER_AVAILABLE')
  const approval = {...owner,proposal_id:pending.proposal_id,expected_version:pending.version,command_key:randomUUID()}
  await rpc(a,'approve_proposal',approval,true)
  const switchTo = target_actor => a.command('switch_demo',{expected_scope:first.scope,target_actor})
  await switchTo(owner.expected_actor)
  const [hold,replay] = await Promise.all([rpc(a,'approve_proposal',approval),rpc(a,'approve_proposal',approval)])
  assert.equal(hold.status,'held')
  assert.deepEqual(hold,replay)
  assert.equal(Date.parse(hold.expires_at)-Date.parse(hold.server_time),300000)
  assert.equal((await rpc(a,'approve_proposal',{...approval,expected_version:2})).code,'KEY_REUSED')
  const ref = {reservation_id:hold.reservation_id}
  const finish = {...seeker,...ref,expected_version:hold.version,command_key:randomUUID()}
  assert.equal((await rpc(a,'confirm_reservation',{...finish,...owner})).code,'NO_LONGER_AVAILABLE')
  assert.equal((await rpc(b,'reservation_status',{...ref,...outsider})).code,'NO_LONGER_AVAILABLE')
  assert.equal((await rpc(b,'cancel_reservation',{...finish,...outsider})).code,'NO_LONGER_AVAILABLE')
  await switchTo(seeker.expected_actor)
  const done = await rpc(a,'confirm_reservation',finish)
  assert.equal(done.status,'completed')
  assert.deepEqual(await rpc(a,'confirm_reservation',finish),done)
  assert.equal((await rpc(a,'reservation_status',{...seeker,...ref})).status,'completed')
  assert.equal((await rpc(a,'demo_offer',seeker)).status,'completed')
  assert.equal((await rpc(a,'cancel_reservation',{...finish,command_key:randomUUID()})).code,'NO_LONGER_AVAILABLE')
  console.log('PASS: real guest offer, inactive and foreign actors, simultaneous replay and final confirmation')
  return async next => {
    await rpc(a,'confirm_reservation',finish,true)
    assert.equal((await rpc(a,'reservation_status',{
      ...ref,expected_scope:next.scope,expected_actor:next.actors.seeker,
    })).code,'NO_LONGER_AVAILABLE')
  }
}
