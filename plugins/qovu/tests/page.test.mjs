import test from 'node:test';
import assert from 'node:assert/strict';
import {Window} from 'happy-dom';
import {createInstance} from '../src/page.mjs';
const settle=()=>new Promise(r=>setTimeout(r,20));
test('read-only mount, safe rendering, refresh and cleanup',async()=>{
 const win=new Window(); globalThis.document=win.document;
 const container=document.createElement('div'); document.body.append(container);
 const calls=[];
 const ctx={device:{rci:{query:async q=>{
  calls.push(q);
  return q.path==='show.version'?{model:'<img src=x onerror=alert(1)>',title:'5.2 Beta 4'}:{OpkgTun0:{state:'up',link:'up',address:'10.0.1.3'}};
 }}}};
 const instance=createInstance(container,ctx); await settle();
 assert.deepEqual(calls,[{path:'show.version'},{path:'show.interface'}]);
 assert.equal(container.querySelector('img'),null);
 assert.ok(container.textContent.includes('<img src=x onerror=alert(1)>'));
 assert.ok(container.textContent.includes('Интерфейс поднят'));
 assert.ok(container.textContent.includes('Не настроен в плагине'));
 container.querySelector('button').click(); await settle(); assert.equal(calls.length,4);
 instance.unmount(); assert.equal(container.children.length,0); win.happyDOM.abort();
});
test('transport failure is visible, no raw error or false success',async()=>{
 const win=new Window(); globalThis.document=win.document;
 const container=document.createElement('div');
 const instance=createInstance(container,{device:{rci:{query:async()=>{throw new Error('secret-error-body');}}}});
 await settle();
 assert.ok(container.textContent.includes('Состояние недоступно'));
 assert.ok(!container.textContent.includes('secret-error-body'));
 assert.equal(container.querySelector('button').disabled,false);
 instance.unmount(); win.happyDOM.abort();
});
test('unmount aborts pending requests',async()=>{
 const win=new Window(); globalThis.document=win.document;
 const container=document.createElement('div'); let aborted=0;
 const instance=createInstance(container,{device:{rci:{query:(_q,{signal})=>new Promise((_r,reject)=>signal.addEventListener('abort',()=>{aborted++;reject(new Error('abort'));}))}}});
 instance.unmount(); await settle(); assert.equal(aborted,2); assert.equal(container.children.length,0); win.happyDOM.abort();
});
