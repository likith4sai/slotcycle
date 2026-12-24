import { test } from 'node:test'
import assert from 'node:assert/strict'
import { configuration, SessionClient, parseIdentity } from '../apps/web/src/session.ts'

const conf = configuration('http://127.0.0.1:54321', 'sb_publishable_local', 'true')
const scope = crypto.randomUUID()
const demo = { kind: 'demo', scope, active: 'seeker', actors: { seeker: crypto.randomUUID(), holder: crypto.randomUUID() }, idle_until: new Date(Date.now()+86400000).toISOString() }
const member = { scope, kind: 'shared', active: 'member', actors: { member: crypto.randomUUID() }, idle_until: null }
const tokens = { access_token:'stub-access', refresh_token:'stub-refresh', expires_in:3600 }
function client(t, responses) {
  const memory=new Map()
  const store={get length(){return memory.size},key:i=>[...memory.keys()][i],getItem:k=>memory.get(k) ?? null, setItem:(k,v)=>memory.set(k,v), removeItem:k=>memory.delete(k) }
  const calls=[]
  t.mock.method(globalThis,'fetch',async (url, init)=>{
    calls.push({url, ...init})
    const data=responses.shift()
    if (data instanceof Error) throw data
    if (data instanceof Response) return data
    assert.ok(data, 'unexpected fetch')
    return Response.json(data)
  })
  return { auth:new SessionClient(conf,store), calls }
}
test('no credentials means preview only, remote hosts and privileged keys rejected',()=>{
  assert.equal(configuration(), null)
  for (const [url,key] of [['https://example.com',conf.key],[conf.origin,'sb_secret_test'],[conf.origin,''],[conf.origin+'@example.com',conf.key]])
    assert.throws(()=>configuration(url,key))
})
test('identity accepts only exact demo and member actor sets',()=>{
  for (const valid of [member,demo]) assert.deepEqual(parseIdentity(valid),valid)
  for (const bad of [null,{...demo,active:'admin'},{...demo,actors:member.actors},{...member,kind:'demo'},
    {...demo,actors:{...demo.actors,holder:demo.actors.seeker}},{...demo,idle_until:null}]) assert.throws(()=>parseIdentity(bad))
})
test('guest bootstrap, re-use, private API profile and sign-out',async t=>{
  const {auth,calls}=client(t,[tokens,demo,demo,{}])
  assert.deepEqual(await auth.guest(),demo)
  await auth.guest()
  assert.equal(calls.length,3)
  assert.equal(calls[0].headers.Authorization,undefined)
  assert.equal(calls[1].headers.Authorization,'Bearer stub-access')
  assert.equal(calls[1].headers['Content-Profile'],'api')
  assert.equal(calls[1].body,'{}')
  await auth.signOut()
  assert.equal(auth.saved,null)
  await assert.rejects(auth.command('open_session'))
  assert.equal(calls.length,4)
})
test('rotates a short-lived session before accessing the database',async t=>{
  const {auth,calls}=client(t,[{...tokens,expires_in:5},{...tokens,access_token:'new-token'},demo])
  await auth.guest()
  assert.match(calls[1].url,/grant_type=refresh_token/)
  assert.equal(calls[2].headers.Authorization,'Bearer new-token')
})
test('invalid, rate-limited and missing session data never create a guest identity',async t=>{
  const {auth}=client(t,[new Response('secret',{status:429}),{}])
  await assert.rejects(auth.guest(), /Too many/)
  await assert.rejects(auth.guest(),/Invalid session/)
  assert.equal(auth.saved,null)
})
test('lost response on logout still clears the tab',async t=>{
  const {auth}=client(t,[tokens,demo,new Error('offline')])
  await auth.guest()
  await assert.rejects(auth.signOut())
  assert.equal(auth.saved,null)
})
test('Google exchange requires a pending one-use PKCE verifier',async t=>{
  const {auth,calls}=client(t,[tokens,member,{}])
  await assert.rejects(auth.callback('unsolicited'))
  assert.equal(calls.length,0)
  const url = new URL(await auth.googleUrl('http://127.0.0.1:5173'))
  assert.equal(url.searchParams.get('provider'),'google')
  assert.equal(url.searchParams.get('code_challenge_method'),'s256')
  assert.equal(url.searchParams.has('code_verifier'),false)
  assert.deepEqual(await auth.callback('sample-code'),member)
  assert.equal(JSON.parse(calls[0].body).auth_code,'sample-code')
  await auth.signOut()
  await assert.rejects(auth.callback('sample-code'))
  assert.equal(calls.length,3)
})

test('retirement requires a member and clears only app state after server acknowledgement',async t=>{
  const {auth,calls}=client(t,[tokens,demo,{ok:false},{ok:true,status:'queued'}])
  await auth.guest()
  auth.storage.setItem('offer:scope:actor','draft')
  auth.storage.setItem('discovery','search')
  auth.storage.setItem('unrelated','keep')
  await assert.rejects(auth.deleteAccount(demo))
  await assert.rejects(auth.deleteAccount(member))
  assert.ok(auth.saved)
  await auth.deleteAccount(member)
  assert.deepEqual(JSON.parse(calls.at(-1).body),{expected_scope:member.scope,expected_actor:member.actors.member})
  assert.equal(auth.saved,null)
  assert.equal(auth.storage.getItem('offer:scope:actor'),null)
  assert.equal(auth.storage.getItem('discovery'),null)
  assert.equal(auth.storage.getItem('unrelated'),'keep')
})

test('hosted guest is bound to the exact project, app origin and verification token',async t=>{
  const site='https://demo.example.org'
  const host={project:'abcdefghij1234567890',site,current:site,captcha:'public_site_key'}
  const url='https://'+host.project+'.supabase.co'
  for (const other of [{...host,current:site+'.evil.test'},{...host,captcha:''},{...host,project:'z'.repeat(20)}])
    assert.throws(()=>configuration(url,conf.key,'false',other))
  assert.throws(()=>configuration(conf.origin,conf.key,'false',host))
  assert.throws(()=>configuration(url+'.invalid',conf.key,'false',host))
  const {auth,calls}=client(t,[tokens,demo])
  auth.config=configuration(url,conf.key,'false',host)
  await assert.rejects(auth.guest(),/verification/)
  assert.equal(calls.length,0)
  await auth.guest('challenge')
  assert.deepEqual(JSON.parse(calls[0].body),{data:{},gotrue_meta_security:{captcha_token:'challenge'}})
})

test('simultaneous reads share one refresh and expired credentials release the sign-in screen',async t=>{
  const {auth,calls}=client(t,[{...tokens,expires_in:1},{...tokens,expires_in:1},demo,tokens,demo,demo,new Response('',{status:401})])
  await auth.guest()
  await Promise.all([auth.command('open_session'),auth.command('open_session')])
  assert.equal(calls.filter(call=>call.url.includes('refresh_token')).length,2)
  let expired=false
  auth.expired=()=>{ expired=true }
  await assert.rejects(auth.command('open_session'),/Sign in/)
  assert.equal(auth.saved,null)
  assert.ok(expired)
})

test('a forbidden operation leaves valid credentials available for permitted actions', async t=>{
  const {auth}=client(t,[tokens,demo,new Response('',{status:403}),demo])
  await auth.guest()
  await assert.rejects(auth.rpc('safety_command',{}),/Session unavailable/)
  assert.deepEqual(await auth.command('open_session'),demo)
})
