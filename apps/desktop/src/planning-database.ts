// Development-only real database dialog. Layout/tokens are shared with
// the existing planning prototype; no browser-supplied filesystem paths.
import { planningSelection, type PlanningCandidateClient } from '@taskly/core';

type Binding = { api: PlanningCandidateClient; generation: number };
type State = Awaited<ReturnType<typeof planningSelection.status>>;
type Action = 'select' | 'export' | 'recover' | 'upgrade';
const zh = navigator.language.toLowerCase().startsWith('zh');
const tr = (a: string, b: string) => zh ? a : b;
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, text?: string): HTMLElementTagNameMap[K] => {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  return node;
};
const btn = (id: string, text: string) => {
  const node = el('button', text);
  node.id = id; node.type = 'button';
  return node;
};
export function createDatabaseDialog(binding?: Binding) {
  const dialog = el('dialog'); dialog.id = 'databaseDialog';
  const title = el('h2', tr('数据库','Database')); title.id = 'databaseTitle';
  dialog.setAttribute('aria-labelledby',title.id);
  const done = btn('databaseDone',tr('完成','Done'));
  const header = el('header'); header.append(title,done);
  const stateText = el('p'); stateText.id = 'databaseState';
  const hint = el('p',tr('恢复与升级会创建新副本，不会覆盖原文件或自动切换。','Recovery and upgrade create a new copy, without overwriting the source or switching automatically.'));
  hint.className = 'meta-text';
  const actions = el('div'); actions.className = 'database-actions';
  const select = btn('dbSelect',tr('打开已有 V6 数据库','Open existing V6 database')); select.className='primary-action';
  const backup = btn('dbExport',tr('导出完整数据库备份','Export complete database snapshot'));
  const recover = btn('dbRecover',tr('从备份恢复为新数据库','Restore to a new database'));
  const upgrade = btn('dbUpgrade',tr('将 V5 升级为新副本','Upgrade V5 to a new copy'));
  const restart = btn('dbRestart',tr('重新加载工作台','Reload workspace')); restart.hidden=true;
  const outcome = el('p'); outcome.id='databaseOutcome'; outcome.setAttribute('role','status'); outcome.setAttribute('aria-live','polite');
  actions.append(select,backup,recover,upgrade,restart);
  dialog.append(header,stateText,hint,actions,outcome);
  let observed:State|undefined, pending=false, changed=false, restarting=false;
  const outcomeText = (result:string,message:string) => {
    outcome.dataset.result=result; outcome.textContent=message;
  };
  const update = () => {
    const interactive=observed?.available===true&&!changed;
    const usable=binding!==undefined&&!changed;
    select.disabled=pending||!interactive;
    backup.disabled=pending||!usable;
    recover.disabled=pending||!(interactive||usable);
    upgrade.disabled=pending||!(interactive||usable);
    restart.hidden=!changed;
    restart.disabled=pending;
    done.disabled=pending;
    if(pending) dialog.setAttribute('aria-busy','true'); else dialog.removeAttribute('aria-busy');
  };
  const reload = () => {
    // Discard all DOM, drafts, callbacks and bound clients. Do not run the
    // acceptance journey again just because the user selected a database.
    const url=new URL(location.href);
    url.searchParams.delete('planning-e2e');
    restarting=true;
    try {
      // A same-URL hash navigation is not a reliable document restart.
      // Reload explicitly so no previous workspace handlers survive.
      if(url.href===location.href)location.reload();
      else location.replace(url.href);
    }catch(e){restarting=false;throw e;}
  };
  restart.addEventListener('click',reload);
  done.addEventListener('click',()=>{if(!pending)dialog.close();});
  dialog.addEventListener('cancel',e=>{if(pending)e.preventDefault();});
  async function open() {
    if(dialog.open||pending)return;
    observed=undefined; changed=false; pending=true;
    stateText.textContent=tr('正在读取数据库状态…','Reading database state…');
    outcomeText('pending',''); update(); dialog.showModal();
    try{
      observed=await planningSelection.status();
      if(observed.available){
        changed=binding ? !observed.selected||observed.generation!==binding.generation : observed.selected;
      }
      stateText.textContent=changed?tr('数据库状态已改变。请重新加载工作台。','Database state changed. Reload the workspace.'):
        binding?tr('已连接数据库','Database connected'):
        observed.available?tr('尚未连接数据库','No database connected'):tr('数据库管理不可用','Database management is unavailable');
    }catch(e){changed=true;stateText.textContent=tr('无法确认数据库状态','Could not confirm database state');outcomeText('error',e instanceof Error?e.message:String(e));}
    finally{pending=false;update();}
  }
  async function run(action:Action) {
    if(pending||changed)return;
    const state=observed;
    if(action==='select'&&!state?.available)return;
    if(action==='export'&&!binding)return;
    if((action==='recover'||action==='upgrade')&&!state?.available&&!binding)return;
    pending=true;update();outcomeText('pending',tr('等待文件操作完成…','Waiting for file operation…'));
    try{
      if(action==='select'&&state?.available){
        const result=await planningSelection.select(state.generation);
        if(result.status==='selected'){reload();return;}
        outcomeText('cancelled',tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }else if(action==='export'&&binding){
        const result=await binding.api.exportSnapshot();
        outcomeText(result.status,result.status==='exported'?tr('完整备份已导出。','Complete snapshot exported.'):tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }else if(action==='recover'||action==='upgrade'){
        const result=state?.available
          ? await (action==='recover'?planningSelection.recoverCopy(state.generation):planningSelection.upgradeCopy(state.generation))
          : await (action==='recover'?binding!.api.recoverCopy():binding!.api.upgradeCopy());
        outcomeText(result.status,result.status==='prepared'?tr('新副本已准备。请选择打开数据库以切换。','New copy prepared. Use Open to switch.'):tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }
    }catch(e){outcomeText('error',e instanceof Error?e.message:String(e));}
    finally{if(!restarting){pending=false;update();}}
  }
  select.addEventListener('click',()=>void run('select'));
  backup.addEventListener('click',()=>void run('export'));
  recover.addEventListener('click',()=>void run('recover'));
  upgrade.addEventListener('click',()=>void run('upgrade'));
  update();
  return {element:dialog,open};
}
