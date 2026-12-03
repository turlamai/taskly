/* Interactive fixture only. No native data, network, sync or notifications. */
'use strict';
const $ = id => document.getElementById(id);
const key = 'taskly.planning.prototype.v1';
const day = (n=0) => { const d=new Date(); d.setDate(d.getDate()+n); return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-'); };
const today = day();
const views = [['inbox','收件箱'],['today','今天'],['upcoming','计划中'],['anytime','随时'],['someday','某天'],['logbook','已完成']];
const sample = () => ({projects:[{id:1,area:'工作',name:'产品开发'},{id:2,area:'生活',name:'日常事务'}],tasks:[
{id:1,title:'整理产品发布计划',project:1,schedule:'dated',start:today,deadline:day(5),done:false,notes:'明确三个平台的交付范围。'},
{id:2,title:'阅读技术文档',project:1,schedule:'anytime',start:'',deadline:'',done:false},
{id:3,title:'准备架构评审',project:1,schedule:'dated',start:day(2),deadline:day(7),done:false},
{id:4,title:'记录新的产品想法',project:0,schedule:'inbox',start:'',deadline:'',done:false},
{id:5,title:'整理家庭照片',project:2,schedule:'someday',start:'',deadline:'',done:false},
{id:6,title:'检查待办清单',project:2,schedule:'dated',start:day(-1),deadline:today,done:false,repeat:'weekly'},
{id:7,title:'完成上次回顾',project:1,schedule:'anytime',start:'',deadline:'',done:true,completedAt:today}
],next:8,nextProject:3});
let data=sample(); try{const saved=JSON.parse(localStorage.getItem(key));if(saved&&Array.isArray(saved.tasks)&&Array.isArray(saved.projects)&&Number.isInteger(saved.next)&&Number.isInteger(saved.nextProject))data=saved;}catch{}
let view='today', editing=null, deleted=null, search='', showDone=false;
const persist=()=>{try{localStorage.setItem(key,JSON.stringify(data));return true;}catch{return false;}};
function status(message){$('status').textContent=message;}
function changed(message){const saved=persist();render();status(saved?message:message+'（仅当前页面，浏览器存储不可用）');}
const projectName=id=>data.projects.find(p=>p.id===id)?.name||'';
function belongs(t,v){
 if(v==='logbook')return t.done;
 if(v.startsWith('project:'))return t.project===Number(v.slice(8));
 if(v==='inbox')return t.schedule==='inbox';
 if(v==='today')return t.schedule!=='inbox'&&((t.deadline&&t.deadline<=today)||(t.schedule==='dated'&&t.start&&t.start<=today));
 if(v==='upcoming')return t.schedule!=='inbox'&&((t.start&&t.start>today)||(t.deadline&&t.deadline>today));
 if(v==='anytime')return t.schedule==='anytime';
 if(v==='someday')return t.schedule==='someday';
 return false;
}
function navButton(id,name,count){const b=document.createElement('button');b.className='nav-button';b.dataset.view=id;b.setAttribute('aria-current',view===id?'page':'false');const label=document.createElement('span');label.textContent=name;b.append(label);if(count!==undefined){const c=document.createElement('span');c.className='count';c.textContent=count?String(count):'';b.append(c);}return b;}
function navContents(target,projectTarget){target.replaceChildren(...views.map(([id,name])=>navButton(id,name,data.tasks.filter(t=>belongs(t,id)&&(id==='logbook'||!t.done)).length)));projectTarget.replaceChildren();for(const area of [...new Set(data.projects.map(p=>p.area))]){const h=document.createElement('div');h.className='area-name';h.textContent=area;projectTarget.append(h);for(const p of data.projects.filter(x=>x.area===area)){const b=navButton('project:'+p.id,p.name,data.tasks.filter(t=>t.project===p.id&&!t.done).length);b.classList.add('project-link');projectTarget.append(b);}}}
function render(){navContents($('views'),$('projects'));navContents($('browseViews'),$('browseProjects'));document.querySelectorAll('.compact-nav [data-view]').forEach(b=>b.setAttribute('aria-current',b.dataset.view===view?'page':'false'));const name=views.find(([id])=>id===view)?.[1]||projectName(Number(view.slice(8)));$('heading').textContent=search?'搜索':name;
 const needle=search.toLocaleLowerCase();let items=data.tasks.filter(t=>search?[t.title,t.notes||'',...(t.tags||[])].join(' ').toLocaleLowerCase().includes(needle):belongs(t,view)).filter(t=>search||view==='logbook'||showDone||!t.done);
 $('summary').textContent=items.filter(t=>!t.done).length+' 个待办任务';$('completed').checked=showDone;$('filter').hidden=view==='logbook'||!!search;
 items.sort((a,b)=>Number(a.done)-Number(b.done)||((a.deadline||a.start||'9999').localeCompare(b.deadline||b.start||'9999'))||b.id-a.id);
 const groups=new Map();for(const t of items){const label=t.done?'已完成':view==='today'&&t.deadline&&t.deadline<today?'已逾期':view==='upcoming'?(t.start>today?t.start:t.deadline):view==='today'&&t.deadline===today?'今日截止':view==='today'?'今日安排':'任务';if(!groups.has(label))groups.set(label,[]);groups.get(label).push(t);}
 $('tasks').replaceChildren();for(const [label,rows] of groups){const sec=document.createElement('section');sec.className='task-section';const h=document.createElement('h2');h.textContent=label;sec.append(h);for(const t of rows){const row=document.createElement('div');row.className='task-line'+(t.done?' done':'');const check=document.createElement('button');check.className='check-task';check.setAttribute('role','checkbox');check.setAttribute('aria-checked',String(t.done));check.setAttribute('aria-label',(t.done?'恢复任务：':'完成任务：')+t.title);check.dataset.complete=t.id;const circle=document.createElement('span');circle.textContent=t.done?'✓':'';check.append(circle);const open=document.createElement('button');open.className='task-open';open.dataset.task=t.id;const title=document.createElement('span');title.className='task-name';title.textContent=t.title;open.append(title);const meta=document.createElement('span');meta.className='meta-text';const parts=[projectName(t.project),t.start?'开始 '+t.start:'',t.deadline?'截止 '+t.deadline:'',t.repeat?'重复':'',...(t.tags||[]).map(x=>'#'+x)].filter(Boolean);if(parts.length){meta.textContent=parts.join(' · ');if(!t.done&&t.deadline&&t.deadline<today)meta.classList.add('overdue');open.append(meta);}row.append(check,open);sec.append(row);} $('tasks').append(sec);}
 $('empty').hidden=items.length>0;$('empty').textContent=search?'没有匹配任务。':view==='today'?'今天没有待办任务。可以从收件箱安排一项任务。':'这里还没有任务。';$('undo').hidden=!deleted;
}
function selectView(id){view=id;search='';$('query').value='';$('searchBox').hidden=true;$('browseDialog').close();render();}
function openTask(id){const t=data.tasks.find(x=>x.id===id);if(!t)return;editing=id;const f=$('editForm');f.elements.project.replaceChildren(new Option('无项目','0'),...data.projects.map(p=>new Option(p.area+' / '+p.name,p.id)));for(const k of ['title','notes','project','schedule','start','deadline','repeat','priority','reminder','url'])f.elements[k].value=t[k]??(k==='priority'?0:'');f.elements.tags.value=(t.tags||[]).join(', ');f.elements.subtasks.value=(t.subtasks||[]).join('\n');$('editError').hidden=true;syncSchedule();$('detail').showModal();}
function syncSchedule(){const e=$('editForm').elements;e.start.disabled=e.schedule.value!=='dated';}
function error(message){$('editError').textContent=message;$('editError').hidden=false;}
$('editForm').elements.schedule.addEventListener('change',syncSchedule);
$('editForm').addEventListener('submit',e=>{e.preventDefault();const t=data.tasks.find(x=>x.id===editing);if(!t)return;const f=e.target.elements;const title=f.title.value.trim(),schedule=f.schedule.value,start=schedule==='dated'?f.start.value:'',deadline=f.deadline.value;
 if(!title)return error('请输入任务标题。');if(schedule==='dated'&&!start)return error('指定日期需要开始日期。');if(start&&deadline&&start>deadline)return error('截止日期不能早于开始日期。');if(schedule==='inbox'&&(deadline||f.repeat.value))return error('请先安排任务，再设置截止日期或重复。');if(f.repeat.value&&!start)return error('重复任务需要开始日期。');
 Object.assign(t,{title,notes:f.notes.value,project:Number(f.project.value),schedule,start,deadline,repeat:f.repeat.value,priority:Number(f.priority.value),tags:f.tags.value.split(',').map(x=>x.trim()).filter(Boolean),reminder:f.reminder.value,subtasks:f.subtasks.value.split('\n').filter(Boolean),url:f.url.value});$('detail').close();changed('任务已保存');});
$('quickForm').addEventListener('submit',e=>{e.preventDefault();const title=$('quick').value.trim();if(!title)return;if(title.length>1000){status('任务标题不能超过 1000 字符');return;}const project=view.startsWith('project:')?Number(view.slice(8)):0;let schedule=project?'anytime':view==='today'?'dated':view==='anytime'?'anytime':view==='someday'?'someday':'inbox';data.tasks.push({id:data.next++,title,project,schedule,start:schedule==='dated'?today:'',deadline:'',done:false});$('quick').value='';changed(schedule==='inbox'?'已添加到收件箱':'任务已添加');});
function advance(date,repeat){const [y,m,d]=date.split('-').map(Number),x=new Date(y,m-1,d);if(repeat==='monthly'){x.setDate(1);x.setMonth(x.getMonth()+1);x.setDate(Math.min(d,new Date(x.getFullYear(),x.getMonth()+1,0).getDate()));}else x.setDate(x.getDate()+(repeat==='weekly'?7:1));return [x.getFullYear(),String(x.getMonth()+1).padStart(2,'0'),String(x.getDate()).padStart(2,'0')].join('-');}
function complete(id){const t=data.tasks.find(x=>x.id===id);if(!t)return;if(t.done&&t.successor){status('重复任务的完成记录保留，下一次任务已独立生成。');return;}t.done=!t.done;t.completedAt=t.done?today:'';if(t.done&&t.repeat&&t.start&&!t.successor){let next=advance(t.start,t.repeat);while(next<=today)next=advance(next,t.repeat);const gap=t.deadline?Math.round((Date.parse(t.deadline)-Date.parse(t.start))/86400000):0;const d=new Date(next+'T00:00:00Z');d.setUTCDate(d.getUTCDate()+gap);const id=data.next++;data.tasks.push({...t,id,done:false,completedAt:'',start:next,deadline:t.deadline?d.toISOString().slice(0,10):'',successor:null});t.successor=id;}changed(t.done?'任务已完成':'任务已恢复');}
document.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;if(b.dataset.view)selectView(b.dataset.view);if(b.dataset.task)openTask(Number(b.dataset.task));if(b.dataset.complete)complete(Number(b.dataset.complete));if(b.dataset.close)$(b.dataset.close).close();});
$('deleteTask').addEventListener('click',()=>{const i=data.tasks.findIndex(t=>t.id===editing);if(i<0)return;deleted={task:data.tasks[i],index:i};data.tasks.splice(i,1);$('detail').close();changed('任务已删除');});
$('undo').addEventListener('click',()=>{if(!deleted)return;data.tasks.splice(deleted.index,0,deleted.task);deleted=null;changed('已撤销删除');});
$('closeEdit').addEventListener('click',()=>$('detail').close());$('completed').addEventListener('change',()=>{showDone=$('completed').checked;render();});
$('searchToggle').addEventListener('click',()=>{$('searchBox').hidden=!$('searchBox').hidden;if(!$('searchBox').hidden)$('query').focus();else{search='';$('query').value='';render();}});
$('query').addEventListener('input',()=>{search=$('query').value.trim();render();});
$('browse').addEventListener('click',()=>$('browseDialog').showModal());
function newProject(){$('browseDialog').close();$('projectForm').reset();$('projectDialog').showModal();} $('newProject').addEventListener('click',newProject);$('browseNew').addEventListener('click',newProject);
$('projectForm').addEventListener('submit',e=>{e.preventDefault();const area=e.target.elements.area.value.trim(),name=e.target.elements.name.value.trim();if(!area||!name)return;const id=data.nextProject++;data.projects.push({id,area,name});$('projectDialog').close();view='project:'+id;changed('项目已创建');});
function settings(){$('browseDialog').close();$('settingsDialog').showModal();} $('settings').addEventListener('click',settings);$('browseSettings').addEventListener('click',settings);
function theme(mode){const actual=mode==='system'?(matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'):mode;document.documentElement.dataset.tasklyTheme=actual;$('appearance').value=mode;}
$('theme').addEventListener('click',()=>theme(document.documentElement.dataset.tasklyTheme==='dark'?'light':'dark'));$('appearance').addEventListener('change',()=>theme($('appearance').value));
$('reset').addEventListener('click',()=>{if(!confirm('重置原型演示数据？'))return;data=sample();deleted=null;view='today';search='';$('settingsDialog').close();changed('演示数据已重置');});render();
