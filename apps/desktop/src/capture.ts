// Quick-capture popup (#141 slice 3) — the second, small web window the
// global hotkey opens (index.html#capture). Same backend, same engine:
// Enter commits through the same quick-add pipeline as the main pane
// (PRODUCT-SPEC §4), then the host closes the popup and pushes `changed`
// so the main window refetches. Esc closes without writing.
import * as rpc from '@taskly/core';
import { t, setLang, resolveLang } from './i18n';
import * as store from './store';
import { initTheme, applyTheme } from './theme';

export async function bootCapture(planning = false): Promise<void> {
  document.body.classList.add('capture-mode');
  document.body.innerHTML =
    '<div class="window capture-window"><div class="capture">' +
    '<input id="capInput" type="text" autocomplete="off">' +
    '<div class="cap-hint" id="capHint"></div>' +
    '<div class="cap-err" id="capErr" hidden></div>' +
    '</div></div>';
  const input = document.getElementById('capInput') as HTMLInputElement;
  const hint = document.getElementById('capHint') as HTMLElement;
  const err = document.getElementById('capErr') as HTMLElement;

  try { store.setSettings(await rpc.getSettings()); } catch { /* gate-less defaults */ }
  setLang(resolveLang(store.settings.language));
  initTheme();
  applyTheme();
  input.placeholder = t('capturePlaceholder');
  input.setAttribute('aria-label', t('capturePlaceholder'));
  hint.textContent = t('captureHint');

  // The popup never opens or creates a database: it only writes when the
  // engine already has one open (the main window owns the lifecycle).
  let open = false;
  let candidate: rpc.PlanningCandidateClient | undefined;
  try {
    if(planning){
      const selected=await rpc.planningSelection.status();
      if(selected.available&&selected.selected){
        candidate=rpc.createPlanningCandidate(selected.generation);
        open=true;
      }
    }else{
      await rpc.loadSnapshot('all', null, true);
      open = true;
    }
  } catch {
    open = false;
  }
  store.setDbOpen(!planning&&open);
  if (!open) {
    input.disabled = true;
    hint.textContent = t('captureNoDb');
  }
  input.focus();
  // Page-load signal for the real-window verifier (no eval on webviews).
  document.title = 'Taskly Capture Ready';

  let pending=false,committed=false;
  const fail = (e: unknown): void => {
    err.hidden = false;
    err.textContent = t('detailSaveFailed', e instanceof Error ? e.message : String(e));
  };

  input.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      e.preventDefault();
      if(!pending)void store.host.captureDone();
      return;
    }
    if (e.key !== 'Enter' || e.isComposing || !open || pending || committed) return;
    e.preventDefault();
    const raw = input.value;
    if(planning&&!raw.trim())return;
    err.hidden = true;
    pending=true;input.disabled=true;
    void (async () => {
      try {
        if(planning){
          if(!candidate)throw new Error('No planning database is open.');
          await candidate.create(raw.trim(),{schedule:'inbox',start:null,deadline:null,recurrence:'none',anchor:null},null);
          committed=true;
        }else{
          const created = await store.quickAdd(raw);
          void created;
        }
        input.value = '';
        await store.host.captureDone();
      } catch (e2) {
        fail(e2);
      } finally {
        pending=false;input.disabled=!open||committed;
        if(!input.disabled)input.focus();
      }
    })();
  });
  if(planning){
    const mode=new URLSearchParams(location.search).get('planning-capture-e2e');
    if(mode==='commit'||mode==='unbound'){
      try{
        await store.host.e2e();
        const ok=mode==='commit'?!input.disabled:input.disabled;
        await store.host.e2eReport('planning-popup-'+mode,ok,ok?'capture binding verified':'unexpected capture availability');
        if(ok&&mode==='commit'){
          input.value='Planning popup capture';
          input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));
          input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));
        }else if(ok){
          await store.host.captureDone();
        }
      }catch{/* No automation outside the gated verifier. */}
    }
  }
}
