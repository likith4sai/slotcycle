// SlotCycle Phase 2 | Run: node SlotCycle_Reservation_Model.mjs
// Standard JavaScript only. This is a design model, not a SQL or load test.
const check = (ok, description) => { if (!ok) throw Error(description) }
const report = []
// Enumerate runnable steps for lock acquisition, validation and atomic commit.
// Transactions release locks only at commit. A blocked step is not runnable.
function explore(inputs, mode = 'sorted') {
  const ids = inputs.map(xs => mode === 'sorted' ? [...xs].sort() : [...xs])
  const locks = ids.map(xs => mode === 'unlocked' ? [] : xs)
  let complete = 0, unsafe = 0, deadlocks = 0
  function step(pc, held, valid, winners) {
    if (pc.every((v,i) => v === locks[i].length + 2)) {
      complete++
      const allocated = winners.flatMap(i => ids[i])
      if (new Set(allocated).size !== allocated.length ||
          ids.some(xs => xs.every(x => !allocated.includes(x)))) unsafe++
      return
    }
    let moved = false
    for (let i=0; i<pc.length; i++) {
      const p = pc[i], count = locks[i].length
      if (p >= count + 2) continue
      const next = [...pc], h = {...held}, v = [...valid], w = [...winners]
      if (p < count) {
        const id = locks[i][p]
        if (h[id] !== undefined) continue
        h[id] = i
      } else if (p === count) {
        v[i] = !w.some(j => ids[j].some(x => ids[i].includes(x)))
      } else {
        if (v[i]) w.push(i)
        for (const id of locks[i]) delete h[id]
      }
      next[i]++
      moved = true
      step(next, h, v, w)
    }
    if (!moved) deadlocks++
  }
  step(inputs.map(() => 0), {}, [], [])
  return {complete, unsafe, deadlocks}
}
const cases = {
  same: [['A'],['A']],
  overlap: [['A','B'],['C','B']],
  reversed: [['B','A'],['A','B']],
  triangle: [['B','A'],['C','B'],['A','C']],
  independent: [['A','B'],['C','D']],
  mixed: [['A'],['B','A'],['B']]
}
for (const [name,inputs] of Object.entries(cases)) {
  const r = explore(inputs)
  check(r.complete > 0 && !r.unsafe && !r.deadlocks, name)
  report.push(name + ': ' + r.complete + ' completed schedules, 0 unsafe, 0 deadlocked')
}
const raw = explore(cases.same, 'unlocked'), reversed = explore(cases.reversed,'given')
check(raw.unsafe > 0 && reversed.deadlocks > 0, 'negative controls')
report.push('Controls: ' + raw.unsafe + ' unsafe unlocked schedules, ' + reversed.deadlocks + ' deadlocked reverse-order branch(es)')

// Sequential lifecycle oracle. Time is injected in seconds. All state here
// belongs to one isolated scenario. No actor authorization or persistence.
function fixture(cutoffs = {A: 900, B: 500, C: 1000}) {
  const allocations = new Map(), holds = new Map(), results = new Map()
  const events = []
  function command(actor,key,op,id,ids,t) {
    const k = JSON.stringify([actor,key]), body = JSON.stringify([op,id,ids])
    const past = results.get(k)
    if (past) return past.body === body ? past.out : 'key_reused'
    function finish(out) { results.set(k, {body,out}); return out }
    function end(h,status) {
      h.status = status
      if (status !== 'completed') for (const x of h.ids) allocations.delete(x)
      events.push([h.id,status])
    }
    // Model eager reconciliation; the real system must lock both legs first.
    for (const h of holds.values()) if (h.status === 'held' && t >= h.until) end(h,'expired')
    if (op === 'approve') {
      if (holds.has(id) || ![1,2].includes(ids.length) || new Set(ids).size !== ids.length ||
          ids.some(x => !(cutoffs[x] > t) || allocations.has(x))) return finish('conflict')
      const until = Math.min(t+300,...ids.map(x => cutoffs[x]))
      holds.set(id,{id,ids:[...ids],until,status:'held'})
      for (const x of ids) allocations.set(x,id)
      events.push([id,'held'])
      return finish('held')
    }
    const h = holds.get(id)
    if (!h || h.status !== 'held') return finish('closed')
    if (!['confirm','cancel'].includes(op)) throw Error('unknown operation')
    end(h,op === 'confirm' ? 'completed' : 'cancelled')
    return finish(h.status)
  }
  return {command,allocations,events,holds}
}
const f = fixture()
const outcomes = Array.from({length:100},(_,i)=>f.command('owner','k'+i,'approve',i,['A'],0))
check(outcomes.filter(x=>x==='held').length===1 && f.events.length===1,'one winner')
check(f.command('owner','k0','approve',0,['A'],1)==='held','retry')
check(f.command('owner','k0','approve',0,['B'],2)==='key_reused','changed payload')
check(f.command('owner','pair','approve',101,['B','A'],3)==='conflict' && !f.allocations.has('B'),'partial swap')
check(f.command('requester','confirm','confirm',0,[],299)==='completed','before deadline')
check(f.command('requester','confirm','confirm',0,[],301)==='completed' && f.events.length===2,'lost response')
check(f.command('owner','new','approve',102,['A'],302)==='conflict','permanent completion')
report.push('Lifecycle: 1/100 serial approvals, retries, key conflict, no partial swap, durable completion passed')
for (const t of [499,500,501]) {
  const x=fixture()
  x.command('b','1','approve',1,['A','B'],300)
  check(x.holds.get(1).until===500,'earlier cutoff')
  const out=x.command('a','2','confirm',1,[],t)
  check(t<500 ? out==='completed' && x.allocations.size===2 : out==='closed' && !x.allocations.size,'expiry')
  if (t>=500) {
    check(x.command('b','3','approve',2,['A'],t)==='held','eligible leg reopened')
    check(x.command('b','4','approve',3,['B'],t)==='conflict','expired leg closed')
  }
}
const c=fixture()
c.command('b','1','approve',1,['A','B'],0)
check(c.command('b','2','cancel',1,[],100)==='cancelled' && !c.allocations.size,'cancel')
check(c.command('a','3','confirm',1,[],110)==='closed','late confirm')
const d=fixture()
d.command('b','1','approve',1,['A'],0)
check(d.command('a','2','confirm',1,[],300)==='closed','five-minute boundary')
report.push('Boundaries: before/at/after earliest cutoff, five-minute timeout, reopening and cancellation passed')
console.log(report.join('\n'))
