import { test } from 'node:test'
import assert from 'node:assert/strict'
import { paise, splitPrice, discover, blank, snapshot } from '../apps/web/src/market.ts'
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
