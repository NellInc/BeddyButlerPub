'use strict';
const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs');
const events={},docEvents={};let observe,changed;
const reduced={matches:false,addEventListener:(_,fn)=>changed=fn};
const hosts=['shy','insistent','zombie'].map(avatar=>({dataset:{avatar},classes:new Set(),append(child){this[child.className==='avatar-rig'?'frame':'toggle']=child}}));
hosts.forEach(h=>h.classList={add:c=>h.classes.add(c),remove:c=>h.classes.delete(c)});
const document={hidden:false,querySelectorAll:()=>hosts,addEventListener:(n,f)=>docEvents[n]=f,createElement:()=>({attributes:{},setAttribute(n,v){this.attributes[n]=v},addEventListener(_,fn){this.press=fn},contentWindow:{messages:[],postMessage(m){this.messages.push(m)}},remove(){this.removed=true}})};
vm.runInNewContext(fs.readFileSync(__dirname+'/../Website/assets/avatar-rig/website.js','utf8'),{document,window:{addEventListener:(n,f)=>events[n]=f},location:{origin:'http://localhost'},matchMedia:()=>reduced,encodeURIComponent,IntersectionObserver:class{constructor(fn){observe=fn}observe(){}}});
assert(hosts.every(h=>!h.frame));
observe(hosts.map(target=>({target,isIntersecting:true})));
for(const h of hosts){assert(h.frame.src.endsWith('avatar='+h.dataset.avatar));events.message({origin:'http://localhost',source:h.frame.contentWindow,data:{type:'butler-ready'}});assert(h.classes.has('rig-ready'))}
document.hidden=true;docEvents.visibilitychange();assert(hosts.every(h=>h.frame.contentWindow.messages.at(-1).playing===false));
document.hidden=false;docEvents.visibilitychange();assert(hosts.every(h=>h.frame.contentWindow.messages.at(-1).playing===true));
const playing=()=>hosts.map(h=>h.frame.contentWindow.messages.at(-1).playing);
const toggles=hosts.map(h=>h.toggle);assert(toggles.every(t=>t.attributes['aria-label']==='Pause animations'));
toggles[2].press();assert.deepEqual(playing(),[false,false,false]);assert(toggles.every(t=>t.attributes['aria-label']==='Play animations'));
observe([{target:hosts[0],isIntersecting:true}]);docEvents.visibilitychange();assert.deepEqual(playing(),[false,false,false]);
toggles[0].press();assert.deepEqual(playing(),[true,true,true]);assert(toggles.every(t=>t.attributes['aria-label']==='Pause animations'));
observe([{target:hosts[0],isIntersecting:false}]);assert.equal(hosts[0].frame.contentWindow.messages.at(-1).playing,false);
events.message({origin:'http://localhost',source:hosts[1].frame.contentWindow,data:{type:'butler-unavailable'}});assert(!hosts[1].classes.has('rig-ready'));assert(hosts[1].frame.removed);
docEvents.visibilitychange();observe([{target:hosts[1],isIntersecting:true}]);assert(hosts[1].frame.removed);
reduced.matches=true;changed();assert(hosts.every(h=>!h.classes.has('rig-ready')&&h.frame.removed));
reduced.matches=false;changed();assert(!hosts[2].frame.removed);assert(hosts[1].frame.removed);
assert(hosts.every((h,i)=>h.toggle===toggles[i]),'One pause button for each card');
console.log('Avatar loader passed: three personalities, lazy initialization, visibility pause, pause button, sticky GPU fallback, Reduced Motion.');

// Load the browser module without changing the project's Node module type.
(async () => {
  const module = fs.readFileSync(__dirname+'/../Website/assets/avatar-rig/nb3-expression-overlay.js');
  const {createPerformance} = await import('data:text/javascript;base64,' + module.toString('base64'));
  const onsets = new Set();
  for (const [role, name] of ['shy','insistent','zombie'].entries()) {
    const step = createPerformance(name);
    const lids = new Set();
    let onset = null;
    for (let i=0; i<480; i++) {
      const {act,pose,zombie} = step(i/60, i ? 1/60 : 0, i>=6 && i<360, 1);
      assert([...act,...pose].every(Number.isFinite));
      assert.equal(pose[3], role);
      if (name !== 'zombie') assert.deepEqual([...zombie], [0,0]);
      if (i===0) assert.equal(act[0], 0);
      if (i===120) assert(act[1]>.99);
      if (i===479) assert(act[1]<.01);
      if (i<360) {
        lids.add(act[0]>.74 ? 2 : act[0]>.12 ? 1 : 0);
        if (act[0]>.74 && onset===null) onset=i;
      }
    }
    assert.equal(lids.size,3,'Speech must allow open, half and closed lids');
    onsets.add(onset);
  }
  assert.equal(onsets.size,3,'Butlers should not blink in unison');
  for (const fps of [20, 30, 60, 120]) {
    const step = createPerformance('zombie');
    for (const speaking of [false, true]) {
      let closed = false, blinks = 0;
      for (let i=0; i<24*fps; i++) {
        const frame = (speaking ? 24*fps : 0) + i;
        const {act,zombie} = step(frame/fps, 1/fps, speaking, 1);
        assert.equal(zombie[0],act[0],`Zombie eyelids diverged at ${fps} fps, frame ${frame}`);
        if (!speaking) assert.equal(zombie[1],0,'No grin before speech');
        if (act[0]>.74) closed = true;
        if (closed && act[0]<.12) {
          blinks++;
          closed = false;
        }
      }
      assert(blinks>=4, `Expected repeated full blinks at ${fps} fps (speaking: ${speaking})`);
    }
  }
  const speak = createPerformance('zombie');
  const smiles = Array.from({length:240}, (_,i)=>speak(i/60,1/60,i<216,1).zombie[1]);
  assert.equal(smiles[8],1, 'Prompt full grin');
  assert.equal(smiles[60],0, 'Let the grin settle between beats');
  assert.equal(smiles[210],1, 'Return to the grin during longer phrases');
  assert(smiles[219]>0 && smiles[219]<1 && smiles[225]===0,'Ease out on pause');
  console.log('Portrait timing passed: independent actors, synchronised eyelids at rest and during speech, grin and release.');
})().catch(error=>{console.error(error);process.exitCode=1});
