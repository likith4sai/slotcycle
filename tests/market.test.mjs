import { test } from 'node:test'
import assert from 'node:assert/strict'
import { paise, splitPrice, discover, blank, snapshot, currentSwap, swapLegs, priority, deadline } from '../apps/web/src/market.ts'
import { sampleShows } from '../apps/web/src/catalog.ts'

test('decimal prices and split previews preserve every paise',()=>{
  assert.equal(paise('0.01'),1)
  assert.equal(paise('215.50'),21550)
  for(const value of ['','-1','2.345','1e2','1,20','0x1','Infinity','3.'])
    assert.equal(paise(value),null)
  assert.deepEqual(splitPrice(10000,3),[3334,3333,3333])
})

test('market filters intersect with inclusive time and budget boundaries in IST',()=>{
  const now = Date.parse('2026-12-31T08:00:00Z')
  const shows = sampleShows(now)
  const f = {...blank,from:'16:00',to:'16:00',max:'600.00',language:'Telugu',format:'2D',count:'2',theatre:shows[0].theatre}
  assert.deepEqual(discover(shows,f,now),[shows[0]])
  for(const delta of [{from:'16:01'},{to:'15:59'},{max:'599.99'},{count:'1'},{max:'NaN'},{format:'3D'}])
    assert.deepEqual(discover(shows,{...f,...delta},now),[])
})

test('same-time offers sort by total and then stable identifier',()=>{
  const now = Date.now()
  const item = sampleShows(now)[0]
  const tie = [{...item,id:'z'},{...item,id:'b',totalPaise:1},{...item,id:'a'}]
  assert.deepEqual(discover(tie,blank,now).map(s=>s.id),['b','a','z'])
  assert.throws(()=>snapshot({serverTime:now,wallet:[],offers:[{}],activity:[]}))
})


test('reciprocal match opens only for the current owned version and both cutoffs',()=>{
  const now=Date.parse('2026-12-31T08:00:00Z')
  const [other,original]=sampleShows(now)
  const own={...original,id:'own',booking:'booking',version:2,status:'active',face:original.totalPaise,
    swapPreferences:{from:'00:00',to:'23:59',near:'',cinemas:[]}}
  const match={own:own.id,ownVersion:2,other:{...other,version:1,status:'active'}}
  const data={wallet:[own],swapMatches:[match]}
  assert.equal(currentSwap(data,match,now),own)
  assert.equal(currentSwap(data,{...match,ownVersion:1},now),undefined)
  assert.equal(currentSwap(data,match,Math.min(own.startsAt,other.startsAt)-900000),undefined)
  assert.equal(swapLegs({...match.other,counter:own,owner:true}).give.id,other.id)
  assert.equal(swapLegs({...match.other,counter:own,owner:false}).give.id,own.id)
})

test('priority changes at the exact deadline and includes the earlier leg of a swap',()=>{
  const now=Date.now()
  const hold={startsAt:now+3600000,counter:{startsAt:now+901000},expires:now+300000,status:'held',owner:false}
  assert.equal(deadline(hold),now+1000)
  assert.equal(priority(hold,now+999),0)
  assert.equal(priority(hold,now+1000),4)
  assert.equal(priority({...hold,owner:true},now),1)
  assert.equal(priority({...hold,status:'pending',owner:true},now),2)
  assert.equal(priority({...hold,status:'pending'},now),3)
  assert.equal(priority({...hold,expires:now},now),4)
})
