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
  await checkWallet(rpc,a,b,seeker,owner,outsider)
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

async function checkWallet(rpc,a,b,seeker,owner,outsider) {
  const load = (actor=seeker,client=a) => rpc(client,'marketplace',actor)
  const [first,...others] = await Promise.all(Array.from({length:6},()=>load()))
  for (const other of others) {
    assert.deepEqual(first.wallet,other.wallet)
    assert.deepEqual(first.offers,other.offers)
  }
  assert.equal(first.wallet.length,3)
  assert.equal(first.offers.length,2)
  assert.ok(first.offers.every(o=>!('booking' in o) && !('face' in o)))
  const booking = first.wallet.find(row=>row.status==='available' && row.title==='River Lights')
  assert.equal(booking.title,'River Lights')
  const switchTo = target_actor => a.command('switch_demo',{expected_scope:seeker.expected_scope,target_actor})
  await switchTo(owner.expected_actor)
  const criteria = {movie:booking.title,day:new Date(booking.startsAt+19800000).toISOString().slice(0,10),
    count:1,from:'17:30',to:'17:30',max:booking.face,near:'',prefer:'2D',
    cinemas:[booking.theatre],languages:['Telugu'],formats:['2D']}
  const watch = (operation,args,command_key=randomUUID()) =>
    rpc(a,'watch_command',{...owner,operation,args,command_key})
  const key = randomUUID()
  const saved = await watch('save',{criteria},key)
  assert.equal(saved.ok,true)
  assert.deepEqual(await watch('save',{criteria},key),saved)
  assert.equal((await watch('save',{criteria})).code,'DUPLICATE_WATCH')
  assert.equal((await watch('save',{criteria:{...criteria,to:'17:29'}})).code,'INVALID_WATCH')
  assert.equal((await load(owner)).watches[0].matches.length,0)
  assert.equal((await load(outsider,b)).watches.length,0)
  await switchTo(seeker.expected_actor)
  const body = {...seeker,booking_id:booking.booking,expected_version:0}
  const publish = total_paise => rpc(a,'publish_listing',{...body,total_paise,command_key:randomUUID()})
  for (const price of [-1,0,booking.face+1]) assert.equal((await publish(price)).code,'INVALID_PRICE')
  const intent = {...body,command_key:randomUUID(),total_paise:booking.face}
  assert.equal((await rpc(b,'publish_listing',{...intent,...outsider})).code,'NO_LONGER_AVAILABLE')
  const [one,two] = await Promise.all([rpc(a,'publish_listing',intent),rpc(a,'publish_listing',intent)])
  assert.deepEqual(one,two)
  assert.equal(one.status,'active')
  assert.equal((await publish(1)).code,'STALE_VERSION')
  assert.equal((await rpc(a,'publish_listing',{...intent,total_paise:10})).code,'KEY_REUSED')
  assert.ok(!(await load(outsider,b)).offers.some(o=>o.id===one.listing_id))
  await switchTo(owner.expected_actor)
  const view = await load(owner)
  assert.deepEqual(view.watches[0].matches,[{id:one.listing_id,version:1}])
  assert.equal(view.alerts.length,1)
  assert.equal(view.activity.length,0)
  assert.equal(view.alerts[0].action,'match')
  await watch('read',{id:view.alerts[0].id})
  assert.equal((await load(owner)).alerts[0].read,true)
  const ref = {id:saved.id,version:1}
  await watch('save',{...ref,criteria,muted:true})
  assert.equal((await load(owner)).alerts.length,0)
  await watch('save',{...ref,criteria,muted:false})
  assert.equal((await load(owner)).alerts.length,1)
  assert.equal(view.offers.find(o=>o.id===one.listing_id).totalPaise,booking.face)
  assert.equal((await rpc(a,'revise_listing',{...intent,...owner,expected_version:1,command_key:randomUUID()})).code,'NO_LONGER_AVAILABLE')
  const request = await watch('request',{...ref,listing:one.listing_id,listingVersion:1})
  assert.equal(request.status,'pending')
  await switchTo(seeker.expected_actor)
  const seller = await load()
  assert.equal(seller.watches.length,0)
  assert.equal(seller.demand[one.listing_id],1)
  const revised = await rpc(a,'revise_listing',{...body,total_paise:1,expected_version:1,command_key:randomUUID()})
  assert.equal(revised.version,2)
  assert.equal((await load()).activity.find(p=>p.id===request.proposal_id).status,'changed')
  const withdraw = expected_version => rpc(a,'withdraw_listing',{...body,expected_version,command_key:randomUUID()})
  assert.equal((await withdraw(1)).code,'STALE_VERSION')
  assert.equal((await withdraw(2)).status,'withdrawn')
  await switchTo(owner.expected_actor)
  assert.ok(!(await load(owner)).offers.some(o=>o.id===one.listing_id))
  assert.equal((await load(owner)).alerts.filter(x=>x.action==='match').length,0)
  assert.equal((await watch('request',{...ref,listing:one.listing_id,listingVersion:1})).code,'STALE_VERSION')
  assert.equal((await watch('close',ref)).ok,true)
  assert.equal((await load(owner)).watches.length,0)
  console.log('PASS: saved watch, zero results, inclusive bounds, private demand, mute, deduplication and stale alert')
  await switchTo(seeker.expected_actor)
  assert.equal((await rpc(a,'publish_listing',{...intent,expected_version:3,command_key:randomUUID()})).version,4)
  assert.equal((await withdraw(4)).status,'withdrawn')
  console.log('PASS: private wallets, price limits, versioning, concurrent publish, discovery, edit and withdrawal')
}
