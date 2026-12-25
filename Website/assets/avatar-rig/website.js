'use strict';
// Original images remain accessible and visible until a GPU-rendered frame is ready.
const reduced=matchMedia('(prefers-reduced-motion: reduce)');
const contrast=matchMedia('(prefers-contrast: more), (forced-colors: active)');
const entries=[...document.querySelectorAll('[data-avatar]')].map(host=>({host,frame:null,visible:false,unavailable:false}));
let paused=false;
function labelToggle({toggle}){toggle.setAttribute('aria-label',paused?'Play animations':'Pause animations');toggle.setAttribute('data-paused',String(paused))}
// One press stops all three Butlers. Each card has the button, so it is beside whichever one is moving.
function addToggle(entry){
 const toggle=document.createElement('button');toggle.type='button';toggle.className='motion-toggle';
 toggle.addEventListener('click',()=>{paused=!paused;for(const other of entries){if(other.toggle)labelToggle(other);update(other)}});
 entry.toggle=toggle;labelToggle(entry);entry.host.append(toggle);
}
function update(entry){
 if(reduced.matches||contrast.matches){entry.frame?.remove();entry.frame=null;entry.host.classList.remove('rig-ready');return}
 if(entry.visible&&!entry.frame&&!entry.unavailable){
  const frame=document.createElement('iframe');frame.className='avatar-rig';frame.title=`Animated ${entry.host.dataset.avatar} Butler`;frame.setAttribute('aria-hidden','true');frame.tabIndex=-1;
  frame.src=`/assets/avatar-rig/embed.html?website=1&avatar=${encodeURIComponent(entry.host.dataset.avatar)}`;entry.frame=frame;entry.host.append(frame);
  if(!entry.toggle)addToggle(entry);
 }
 entry.frame?.contentWindow?.postMessage({type:'butler-controls',playing:entry.visible&&!document.hidden&&!paused,speaking:Boolean(entry.speaking),amount:1,bones:false},location.origin);
}
window.addEventListener('message',event=>{
 if(event.origin!==location.origin)return;
 const entry=entries.find(e=>e.frame?.contentWindow===event.source);if(!entry)return;
 if(event.data?.type==='butler-ready'){entry.host.classList.add('rig-ready');update(entry)}
 if(event.data?.type==='butler-unavailable'){entry.unavailable=true;entry.host.classList.remove('rig-ready');entry.frame?.remove();entry.frame=null}
});
for(const entry of entries){
 const sample=document.getElementById?.('sample-'+entry.host.dataset.avatar);
 if(!sample)continue;
 for(const name of ['playing','waiting','pause','ended','emptied','error']){
  sample.addEventListener(name,()=>{
   entry.speaking=name==='playing'&&!sample.paused&&!sample.ended;
   update(entry);
  });
 }
}
const observer=new IntersectionObserver(changes=>{for(const change of changes){const entry=entries.find(e=>e.host===change.target);entry.visible=change.isIntersecting;update(entry)}},{threshold:0});
entries.forEach(e=>observer.observe(e.host));
for(const preference of [contrast,reduced])preference.addEventListener('change',()=>entries.forEach(update));
window.addEventListener('pageshow',()=>entries.forEach(update));
document.addEventListener('visibilitychange',()=>entries.forEach(update));
window.addEventListener('pagehide',()=>entries.forEach(e=>e.frame?.contentWindow?.postMessage({type:'butler-controls',playing:false},location.origin)));
