// Runs only in the explicit verifier page, after the host's candidate gate.
// Drive real DOM controls; use RPC reads only to independently verify state.
import { apiPost, getSetting, type PlanningCandidateClient } from '@taskly/core';
const pause=(ms:number)=>new Promise<void>(r=>setTimeout(r,ms));
function assert(ok:unknown, message:string):asserts ok {if(!ok)throw new Error(message);}
async function until(test:()=>boolean|Promise<boolean>, label:string){
  const end=Date.now()+12000;
  while(Date.now()<end){if(await test())return;await pause(100);}
  throw new Error('Timed out: '+label);
}
function get<T extends HTMLElement>(selector:string):T {
  const e=document.querySelector<T>(selector);assert(e,'Missing '+selector);return e;
}
const idle=()=>!document.querySelector('.planning-shell[aria-busy="true"]');
const report=(id:string,ok:boolean,detail:string)=>apiPost<boolean>('api/host/e2e_report',{id:'planning-'+id,ok,detail});
export async function runPlanningE2E(day:string,api:PlanningCandidateClient){
  // Additional host gate prevents normal pages from running the harness.
  try{await apiPost('api/host/e2e',{});}catch{return;}
  let stage='capture';
  const title='Planning verifier task';
  const renamed='Planning verifier recurring task';
  try{
    await until(()=>idle(),'initial workspace');
    const capture=get<HTMLInputElement>('#planningCapture');
    capture.value=title;get<HTMLButtonElement>('#planningAdd').click();
    let id=0;
    await until(async()=>{if(!idle())return false;const s=await api.snapshot(day,'today');id=s.tasks.find(t=>t.title===title)?.id??0;return id>0&&!!document.querySelector('[data-task-id="'+id+'"]');},'capture persisted');
    await report(stage,true,'created by real quick-add handler');
    const row=()=>get<HTMLElement>('[data-task-id="'+id+'"]');
    stage='detail';
    row().querySelector<HTMLButtonElement>('.task-open')!.click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'open detail');
    get<HTMLInputElement>('#detail [name=title]').value=renamed;
    get<HTMLTextAreaElement>('#detail [name=notes]').value='verified note';
    get<HTMLSelectElement>('#detail [name=repeat]').value='weekly';
    get<HTMLButtonElement>('#detail button[type=submit]').click();
    await until(async()=>idle()&&!get<HTMLDialogElement>('#detail').open&&(await api.detail(id)).title===renamed,'save detail');
    const saved=await api.detail(id);assert(saved.notes==='verified note'&&saved.plan.recurrence==='weekly','detail mismatch');
    await report(stage,true,'atomic detail saved');
    stage='focus';
    row().querySelector<HTMLButtonElement>('.focus-toggle')!.click();
    await until(async()=>idle()&&(await api.snapshot(day,'today')).focus.includes(id),'focus persisted');
    await report(stage,true,'focus stored');
    stage='undo';
    row().querySelector<HTMLButtonElement>('.task-open')!.click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'reopen detail');
    get<HTMLButtonElement>('#planningDelete').click();
    await until(async()=>idle()&&!(await api.snapshot(day,'all')).tasks.some(t=>t.id===id),'delete persisted');
    get<HTMLButtonElement>('#planningUndo').click();
    await until(async()=>idle()&&(await api.snapshot(day,'all')).tasks.some(t=>t.id===id),'undo persisted');
    assert((await api.detail(id)).title===renamed,'undo lost identity');
    await report(stage,true,'original ID restored');
    stage='repeat';
    row().querySelector<HTMLButtonElement>('.check-task')!.click();
    await until(async()=>idle()&&(await api.detail(id)).completed,'complete persisted');
    const all=await api.snapshot(day,'all');
    assert(all.tasks.filter(t=>t.title===renamed&&!t.completed).length===1,'expected one successor');
    await report(stage,true,'exactly one recurring successor');
    stage='search';
    get<HTMLInputElement>('#planningSearch').value='verified note';
    get<HTMLButtonElement>('#planningSearchSubmit').click();
    await until(()=>idle()&&!!document.querySelector('[data-task-id="'+id+'"]'),'search completed history');
    assert(document.querySelectorAll('[data-task-id]').length===2,'search must include history and successor');
    get<HTMLButtonElement>('#planningSearchClear').click();
    await until(()=>idle()&&!document.querySelector('[data-task-id="'+id+'"]'),'clear search');
    await report(stage,true,'notes search includes completed history; clear restores Today');
    stage='order';
    const aTitle='Planning order A',bTitle='Planning order B';
    for(const title of [aTitle,bTitle]){
      capture.value=title;get<HTMLButtonElement>('#planningAdd').click();
      await until(async()=>idle()&&(await api.snapshot(day,'today')).tasks.some(t=>t.title===title),'create '+title);
    }
    const today=await api.snapshot(day,'today');
    const a=today.tasks.find(t=>t.title===aTitle),b=today.tasks.find(t=>t.title===bTitle);
    assert(a&&b,'missing order fixtures');
    const sort=get<HTMLSelectElement>('#planningSort');sort.value='manual';sort.dispatchEvent(new Event('change',{bubbles:true}));
    get<HTMLButtonElement>('[data-task-id="'+b.id+'"] [data-move=up]').click();
    await until(async()=>{if(!idle())return false;const snap=await api.snapshot(day,'today');const ar=snap.tasks.find(t=>t.id===a.id)?.rank,br=snap.tasks.find(t=>t.id===b.id)?.rank;return ar!=null&&br!=null&&br<ar;},'manual order persisted');
    const ids=Array.from(document.querySelectorAll<HTMLElement>('[data-task-id]')).map(x=>Number(x.dataset.taskId));
    assert(ids.indexOf(b.id)<ids.indexOf(a.id),'manual order not rendered');
    await report(stage,true,'manual order persisted and rendered');
    stage='cancel';
    get<HTMLButtonElement>('[data-task-id="'+a.id+'"] .task-open').click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'open cancel draft');
    get<HTMLInputElement>('#detail [name=title]').value='Unsaved draft';
    get<HTMLButtonElement>('#planningCancel').click();
    await until(()=>!get<HTMLDialogElement>('#detail').open,'cancel draft');
    assert((await api.detail(a.id)).title===aTitle,'cancel persisted draft');
    await report(stage,true,'cancel does not persist draft');
    stage='preferences';
    const beforePrefs=await api.snapshot(day,'all');
    get<HTMLButtonElement>('#planningSettingsOpen').click();
    const appearance=get<HTMLSelectElement>('#appearance');
    const language=get<HTMLSelectElement>('#planningLanguage');
    await until(()=>get<HTMLDialogElement>('#settingsDialog').open&&!appearance.disabled,'settings ready');
    const originalTheme=appearance.value;
    const originalLanguage=language.value;
    const alternate=originalTheme==='dark'?'light':'dark';
    appearance.value=alternate;appearance.dispatchEvent(new Event('change',{bubbles:true}));
    await until(async()=>!appearance.disabled&&await getSetting('theme')===alternate&&document.documentElement.dataset.tasklyTheme===alternate,'theme persisted and applied');
    appearance.value=originalTheme;appearance.dispatchEvent(new Event('change',{bubbles:true}));
    await until(async()=>!appearance.disabled&&await getSetting('theme')===originalTheme,'theme restored');
    const alternateLanguage=originalLanguage==='zh'?'en':'zh';
    language.value=alternateLanguage;language.dispatchEvent(new Event('change',{bubbles:true}));
    await until(async()=>!language.disabled&&await getSetting('language')===alternateLanguage,'language persisted');
    language.value=originalLanguage;language.dispatchEvent(new Event('change',{bubbles:true}));
    await until(async()=>!language.disabled&&await getSetting('language')===originalLanguage,'language restored');
    get<HTMLButtonElement>('#planningSettingsDone').click();
    await until(()=>!get<HTMLDialogElement>('#settingsDialog').open,'settings closed');
    assert(JSON.stringify(await api.snapshot(day,'all'))===JSON.stringify(beforePrefs),'preferences changed tasks');
    await report(stage,true,'shared preferences persisted without changing tasks');
    stage='database-export';
    get<HTMLButtonElement>('#databaseOpen').click();
    await until(()=>get<HTMLDialogElement>('#databaseDialog').open&&!get<HTMLButtonElement>('#dbExport').disabled,'open database controls');
    get<HTMLButtonElement>('#dbExport').click();
    await until(()=>get<HTMLElement>('#databaseOutcome').dataset.result==='exported','native export via visible action');
    get<HTMLButtonElement>('#dbExport').click();
    await until(()=>get<HTMLElement>('#databaseOutcome').dataset.result==='error','existing backup rejected via visible action');
    assert(get<HTMLDialogElement>('#databaseDialog').open,'error must stay visible');
    get<HTMLButtonElement>('#databaseDone').click();
    await until(()=>!get<HTMLDialogElement>('#databaseDialog').open,'close database controls');
    assert((await api.detail(a.id)).title===aTitle,'export changed task state');
    await report(stage,true,'visible backup action, collision error and unchanged task');
    await report('done',true,'candidate DOM journey completed');
  }catch(e){const msg=e instanceof Error?e.message:String(e);await report(stage,false,msg);await report('done',false,msg);}
}

/** Separate verifier phase after the original task and carrier journeys.
 * The host stages picker responses before navigation, never via page args.
 */
export async function runDatabaseE2E(day:string,api:PlanningCandidateClient,generation:number,mode:'recover'|'upgrade'|'select'|'new'|'new-cancel'){
  try{await apiPost('api/host/e2e',{});}catch{return;}
  const id='database-ui-'+mode;
  try{
    const old=Number(new URLSearchParams(location.search).get('planning-db-generation'));
    assert(Number.isSafeInteger(old)&&old>0,'missing verifier generation');
    await until(()=>idle(),'database workspace ready');
    const before=await api.snapshot(day,'all');
    if(mode==='select'&&generation>old){
      // This phase is reached only by a new document after selection.
      assert(before.tasks.length===0,'new database must be empty');
      assert(!document.querySelector('[data-task-id]'),'old task DOM survived');
      assert(get<HTMLInputElement>('#planningCapture').value==='','old draft survived');
      assert(!get<HTMLDialogElement>('#databaseDialog').open,'old modal survived');
      assert(before.projects.length===0,'fresh database must not require a project');
      // A real first task, through Inbox navigation and the visible capture.
      get<HTMLButtonElement>('[data-view="inbox"]').click();
      await until(()=>idle()&&!!document.querySelector('[data-view="inbox"][aria-current="page"]'),'Inbox ready');
      get<HTMLInputElement>('#planningCapture').value='First task in fresh database';
      get<HTMLButtonElement>('#planningAdd').click();
      await until(async()=>{
        if(!idle())return false;
        const snap=await api.snapshot(day,'inbox');
        const task=snap.tasks.find(t=>t.title==='First task in fresh database');
        return snap.tasks.length===1&&!!task&&task.project===null&&task.plan.schedule==='inbox'&&!!document.querySelector('[data-task-id="'+task.id+'"]');
      },'project-free first task persisted');
      await report(id,true,'fresh database rebound and first Inbox task created');
      return;
    }
    assert(generation===old,'unexpected generation before file operation');
    assert(before.tasks.length>0,'source workspace fixture missing tasks');
    get<HTMLButtonElement>('#databaseOpen').click();
    const action=mode==='recover'?'#dbRecover':mode==='upgrade'?'#dbUpgrade':mode==='select'?'#dbSelect':'#dbNew';
    await until(()=>get<HTMLDialogElement>('#databaseDialog').open&&!get<HTMLButtonElement>(action).disabled,'database operation enabled');
    if(mode==='select'){
      get<HTMLButtonElement>(action).click();
      // On success this document unloads; the next boot reports the
      // verdict. If it stays alive, report the visible error or timeout.
      await until(()=>get<HTMLElement>('#databaseOutcome').dataset.result==='error','selection did not reload');
      throw new Error(get<HTMLElement>('#databaseOutcome').textContent||'selection failed');
    }
    get<HTMLButtonElement>(action).click();
    const expected=mode==='new-cancel'?'cancelled':'prepared';
    await until(()=>[expected,'error'].includes(get<HTMLElement>('#databaseOutcome').dataset.result||''),'database preparation outcome');
    assert(get<HTMLElement>('#databaseOutcome').dataset.result===expected,get<HTMLElement>('#databaseOutcome').textContent||'preparation failed');
    assert(JSON.stringify(await api.snapshot(day,'all'))===JSON.stringify(before),'copy changed current database');
    get<HTMLButtonElement>('#databaseDone').click();
    await until(()=>!get<HTMLDialogElement>('#databaseDialog').open,'close database dialog');
    await report(id,true,mode==='new-cancel'?'creation cancelled without changing workspace':'database prepared without switching current workspace');
  }catch(e){await report(id,false,e instanceof Error?e.message:String(e));}
}

/** Unbound startup fixtures are owned by the isolated native verifier.
 * Never interpret a query parameter as permission to modify a database. */
export async function runStartupE2E(expected:string){
  try{await apiPost('api/host/e2e',{});}catch{return;}
  const id='startup-'+expected;
  try{
    const gate=get<HTMLElement>('#databaseGate');
    assert(gate.dataset.mode===expected,'unexpected startup mode: '+gate.dataset.mode);
    assert(!document.querySelector('#planningCapture'),'task capture visible without a database');
    assert(!document.querySelector('[data-task-id]'),'task rows visible without a database');
    assert(!get<HTMLButtonElement>('#databaseGateRetry').disabled,'retry unavailable');
    if(expected==='selection-invalid'){
      assert(!document.querySelector('#databaseGateOpen'),'invalid selection exposes management actions');
    }else{
      get<HTMLButtonElement>('#databaseGateOpen').click();
      const target=expected==='legacy-present'?'#dbUpgrade':'#dbSelect';
      await until(()=>get<HTMLDialogElement>('#databaseDialog').open&&!get<HTMLButtonElement>(target).disabled&&document.activeElement===get<HTMLButtonElement>(target),'contextual management action');
      assert(get<HTMLButtonElement>('#dbExport').disabled,'export allowed without a connection');
      get<HTMLButtonElement>('#databaseDone').click();
      await until(()=>!get<HTMLDialogElement>('#databaseDialog').open,'close management');
    }
    await report(id,true,'startup state and available actions verified');
  }catch(e){await report(id,false,e instanceof Error?e.message:String(e));}
}
