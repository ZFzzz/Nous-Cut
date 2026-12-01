import { selectedMaterialGuide } from './shot-guide.js';
import { setupHelp } from './help.js';
import { douyinLink } from './share-links.js';

const byId = id => document.getElementById(id);
const modelForm = byId('model-form');
let state;
let busy = false;
let fillSelection;
let fileTarget;
let shotSignature;
let swapSource;
let shotDrag;
let ignoredSwapClick;
let selectedShot;
let pendingReference;
let submission;
let queueSignature;
let queueEdit;
let syncing = false;
let viewingReferences = false;
let referenceSignature;
let submissionTimer;
let homePrompt = '';
let editMode = 'ai';
let trialOriginal = false;
let trialId;
let trialClipOnly = false;
let questionSignature;
let trialConflictId;
let manualTarget;
let audioSignature;
let playhead = 0;
let manualSignature;
let webEditJobs = [];
const activeEdit = () => state?.jobs?.find(job => ['running','preview'].includes(job.status));
const pendingQuestion = () => state?.jobs?.find(job => job.status === 'question');
const readyTrial = () => state?.trial && state.jobs?.some(job => job.id === state.trial.jobId && job.status === 'ready');
const previewURL = () => editMode === 'ai' && activeEdit() ? null :
  editMode === 'ai' && readyTrial() ? (trialOriginal ? state.trial.originalUrl : state.trial.url) : state?.rendered;
const timecode = seconds => String(Math.floor(seconds/60)).padStart(2,'0') + ':' + String(Math.floor(seconds%60)).padStart(2,'0');
const maxUploadBytes = 160 * 1024 * 1024;
const maxSequenceSeconds = 120;
const maxSelection = 60;

async function api(path, data) {
  if (window.nousCutLocal) return window.nousCutLocal.api(path,data);
  const headers = {'x-concat':'1'};
  const file = data instanceof File;
  if (file && data.size > maxUploadBytes) throw new Error('单个文件最多 160 MB，请先缩短或压缩视频。');
  if (data !== undefined) headers['Content-Type'] = file ? 'application/octet-stream' : 'application/json';
  let response;
  try {
    response = await fetch('/api/' + path, {headers,method:data === undefined ? 'GET' : 'POST',
      body:data === undefined ? undefined : file ? data : JSON.stringify(data)});
  } catch {
    throw new Error('无法连接 Mac 上的剪辑服务，请检查 Wi-Fi 和服务后重试。');
  }
  const result = await response.json();
  if (!response.ok) throw Object.assign(new Error(result.error),{action:result.action,noteURL:result.noteURL});
  return result;
}

function status(text = '',tone = '',id = 'status') {
  const node = byId(id);
  node.textContent = text;
  node.dataset.tone = tone;
  node.hidden = !text;
}

function say(text,role = 'assistant') {
  if (!text) return;
  const message = document.createElement('p');
  message.className = 'message ' + role;
  message.textContent = text;
  const conversation = byId('conversation');
  conversation.append(message);
  conversation.scrollTop = conversation.scrollHeight;
}

function updateState(next) {
  const changedDraft = state?.draft?.id !== next.draft?.id;
  if (changedDraft) {
    document.body.classList.remove('history-open');
    selectedShot = undefined;
    editMode = 'ai';
    playhead = 0;
  }
  if (trialId !== next.trial?.id) {
    delete byId('prompt').dataset.revise;
    trialId = next.trial?.id;
    trialOriginal = false;
    trialClipOnly = false;
    trialConflictId = undefined;
    if (byId('trial-dialog').open) byId('trial-dialog').close();
  }
  if (changedDraft && state && !state.draft) homePrompt = byId('prompt').value;
  const changedHistory = JSON.stringify(state?.history) !== JSON.stringify(next.history);
  state = next;
  if (changedDraft) {
    restoreConversation();
    if (!next.draft) byId('prompt').value = homePrompt;
  }
  else if (changedHistory) drawHistory();
}

function drawHistory() {
  byId('conversation').replaceChildren();
  for (const message of state.history) say(message.content,message.role);
}

function drawQueue() {
  const jobs = state.jobs ?? [];
  const signature = JSON.stringify([state.draft?.id,jobs,busy,Boolean(state.config?.edit)]);
  if (signature === queueSignature) return;
  queueSignature = signature;
  byId('queue').hidden = !jobs.length;
  const waiting = jobs.filter(job => job.status === 'queued');
  const running = jobs.some(job => ['running','preview'].includes(job.status));
  const paused = jobs.some(job => ['confirming','question','ready'].includes(job.status));
  const summary = running ? '剪辑中' : paused ? '等待确认' : !state.config?.edit ? '等待连接模型' : '等待剪辑';
  byId('queue-summary').textContent = summary + (waiting.length ? ' · ' + waiting.length + ' 条排队' : '');
  const labels = {running:'理解指令中',preview:'合成试剪中',confirming:'待确认',question:'等待你的回答',ready:'试剪完成',failed:'剪辑失败',disconnected:'等待连接模型'};
  const rows = jobs.filter(job => job.status !== 'confirming').map(job => {
    const row = document.createElement('li');
    const bubble = document.createElement('p');
    bubble.className = 'message user';
    bubble.textContent = job.text;
    const meta = document.createElement('div');
    meta.className = 'queue-meta';
    const label = document.createElement('span');
    label.className = 'hint';
    const position = waiting.indexOf(job);
    label.textContent = position >= 0 ? '排队第 ' + (position + 1) + ' 条' : labels[job.status];
    meta.append(label);
    if (position >= 0) {
      for (const [action,text] of [['edit','修改'],['next','插到下一条'],['delete','删除']]) {
        if (action === 'next' && position === 0) continue;
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'text-button' + (action === 'delete' ? ' danger' : '');
        button.textContent = text;
        button.disabled = busy;
        button.addEventListener('click',() => actOnQueue(job,action));
        meta.append(button);
      }
    }
    if (job.status !== 'queued') {
      for (const [action,text] of [...(job.status === 'failed' ? [['retry','重试']] : []),['cancel','打断']]) {
        const button = document.createElement('button');
        button.className = 'text-button';
        button.type = 'button';
        button.textContent = text;
        button.disabled = busy;
        button.onclick = () => actOnQueue(job,action);
        meta.append(button);
      }
      if (['running','preview','question','ready'].includes(job.status)) {
        const later = document.createElement('button');
        later.type = 'button'; later.className = 'text-button'; later.textContent = '稍后回来';
        later.onclick = openCreationHome;
        meta.append(later);
      }
    }
    row.append(bubble,meta);
    if (job.error) {
      const error = document.createElement('p'); error.className = 'hint'; error.textContent = job.error; row.append(error);
    }
    return row;
  });
  byId('queue-list').replaceChildren(...rows);

}

function drawQuestion() {
  const job = editMode === 'ai' ? pendingQuestion() : null;
  const card = byId('question-card');
  card.hidden = !job;
  const signature = JSON.stringify([job?.id,job?.revision,job?.question,busy,state.version]);
  if (!job || signature === questionSignature) return;
  questionSignature = signature;
  byId('question-request').textContent = '你说「' + job.text.split('\nAI：')[0] + '」';
  byId('question-title').textContent = job.question.title;
  byId('question-rewrite').disabled = busy;
  byId('question-choices').replaceChildren(...job.question.options.map(option => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'question-option';
    button.disabled = busy;
    if (option.cover) {
      const image = new Image();
      image.src = option.cover; image.alt = ''; button.append(image);
    }
    const index = state.project.shots.findIndex(shot => shot.id === option.shotId);
    const label = document.createElement('span');
    label.textContent = index >= 0 && !/^第\s*\d+\s*段/.test(option.label) ? '第 ' + (index+1) + ' 段 · ' + option.label : option.label;
    button.append(label);
    if (index >= 0) {
      const start = state.project.shots.slice(0,index).reduce((sum,shot)=>sum+shot.duration,0)/1000;
      const time = document.createElement('small');
      time.textContent = timecode(start)+'–'+timecode(start+state.project.shots[index].duration/1000);
      button.append(time);
    }
    button.onclick = () => answerQuestion(job,{optionId:option.id});
    return button;
  }));
}

byId('question-rewrite').onclick = async () => {
  const job = pendingQuestion();
  if (!job) return;
  const text = job.text.split('\nAI：')[0];
  const result = await perform('正在改写指令…',()=>api('chat/queue',{id:job.id,draftId:state.draft.id,revision:job.revision,action:'cancel'}));
  if (result) {
    byId('prompt').value = text;
    byId('prompt').focus({preventScroll:true});
  }
};

async function answerQuestion(job,answer) {
  return perform('正在提交回答…',()=>api('chat/queue',{id:job.id,draftId:state.draft.id,revision:job.revision,action:'answer',...answer}));
}

async function actOnQueue(job,action) {
  const target = {id:job.id,draftId:state.draft.id,revision:job.revision};
  if (action === 'edit') {
    queueEdit = target;
    byId('queue-text').value = job.text;
    status('','','queue-edit-status');
    byId('queue-edit-dialog').showModal();
    return;
  }
  const result = await perform(action === 'cancel' ? '正在打断…' : '正在更新指令…',
    () => api('chat/queue',{...target,action}));
  if (!result) syncState();
}

byId('queue-edit-form').addEventListener('submit',async event => {
  event.preventDefault();
  const text = byId('queue-text').value.trim();
  if (!text) {
    status('请输入剪辑指令。','error','queue-edit-status');
    return;
  }
  const result = await perform('正在保存指令…',() => api('chat/queue',{...queueEdit,action:'edit',text}),
    {statusId:'queue-edit-status',after:() => byId('queue-edit-dialog').close()});
  if (!result) syncState();
});

const shotList = byId('shots');
let trimDrag;
shotList.addEventListener('pointerdown',event=>{
  const handle=event.target.closest('[data-trim]');
  if (!handle || handle.disabled || busy || editMode!=='free') return;
  const shot=state.project.shots.find(item=>item.id===handle.dataset.trim);
  trimDrag={pointer:event.pointerId,handle,shot,startX:event.clientX,duration:shot.duration/1000,
    max:120-(state.project.shots.reduce((sum,item)=>sum+item.duration,0)-shot.duration)/1000};
  handle.setPointerCapture(event.pointerId);
});
shotList.addEventListener('pointermove',event=>{
  if (trimDrag?.pointer!==event.pointerId) return;
  const duration=Math.round(Math.max(.2,Math.min(trimDrag.max,trimDrag.shot.duration/1000+(event.clientX-trimDrag.startX)/36))*10)/10;
  trimDrag.duration=duration;
  trimDrag.handle.closest('.shot-card').querySelector('.shot-detail span:last-child').textContent=duration.toFixed(1)+' 秒';
});
shotList.addEventListener('pointerup',async event=>{
  if (trimDrag?.pointer!==event.pointerId) return;
  const {shot,duration}=trimDrag;
  trimDrag=null;
  if (duration===shot.duration/1000) return;
  const result=await perform('正在调整时长…',()=>api('manual',{draftId:state.draft.id,version:state.version,name:'edit_shot',args:{shot_id:shot.id,duration}}));
  if (result) await previewMedia();
  else {shotSignature=null;draw();}
});
shotList.addEventListener('pointercancel',()=>{if(trimDrag){trimDrag=null;shotSignature=null;draw();}});


function makeShot(shot,index,asset,locked) {
  const card = document.createElement('div');
  card.className = 'shot-card';
  card.dataset.slot = shot.id;
  const button = document.createElement('button');
  button.className = 'shot';
  button.type = 'button';
  button.disabled = locked;
  button.setAttribute('aria-label',(asset ? '选择' : '填入') + '第 ' + (index+1) +
    (state.project.template ? ' 个素材槽 · ' : ' 个镜头 · ') + shot.label);
  button.dataset.shot = shot.id;
  const cover = document.createElement('span');
  cover.className = 'shot-cover' + (asset ? '' : ' empty');
  const ordinal = document.createElement('span');
  ordinal.className = 'shot-index';
  ordinal.textContent = index+1;
  ordinal.setAttribute('aria-hidden','true');
  if (asset?.cover || shot.cover) {
    const img = document.createElement('img');
    img.alt = '';
    img.src = asset?.cover || shot.cover;
    cover.append(img);
  }
  if (!asset) {
    const plus = document.createElement('strong');
    plus.textContent = '+';
    plus.setAttribute('aria-hidden','true');
    cover.append(plus);
  }
  cover.append(ordinal);
  const detail = document.createElement('span');
  detail.className = 'shot-detail';
  const name = document.createElement('span');
  name.textContent = asset?.name || shot.label;
  name.title = name.textContent;
  const time = document.createElement('span');
  time.textContent = (shot.duration/1000).toFixed(1) + ' 秒';
  detail.append(name,time);
  button.append(cover,detail);
  card.append(button);
  if (Array.isArray(shot.beats) && shot.beats.length) {
    const markers=document.createElement('span');
    markers.className='beat-markers';
    markers.setAttribute('aria-label',shot.beats.length+' 个节拍标记');
    for (const at of shot.beats) {
      const marker=document.createElement('i');marker.style.left=(at/(shot.duration/1000)*100)+'%';
      markers.append(marker);
    }
    card.append(markers);
  }
  if (asset && !state.project.template && !state.project.reference) {
    const trim=document.createElement('button');
    trim.type='button';trim.className='trim-handle';trim.dataset.trim=shot.id;
    trim.setAttribute('aria-label','拖动修改镜头时长');trim.disabled=locked;
    trim.textContent='⋮';card.append(trim);
  }
  if (asset && state.project.shots.length > 1) {
    const handle = document.createElement('button');
    handle.type = 'button';
    handle.className = 'swap-handle';
    handle.dataset.swap = shot.id;
    handle.disabled = locked;
    handle.setAttribute('aria-label','交换第 ' + (index+1) + ' 个位置的素材');
    handle.setAttribute('aria-pressed','false');
    handle.title = '拖动或点击交换素材';
    handle.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 8h14m-4-4 4 4-4 4m4 4H5m4-4-4 4 4 4"/></svg>';
    card.append(handle);
  }
  return card;
}

function drawReplacement() {
  const {replacement,project,assets} = state;
  const panel = byId('replacement');
  panel.hidden = !replacement;
  if (!replacement) return;
  const rows = replacement.slots.map(({shotId,assetId}) => {
    const index = project.shots.findIndex(shot => shot.id === shotId);
    const asset = assets.find(item => item.id === assetId);
    const row = document.createElement('li');
    const image = document.createElement('img');
    image.src = asset.cover;
    image.alt = '';
    const details = document.createElement('div');
    const position = document.createElement('strong');
    const label = project.template ? '素材槽 ' : '镜头 ';
    position.textContent = label + (index+1) + ' · ' + project.shots[index].label;
    const file = document.createElement('p');
    file.textContent = asset.name;
    details.append(position,file);
    row.append(image,details);
    return row;
  });
  for (const {id,text} of replacement.titles ?? []) {
    const row = document.createElement('li');
    const details = document.createElement('div');
    const name = document.createElement('strong');
    name.textContent = project.titles.find(title => title.id === id).label || '文字';
    const proposed = document.createElement('p');
    proposed.className = 'title-change';
    proposed.textContent = text || '清空文字';
    details.append(name,proposed);
    row.append(details);
    rows.push(row);
  }
  byId('replacement-slots').replaceChildren(...rows);
  for (const button of panel.querySelectorAll('button')) button.disabled = busy;
}

function draw() {
  if (!state) return;
  const {project,assets,rendered,draft} = state;
  const hasShots = project.shots.length > 0;
  const hasConversation = byId('conversation').childElementCount > 0 || state.jobs?.length > 0;
  const editing = state.jobs?.some(job => ['running','preview'].includes(job.status));
  const locked = busy || Boolean(state.replacement);
  const inEditor = Boolean(draft && !viewingReferences);
  document.body.classList.toggle('editor-active',inEditor);
  document.body.classList.toggle('free-mode',inEditor && editMode === 'free');
  document.body.classList.toggle('ai-mode',inEditor && editMode === 'ai');
  for (const control of byId('mode-switch').querySelectorAll('button')) control.setAttribute('aria-pressed',String(control.dataset.mode === editMode));
  byId('free-actions').hidden = !draft || editMode !== 'free';
  byId('editor-message').hidden = !inEditor || editMode !== 'ai';
  if (inEditor) {
    byId('welcome').hidden = true;
    if (editMode === 'free' && !project.shots.some(shot=>shot.id===selectedShot && shot.asset))
      selectedShot = project.shots.find(shot=>shot.asset)?.id;
    if (byId('scope-label').parentElement !== byId('shot-bar').firstElementChild) byId('shot-bar').firstElementChild.append(byId('scope-label'));
  } else {
    if (byId('scope-label').parentElement !== byId('composer')) byId('composer').prepend(byId('scope-label'));
  }
  byId('timeline').hidden = !hasShots;
  byId('timeline-add').disabled = locked || (editMode==='ai' && editing);
  const duration = editMode === 'ai' && readyTrial() && !trialOriginal ? state.trial.totalDuration ?? (project.sourceDuration ?? project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000) : project.sourceDuration ?? project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000;
  byId('playhead').max = duration;
  playhead = Math.min(playhead,duration);
  byId('playhead').value = playhead;
  byId('timeline-time').textContent = timecode(playhead)+' / '+timecode(duration);
  const fromReference = Boolean(project.referenceSource || (window.nousCutLocal && project.reference && project.template));
  const needsMedia = !fromReference && project.shots.some(shot => !shot.asset);
  byId('welcome').hidden = inEditor || hasShots || assets.length > 0 || hasConversation;
  byId('shortcuts').hidden = byId('welcome').hidden;
  byId('work').hidden = !draft;
  byId('rename').textContent = draft?.name ?? '';
  byId('rename').disabled = busy;
  byId('leave').disabled = busy;
  byId('drafts').disabled = busy;
  byId('export').hidden = !hasShots;
  byId('export').disabled = locked || needsMedia || (editMode === 'ai' && editing);
  byId('start-assets').disabled = busy;
  byId('start-reference').disabled = busy;
  byId('start-template').disabled = busy;
  byId('help').disabled = busy;
  byId('shot-bar').hidden = !hasShots && !state.undo;
  byId('work-title').textContent = editMode === 'ai' ? '当前素材' : project.template ? '素材槽' : '镜头';
  byId('batch-fill').hidden = !hasShots;
  byId('batch-fill').disabled = locked || (editMode==='ai' && editing);
  byId('saved').textContent = pendingQuestion() ? '待你确认' : readyTrial() ? '试剪待审' : editing ? '剪辑中' : busy ? '处理中' : '已保存';
  byId('count').textContent = hasShots ? project.shots.filter(shot => shot.asset).length + '/' + project.shots.length + (fromReference ? ' 已替换' : ' 已填') : '';
  byId('undo').hidden = !state.undo;
  byId('render').hidden = !hasShots;
  byId('render').disabled = locked || !hasShots || needsMedia || (editMode === 'ai' && editing);
  byId('undo').disabled = locked;
  byId('edit-titles').hidden = !project.titles?.length;
  byId('edit-titles').disabled = locked;
  for (const control of byId('title-form').elements) control.disabled = locked;
  byId('send').disabled = busy;
  byId('attach').disabled = locked || (editMode==='ai' && editing);
  byId('more-add').disabled = locked || (editMode==='ai' && editing);
  byId('xiaohongshu-login').hidden = !pendingReference;
  byId('xiaohongshu-login').disabled = busy;
  byId('xiaohongshu-login').textContent = pendingReference?.kind === 'douyin' ? '打开抖音并登录' :
    pendingReference?.kind === 'web' ? '打开参考网页' : '打开小红书并登录';
  byId('local-reference').disabled = busy;
  byId('local-reference').hidden = byId('status').dataset.tone !== 'error';
  const signature = JSON.stringify([draft?.id,state.version,locked,editMode,editing]);
  if (signature !== shotSignature) {
    shotSignature = signature;
    cancelShotDrag();
    selectSwapSource();
    const before = shotList.scrollLeft;
    const {shot,swap} = document.activeElement?.dataset ?? {};
    shotList.replaceChildren(...project.shots.map((clip,index) =>
      makeShot(clip,index,assets.find(asset => asset.id === clip.asset),locked || (editMode==='ai' && editing))));
    shotList.scrollLeft = before;
    if (!locked && (shot || swap)) {
      const card = [...shotList.children].find(card => card.dataset.slot === (shot || swap));
      card?.querySelector(shot ? '.shot' : '.swap-handle')?.focus({preventScroll:true});
    }
  }
  updateFillControls(locked);
  updateShotTools(locked);
  drawAudioTracks(locked);
  byId('assets').hidden = !assets.length || hasShots;
  byId('assets').textContent = '已添加 ' + assets.length + ' 个素材，可以告诉我怎么剪。';
  drawReplacement();
  drawQueue();
  drawQuestion();
  drawReferenceTasks();
  const player = byId('player');
  const url = previewURL();
  const running = editMode === 'ai' && activeEdit();
  const trial = editMode === 'ai' && readyTrial();
  const question = editMode === 'ai' && pendingQuestion();
  const failedJob = state.jobs?.find(job=>job.status==='failed');
  byId('editor-message-text').textContent = failedJob ? '剪辑失败 · 点记录查看或重试' : question ? '等待你选择，也可以直接输入回答。' : running ? '正在处理 · 可随时打断' : trial ? '试剪完成，先预览再应用。' : '输入或听写剪辑指令';
  byId('editor-history').hidden = !state.jobs?.length && !state.history?.length;
  if (state.replacement) document.body.classList.add('history-open');
  byId('ai-cancel').disabled = busy;
  byId('ai-later').disabled = busy;
  byId('preview').hidden = !draft;
  byId('preview-placeholder').classList.toggle('processing',Boolean(running));
  byId('ai-processing').hidden = !running;
  byId('ai-stage').textContent = running?.status === 'preview' ? '正在合成试剪' : '正在理解指令';
  byId('ai-stage-detail').textContent = running?.status === 'preview' ? 'COMPOSITE / RENDER' : 'ANALYZE / INTENT';
  byId('ai-processing').classList.toggle('rendering',running?.status === 'preview');
  byId('preview-placeholder').hidden = Boolean(url) && !question && !trial;
  byId('preview-generate').hidden = Boolean(running || question || trial || url);
  byId('preview-generate').disabled = byId('render').disabled;
  const coverShot = project.shots.find(shot=>shot.id===selectedShot) ?? project.shots[0];
  const cover = assets.find(asset=>asset.id===coverShot?.asset)?.cover ?? coverShot?.cover;
  byId('preview-cover').hidden = !cover;
  byId('preview-cover').style.aspectRatio = project.canvas.width+' / '+project.canvas.height;
  if (cover && byId('preview-cover').getAttribute('src') !== cover) byId('preview-cover').src = cover;
  const processingCover = byId('processing-cover');
  processingCover.hidden = !cover;
  if (cover && processingCover.getAttribute('src') !== cover) processingCover.src = cover;
  byId('trial-controls').hidden = !trial;
  const operationNames = {edit_shot:'调整镜头',build_sequence:'编排素材',split_shot:'分割',duplicate_shot:'复制',remove_shot:'删除',reorder_shots:'排序',replace_asset:'替换素材',set_music:'配乐',set_picture_in_picture:'画中画',detach_audio:'音频分离',edit_audio:'音轨调整',replace_text:'替换文字'};
  const effectNames = running?.status === 'preview' ? [...new Set(state.trial?.operations ?? [])] : [];
  const effectSignature = JSON.stringify(effectNames);
  if (byId('ai-tool-effects').dataset.signature !== effectSignature) {
    byId('ai-tool-effects').dataset.signature = effectSignature;
    byId('ai-tool-effects').replaceChildren(...effectNames.map((name,index)=>{
      const chip=document.createElement('span');
      chip.textContent=operationNames[name]??name;
      chip.style.animationDelay=(index*.35)+'s';
      return chip;
    }));
  }
  if (trial) {
    byId('trial-original').hidden = !state.trial.originalUrl;
    byId('trial-original').textContent = trialOriginal ? '看试剪' : '看原画面';
    byId('trial-change').disabled = !state.trial.duration;
    byId('trial-open').disabled = !state.trial.url;
    byId('trial-rebase').hidden = trialConflictId !== state.trial.id && !state.trial.error;
    byId('trial-operations').textContent = state.trial.operations.map(name=>operationNames[name]??name).join(' · ');
  }
  byId('preview-play').hidden = Boolean(window.nousCutLocal || !url || question || trial || running);
  if (window.nousCutLocal) {
    player.hidden = true;
    const preview = byId('inline-player');
    preview.hidden = !url || Boolean(question);
    preview.style.setProperty('--video-ratio',project.canvas.width + ' / ' + project.canvas.height);
    syncInlinePreview();
  } else if (url) {
    player.hidden = Boolean(question || byId('trial-dialog').open);
    if (player.getAttribute('src') !== url) player.src = url;
  } else {
    player.hidden = true;
    if (player.hasAttribute('src')) {
      player.pause();
      player.removeAttribute('src');
      player.load();
    }
  }
}

async function perform(label,work,{statusId = 'status',after} = {}) {
  if (busy) return;
  busy = true;
  status(label,'',statusId);
  byId('model-busy').hidden = statusId === 'model-status';
  for (const control of modelForm.elements) control.disabled = true;
  draw();
  try {
    const result = await work();
    if (result?.state) updateState(result.state);
    status('','',statusId);
    after?.(result);
    return result;
  } catch (error) {
    status(error.message || '暂时无法完成，请重试。','error',statusId);
  } finally {
    busy = false;
    byId('model-busy').hidden = true;
    for (const control of modelForm.elements) control.disabled = false;
    draw();
  }
}

function note(result) {
  if (result?.message) say(result.message);
  if (result?.note) status(result.note);
}

const fillDialog = byId('fill-dialog');

function shotTarget(shotId = null) {
  return {shotId,draftId:state.draft?.id,version:state.version};
}

function currentTarget(target) {
  return target.draftId === state.draft?.id && target.version === state.version;
}

function availableSelections(target) {
  const shots = state.project.shots;
  return target.shotId ? shots.length - shots.findIndex(shot => shot.id === target.shotId) : maxSelection - shots.length;
}

function remainingSequenceSeconds() {
  return maxSequenceSeconds - state.project.shots.reduce((total,shot) => total + shot.duration,0)/1000;
}

function showFill(target,batch = false,selected = []) {
  if (!currentTarget(target)) return false;
  const index = target.shotId ? state.project.shots.findIndex(shot => shot.id === target.shotId) : -1;
  if (target.shotId && index < 0) return false;
  const limit = availableSelections(target);
  fillSelection = {target,batch,limit,selected:selected.slice(0,limit)};
  const position = '第 ' + (index+1) + ' 个' + (state.project.template ? '素材槽' : '镜头');
  byId('fill-title').textContent = !target.shotId ? '选择合成素材' : batch ? '批量替换素材' : '替换' + position;
  byId('fill-range').textContent = target.shotId ?
    '按选择顺序从' + position + '开始，最多 ' + limit + ' 项。' : '按选择顺序合成，照片默认 3 秒。';
  byId('fill-range').hidden = !batch;
  byId('fill-from-here').hidden = batch || limit === 1;
  byId('fill-actions').hidden = !batch;
  status('','','fill-status');
  const buttons = state.assets.filter(asset => ['image','video'].includes(asset.kind)).map(asset => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'fill-option';
    button.dataset.asset = asset.id;
    button.title = asset.name;
    const thumb = document.createElement('span');
    thumb.className = 'fill-thumb';
    if (asset.cover) {
      const image = document.createElement('img');
      image.src = asset.cover;
      image.alt = '';
      thumb.append(image);
    }
    if (asset.kind === 'video') {
      const video = document.createElement('span');
      video.className = 'fill-kind';
      video.textContent = '视频';
      thumb.append(video);
    }
    const order = document.createElement('span');
    order.className = 'fill-order';
    order.setAttribute('aria-hidden','true');
    thumb.append(order);
    const name = document.createElement('span');
    name.className = 'fill-name';
    name.textContent = asset.name;
    button.append(thumb,name);
    return button;
  });
  byId('fill-choices').replaceChildren(...buttons);
  if (!fillDialog.open) fillDialog.showModal();
  updateFillControls(busy);
  byId('fill-upload').focus({preventScroll:true});
  return true;
}

function assetSeconds(asset) {
  return asset?.kind === 'video' ? Math.max(200,Math.round(asset.duration * 1000))/1000 : 3;
}

function updateFillControls(locked) {
  if (!fillDialog.open || !fillSelection) return;
  const {target,selected,batch} = fillSelection;
  const disabled = locked || !currentTarget(target);
  byId('fill-upload').disabled = byId('fill-from-here').disabled = disabled;
  const apply = byId('fill-apply');
  const assets = new Map(state.assets.map(asset => [asset.id,asset]));
  const tooLong = !target.shotId && selected.reduce((total,id) => total + assetSeconds(assets.get(id)),0) >
    remainingSequenceSeconds() + 0.000001;
  apply.disabled = disabled || !selected.length || tooLong;
  byId('fill-count').textContent = tooLong ? '合成最长 ' + maxSequenceSeconds + ' 秒，请减少素材。' : '已选 ' + selected.length + ' 项';
  const tray = byId('fill-picked');
  const pickSignature = JSON.stringify([selected,disabled]);
  if (batch && tray.dataset.selection !== pickSignature) {
    tray.dataset.selection = pickSignature;
    const left = tray.scrollLeft;
    tray.replaceChildren(...selected.map((id,index) => {
      const asset = assets.get(id);
      const option = document.createElement('button');
      option.type = 'button';
      option.dataset.remove = index;
      option.disabled = disabled;
      option.setAttribute('aria-label','移除第 ' + (index+1) + ' 项 ' + (asset?.name ?? ''));
      if (asset?.cover) {
        const image = document.createElement('img');
        image.src = asset.cover;
        image.alt = '';
        option.append(image);
      }
      const marker = document.createElement('span');
      marker.textContent = index + 1;
      marker.setAttribute('aria-hidden','true');
      const remove = document.createElement('strong');
      remove.textContent = '−';
      remove.setAttribute('aria-hidden','true');
      option.append(marker,remove);
      return option;
    }));
    tray.scrollLeft = left;
  }
  for (const button of byId('fill-choices').children) {
    button.disabled = disabled;
    const count = selected.filter(id => id === button.dataset.asset).length;
    button.dataset.picked = String(count > 0);
    button.querySelector('.fill-order').textContent = count ? '×' + count : '';
    if (batch) button.setAttribute('aria-label',button.title + (count ? '，已选 ' + count + ' 次' : ''));
  }
  if (!currentTarget(target)) status('草稿或镜头已更新，请重新打开替换面板。','error','fill-status');
}

async function applyFill(target,ids,batch) {
  const refresh = Boolean(state.rendered);
  const route = !target.shotId ? 'fill/compose' : batch ? 'fill/batch' : 'fill';
  const media = batch ? {assetIds:ids} : {assetId:ids[0]};
  const result = await perform(target.shotId ? '正在保存素材…' : '正在合成镜头…',() => api(route,{...target,...media}),
    {statusId:fillDialog.open ? 'fill-status' : 'status',after:() => {
      if (fillDialog.open) fillDialog.close();
      status(!target.shotId ? '已合成 ' + ids.length + ' 个镜头。' :
        batch ? '已替换 ' + ids.length + ' 个位置。' : '已替换素材。');
    }});
  if (result && !byId('render').disabled) await previewMedia();
  return result;
}

function selectPhotos(target = null,{files = false} = {}) {
  if (busy || !state) return;
  if (!files && !target) {
    const shots = state.project.shots;
    const first = shots.find(shot => !shot.asset) ?? ((state.project.template || state.project.reference) ? shots[0] : null);
    target = first ? shotTarget(first.id) : {compose:true};
  }
  if (!files) {
    const inDialog = fillDialog.open && fillSelection?.target === target;
    const previous = inDialog ? fillSelection.selected : [];
    const capacity = availableSelections(target);
    const statusId = inDialog ? 'fill-status' : 'status';
    if (previous.length >= capacity) {
      return status(inDialog ? '已选满，可移除选中的素材后再添加。' : '作品最多可添加 ' + maxSelection + ' 个素材。','',statusId);
    }
    const durationLimit = target.shotId ? null : remainingSequenceSeconds() -
      previous.reduce((total,id) => total + assetSeconds(state.assets.find(asset => asset.id === id)),0);
    if (durationLimit !== null && durationLimit < 0.199) return status('合成最长 ' + maxSequenceSeconds + ' 秒。','',statusId);
    if (window.nousCutLocal) {
      return importPhotos(target,() => api('photos',{limit:capacity-previous.length,durationLimit}),'正在选择并导入素材…');
    }
  }
  fileTarget = target;
  const input = byId(fillDialog.open ? 'fill-file' : 'asset-file');
  input.accept = files ? 'image/*,video/*,audio/*' : 'image/*,video/*';
  input.click();
}

async function importPhotos(target,work,label) {
  const inDialog = fillDialog.open;
  const statusId = inDialog ? 'fill-status' : 'status';
  const result = await perform(label,work,{statusId});
  if (!result) return;
  const {assetIds,failed,confirmed} = result;
  const warning = failed ? failed + ' 项无法读取，请检查格式和文件大小。' : '';
  if (!target || !assetIds.length) {
    if (assetIds.length || warning) status((assetIds.length ? '已添加 ' + assetIds.length + ' 项素材。' : '') + warning,
      assetIds.length ? '' : 'error',statusId);
    return;
  }
  const previous = inDialog && fillDialog.open && fillSelection?.target === target ? fillSelection.selected : [];
  const selected = [...previous,...assetIds];
  if (target.compose) target = shotTarget();
  if (confirmed && !failed && currentTarget(target)) {
    await applyFill(target,selected,true);
    return;
  }
  if (!showFill(target,true,selected)) {
    status('素材已导入。镜头已更新，请重新选择替换位置。','','status');
    return;
  }
  const extra = selected.length - fillSelection.limit;
  status((extra > 0 ? '另有 ' + extra + ' 项已保存在草稿素材中。' : '') + warning,'','fill-status');
}

function requestReference() {
  byId('reference-file').click();
}

function xiaohongshuLink(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:' || url.port || url.username || url.password) return;
    if (['xiaohongshu.com','www.xiaohongshu.com'].includes(url.hostname) && /^\/(?:explore|discovery\/item)\/[a-f\d]{24}\/?$/i.test(url.pathname)) return url.href;
    if (['xhslink.cn','xhslink.com','www.xhslink.cn','www.xhslink.com'].includes(url.hostname) && url.pathname !== '/') return url.href;
  } catch { /* The pasted text is not a valid URL. */ }
}

function showSubmission(message) {
  clearTimeout(submissionTimer);
  byId('submission-toast').hidden = false;
  byId('submission-notice').textContent = message;
  submissionTimer = setTimeout(dismissSubmission,4200);
}

function dismissSubmission() {
  clearTimeout(submissionTimer);
  byId('submission-toast').hidden = true;
  byId('submission-notice').textContent = '';
}
byId('dismiss-submission').addEventListener('click',dismissSubmission);

function showReferenceTasks(show) {
  if (viewingReferences === show) { draw(); return; }
  viewingReferences = show;
  byId('creation').hidden = show;
  byId('reference-tasks').hidden = !show;
  byId(show ? 'nav-reference' : 'nav-create').setAttribute('aria-current','page');
  byId(show ? 'nav-create' : 'nav-reference').removeAttribute('aria-current');
  status('','','reference-tasks-status');
  window.scrollTo(0,0);
  draw();
  syncInlinePreview();
  byId(show ? 'reference-tasks-title' : 'nav-create').focus({preventScroll:true});
  syncState();
}

function openCreationHome() {
  if (!state?.draft) {
    showReferenceTasks(false);
    return;
  }
  perform('正在保存草稿…',() => api('draft/leave',{}),{
    statusId:viewingReferences ? 'reference-tasks-status' : 'status',
    after:() => {
      showReferenceTasks(false);
      window.scrollTo(0,0);
    }
  });
}
byId('nav-create').addEventListener('click',openCreationHome);
byId('reference-create').addEventListener('click',openCreationHome);
byId('nav-reference').addEventListener('click',() => showReferenceTasks(true));

function makeReferenceTask(job) {
  const row = document.createElement('li');
  row.className = 'reference-task';
  const thumbnail = document.createElement('span');
  thumbnail.className = 'reference-thumb';
  if (job.cover) {
    const image = document.createElement('img');
    image.src = job.cover;
    image.alt = '';
    thumbnail.append(image);
  } else {
    thumbnail.setAttribute('aria-hidden','true');
    thumbnail.innerHTML = '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="3"/><path d="m10 9 5 3-5 3Z"/></svg>';
  }
  const info = document.createElement('span');
  info.className = 'reference-task-info';
  const name = document.createElement('strong');
  name.className = 'reference-task-name';
  name.textContent = job.name;
  const details = document.createElement('span');
  details.className = 'reference-task-state';
  details.dataset.status = job.status;
  if (job.status === 'done') {
    details.textContent = '解析完成 · ' + job.slots + ' 个素材槽' + (job.titles ? ' · ' + job.titles + ' 段文字' : '');
    details.title = job.note ?? '';
  } else {
    details.textContent = job.kind === 'edit' ? job.progress : job.status === 'running' ? job.progress ?? '解析中' :
      job.status === 'queued' ? '排队中' : '解析失败 · ' + job.error;
  }
  info.append(name,details);
  if (job.draftId) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'reference-open';
    button.dataset.referenceJob = job.id;
    const arrow = document.createElement('span');
    arrow.textContent = '›';
    arrow.className = 'reference-open-arrow';
    arrow.setAttribute('aria-hidden','true');
    button.append(thumbnail,info,arrow);
    button.addEventListener('click',() => perform('正在打开草稿…',() => api('draft/open',{id:job.draftId}),{
      statusId:'reference-tasks-status',
      after:() => {
        status();
        showReferenceTasks(false);
        if (job.kind === 'edit') { editMode = 'ai'; draw(); }
        if (job.note) status(job.note);
      }
    }));
    row.append(button);
  } else {
    row.append(thumbnail,info);
    if (job.status === 'failed') {
      const retry = document.createElement('button');
      retry.type = 'button';
      retry.className = 'text-button';
      const douyin = douyinLink(job.noteURL);
      const url = douyin || xiaohongshuLink(job.noteURL);
      retry.textContent = url ? '打开' + (douyin ? '抖音' : '小红书') : '重新导入';
      retry.addEventListener('click',() => {
        if (url) confirmReferenceAccess(url,{statusId:'reference-tasks-status'});
        else openCreationHome();
      });
      row.append(retry);
    }
  }
  return row;
}

function drawReferenceTasks() {
  if (!state) return;
  const jobs = [...(state.editJobs ?? webEditJobs),...(state.referenceJobs ?? [])];
  const pending = jobs.filter(job => !['done','failed'].includes(job.status)).length;
  byId('reference-dot').hidden = !pending;
  byId('nav-reference').setAttribute('aria-label',pending ? '剪辑中，' + pending + ' 个待完成任务' : '剪辑中');
  const signature = JSON.stringify(jobs);
  const list = byId('reference-task-list');
  if (referenceSignature !== signature) {
    const focused = document.activeElement?.dataset.referenceJob;
    referenceSignature = signature;
    list.replaceChildren(...jobs.map(makeReferenceTask));
    list.querySelector('[data-reference-job="' + CSS.escape(focused ?? '') + '"]')?.focus();
    byId('reference-tasks-empty').hidden = jobs.length > 0;
    const latest = jobs[0];
    byId('reference-announcement').textContent = latest?.status === 'done' ? latest.name + '解析完成' :
      latest?.status === 'failed' ? latest.name + '解析失败' : '';
  }
  for (const button of list.querySelectorAll('button')) button.disabled = busy;
}

function referenceImported(data) {
  pendingReference = null;
  byId('composer').reset();
  byId('connect-model').hidden = true;
  if (!data.referenceJobId) {
    note(data);
    return;
  }
  if (!state.draft) homePrompt = '';
  showReferenceTasks(true);
  showSubmission('已提交，可在「剪辑中」查看进度');
}

function confirmReferenceAccess(url,{read,statusId = 'status'} = {}) {
  const dialog = byId('reference-consent');
  const hostname = new URL(url).host;
  byId('reference-consent-message').textContent = '允许 Nous Cut 访问 ' + hostname +
    '？如需登录，请在第三方网页自行完成。网页端可以上传从原帖保存的视频。';
  const readButton = byId('reference-consent-read');
  readButton.hidden = !read;
  readButton.onclick = read ? () => {
    dialog.close();
    read();
  } : null;
  byId('reference-consent-open').onclick = () => {
    window.open(url,'_blank','noopener,noreferrer');
    dialog.close();
    status('请在网页完成登录。保存视频后，回到 AI 创作上传。','',statusId);
  };
  dialog.showModal();
}

function openReferencePage() {
  if (!pendingReference || busy) return;
  const {url,text,kind} = pendingReference;
  const web = kind !== 'xiaohongshu';
  const nameOfSite = kind === 'douyin' ? '抖音' : web ? '参考网页' : '小红书';
  const bridge = window.webkit?.messageHandlers?.[web ? 'referenceBrowser' : 'xiaohongshu'];
  const name = text.split(/https?\\?:\/\//i)[0].trim();
  const desktopRoute = 'reference/link?queue=1&name=' + encodeURIComponent(name);
  if (!bridge) {
    const read = !window.nousCutLocal && kind === 'web' ? () => perform('正在提交参考链接…',
      () => api(desktopRoute,{url}),{after:referenceImported}) : undefined;
    confirmReferenceAccess(url,{read});
    return;
  }
  return perform('等待授权打开' + nameOfSite + '…',async () => {
    const {mediaURL,pageURL} = await bridge.postMessage(url);
    if (!mediaURL) return;
    status('正在提交参考视频…');
    const route = !window.nousCutLocal ? desktopRoute :
      web ? 'reference/web' : 'reference/xiaohongshu';
    return api(route,{url:mediaURL,pageURL,name});
  },{after:data => {
    if (data) referenceImported(data);
    else status('未提交解析。可重新打开网页，或上传本地参考视频。');
  }});
}
byId('xiaohongshu-login').addEventListener('click',openReferencePage);

byId('attach').addEventListener('click',() => selectPhotos());
byId('more-add').addEventListener('click',() => byId('attach-dialog').showModal());
const titleSelection = byId('title-selection');
const titleContent = byId('title-content');
function loadTitle() {
  titleContent.value = state.project.titles.find(title => title.id === titleSelection.value)?.text ?? '';
  status('','','title-status');
}
byId('edit-titles').addEventListener('click',() => {
  titleSelection.replaceChildren(...state.project.titles.map(({id,label,start},index) =>
    new Option((label || '文字 ' + (index+1)) + ' · ' + start.toFixed(1) + ' 秒',id)));
  loadTitle();
  byId('reference-title-hint').hidden = !(window.nousCutLocal && state.project.reference);
  byId('titles-dialog').showModal();
});
titleSelection.addEventListener('change',loadTitle);
byId('title-form').addEventListener('submit',event => {
  event.preventDefault();
  perform('正在保存文字…',() => api('template/text',{id:titleSelection.value,text:titleContent.value}),
    {statusId:'title-status',after:() => byId('titles-dialog').close()});
});
byId('choose-reference').addEventListener('click',() => { byId('attach-dialog').close(); requestReference(); });
function chooseTemplate() {
  if (busy) return;
  if (byId('attach-dialog').open) byId('attach-dialog').close();
  const dialog = byId('template-dialog');
  byId('template-choices').replaceChildren();
  byId('template-empty').hidden = true;
  dialog.showModal();
  perform('正在读取本机模板…',() => api('templates',{}),{statusId:'template-status',after:({templates}) => {
    const buttons = templates.map(template => {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'template-card';
      const cover=document.createElement('span');
      cover.className='template-cover';
      if (template.cover) {
        const image=new Image();
        image.src=template.cover;
        image.alt='';
        cover.append(image);
      }
      const duration=document.createElement('small');
      duration.textContent=template.duration ? timecode(template.duration) : template.slots+' 段';
      cover.append(duration);
      const name=document.createElement('strong');
      name.textContent=template.name;
      const detail=document.createElement('small');
      detail.textContent=template.slots+' 个素材槽'+(template.titles?' · '+template.titles+' 段文字':'');
      button.append(cover,name,detail);
      button.addEventListener('click',() => {
        byId('template-dialog').close();
        perform('正在打开模板…',() => api('template/select',{id:template.id}),{after:note});
      });
      return button;
    });
    byId('template-choices').replaceChildren(...buttons);
    if (window.nousCutLocal) byId('template-empty').textContent = '在编辑器中选择「存为模板」即可再次使用。';
    byId('template-empty').hidden = templates.length > 0;
  }});
}
byId('choose-template').addEventListener('click',chooseTemplate);
byId('start-template').addEventListener('click',chooseTemplate);
byId('start-assets').addEventListener('click',() => selectPhotos());
byId('start-reference').addEventListener('click',requestReference);
byId('local-reference').addEventListener('click',requestReference);
byId('choose-assets').addEventListener('click',() => { byId('attach-dialog').close(); selectPhotos(null,{files:true}); });
byId('batch-fill').addEventListener('click',() => showFill(shotTarget(state.project.shots[0].id),true));
byId('fill-upload').addEventListener('click',() => selectPhotos(fillSelection.target));
byId('fill-from-here').addEventListener('click',() => showFill(fillSelection.target,true));
byId('fill-apply').addEventListener('click',() => applyFill(fillSelection.target,fillSelection.selected,true));
byId('fill-picked').addEventListener('click',event => {
  const index = event.target.closest('[data-remove]')?.dataset.remove;
  if (index === undefined) return;
  fillSelection.selected.splice(Number(index),1);
  status('','','fill-status');
  updateFillControls(busy);
});
byId('fill-choices').addEventListener('click',event => {
  const id = event.target.closest('[data-asset]')?.dataset.asset;
  if (!id) return;
  const {target,batch,selected,limit} = fillSelection;
  if (!batch) return applyFill(target,[id],false);
  if (selected.length >= limit) return status('已选满 ' + limit + ' 项，可移除后再选。','','fill-status');
  selected.push(id);
  status('','','fill-status');
  updateFillControls(busy);
});
for (const button of document.querySelectorAll('.close')) {
  button.addEventListener('click',() => button.closest('dialog').close());
}
function selectSwapSource(id) {
  swapSource = id;
  for (const card of shotList.children) {
    const selected = card.dataset.slot === id;
    card.classList.toggle('swap-source',selected);
    card.querySelector('.swap-handle')?.setAttribute('aria-pressed',String(selected));
  }
  if (id) status('点另一个镜头交换素材。再次点手柄可取消。','','swap-status');
  else if (byId('swap-status').dataset.tone === 'selecting') status('','','swap-status');
  if (id) byId('swap-status').dataset.tone = 'selecting';
}

async function swapShots(first,second) {
  selectSwapSource();
  if (first === second) return;
  const refresh = Boolean(state.rendered);
  const result = await perform('正在交换素材…',
    () => api('fill/swap',{...shotTarget(first),otherShotId:second}),{statusId:'swap-status'});
  if (result) status('已交换素材。','','swap-status');
  if (result && refresh && !byId('render').disabled) await previewMedia();
}

function updateShotTools(locked = busy) {
  const shot = state.project.shots.find(shot => shot.id === selectedShot);
  const asset = state.assets.find(asset => asset.id === shot?.asset);
  const {project,assets} = state;
  const guide = selectedMaterialGuide(project,assets,selectedShot);
  byId('scope-label').hidden = !guide;
  byId('scope-label').textContent = guide ? guide.label + '　×' : '';
  byId('scope-label').setAttribute('aria-label', guide ? '清除选择，回到整片编辑' : '当前范围');
  byId('prompt').placeholder = pendingQuestion() ? '也可以直接回答 AI…' : byId('prompt').dataset.revise ? '描述这次试剪还需要怎么调整…' : guide ? (guide.template ? '说说想把这个素材槽换成什么…' : '想怎么改' + guide.label + '？') :
    project.template ? '例如，把开头的名字改成我的名字…' : project.shots.length ? '例如，让第 1 段慢慢放大…' :
    assets.length ? '例如，用这些照片做一条竖屏视频…' : '粘贴参考链接，或说说怎么剪…';
  byId('help').lastChild.textContent = guide ? ' 这段怎么改' : ' 怎么说';
  byId('shot-tools').hidden = !asset || editMode !== 'free';
  drawManualTools(shot,asset,locked);
  byId('replace-shot').disabled = locked;
  byId('crop-shot').disabled = locked || !asset?.cover;
  for (const card of shotList.children) {
    const active = Boolean(asset && card.dataset.slot === selectedShot);
    card.classList.toggle('shot-selected',active);
    const button = card.querySelector('.shot');
    if (!button.querySelector('.empty')) button.setAttribute('aria-pressed',String(active));
  }
}

byId('scope-label').addEventListener('click',() => {
  selectedShot = undefined;
  draw();
});

const cropForm = byId('crop-form');
const cropFrame = byId('crop-frame');
const cropDialog = byId('crop-dialog');
let cropTarget;
let cropDrag;
const cropValues = () => Object.fromEntries(['scale','x','y'].map(key => [key,Number(cropForm.elements[key].value)]));

function drawCrop() {
  const {scale,x,y} = cropValues();
  const size = 100/scale;
  const area = byId('crop-area');
  Object.assign(area.style,{width:size+'%',height:size+'%',left:(100-size)*x/100+'%',top:(100-size)*y/100+'%'});
  cropForm.elements.x.disabled = cropForm.elements.y.disabled = busy || scale === 1;
}
function setCrop({scale = 1,x = 50,y = 50}) {
  cropForm.elements.scale.value = scale;
  cropForm.elements.x.value = x;
  cropForm.elements.y.value = y;
  drawCrop();
}
byId('replace-shot').addEventListener('click',() => showFill(shotTarget(selectedShot)));
byId('crop-shot').addEventListener('click',() => {
  const shot = state.project.shots.find(shot => shot.id === selectedShot);
  const asset = state.assets.find(asset => asset.id === shot?.asset);
  if (!asset?.cover) return;
  cropTarget = shotTarget(selectedShot);
  byId('crop-image').src = asset.cover;
  status('','','crop-status');
  setCrop(shot.crop ?? {});
  cropDialog.showModal();
});
cropForm.addEventListener('input',drawCrop);
byId('crop-reset').addEventListener('click',() => setCrop({}));
cropFrame.addEventListener('pointerdown',event => {
  const values = cropValues();
  if (busy || values.scale === 1 || !event.isPrimary || event.button !== 0) return;
  cropDrag = {pointer:event.pointerId,startX:event.clientX,startY:event.clientY,...values};
  cropFrame.setPointerCapture(event.pointerId);
});
cropFrame.addEventListener('pointermove',event => {
  if (cropDrag?.pointer !== event.pointerId) return;
  const fraction = 1 - 1/cropDrag.scale;
  const width = cropFrame.clientWidth * fraction;
  const height = cropFrame.clientHeight * fraction;
  cropForm.elements.x.value = Math.round(cropDrag.x + 100*(event.clientX-cropDrag.startX)/width);
  cropForm.elements.y.value = Math.round(cropDrag.y + 100*(event.clientY-cropDrag.startY)/height);
  drawCrop();
});
cropFrame.addEventListener('lostpointercapture',() => { cropDrag = undefined; });
cropForm.addEventListener('submit',async event => {
  event.preventDefault();
  const refresh = Boolean(state.rendered);
  const crop = cropValues();
  const result = await perform('正在应用裁剪…',() => api('fill/crop',{...cropTarget,crop}),
    {statusId:'crop-status',after:() => cropDialog.close()});
  if (result && refresh && !byId('render').disabled) await previewMedia();
});

function cancelShotDrag() {
  if (!shotDrag) return;
  cancelAnimationFrame(shotDrag.frame);
  shotDrag.card.classList.remove('drag-source');
  shotDrag.target?.classList.remove('swap-target');
  shotList.classList.remove('dragging');
  shotDrag = undefined;
}

function trackShotDrag() {
  const drag = shotDrag;
  const bounds = shotList.getBoundingClientRect();
  const inside = drag.y >= bounds.top && drag.y <= bounds.bottom && drag.x >= bounds.left && drag.x <= bounds.right;
  if (inside && drag.x < bounds.left + 25) shotList.scrollLeft -= 9;
  if (inside && drag.x > bounds.right - 25) shotList.scrollLeft += 9;
  const card = inside ? document.elementFromPoint(drag.x,drag.y)?.closest('.shot-card') : null;
  drag.target?.classList.remove('swap-target');
  drag.target = card?.parentElement === shotList && card !== drag.card ? card : null;
  drag.target?.classList.add('swap-target');
  drag.frame = requestAnimationFrame(trackShotDrag);
}

shotList.addEventListener('pointerdown',event => {
  const handle = event.target.closest('[data-swap]');
  if (!handle || handle.disabled || !event.isPrimary || event.button !== 0) return;
  ignoredSwapClick = undefined;
  shotDrag = {handle,card:handle.parentElement,pointer:event.pointerId,startX:event.clientX,startY:event.clientY};
  handle.setPointerCapture(event.pointerId);
});
shotList.addEventListener('pointermove',event => {
  if (shotDrag?.pointer !== event.pointerId) return;
  const drag = shotDrag;
  drag.x = event.clientX;
  drag.y = event.clientY;
  if (drag.moved || Math.hypot(drag.x-drag.startX,drag.y-drag.startY) < 7) return;
  drag.moved = true;
  selectSwapSource();
  drag.card.classList.add('drag-source');
  shotList.classList.add('dragging');
  trackShotDrag();
});
shotList.addEventListener('pointerup',event => {
  if (shotDrag?.pointer !== event.pointerId) return;
  const {handle,moved} = shotDrag;
  const card = document.elementFromPoint(event.clientX,event.clientY)?.closest('.shot-card');
  const destination = card?.parentElement === shotList ? card.dataset.slot : null;
  cancelShotDrag();
  if (!moved) return;
  ignoredSwapClick = handle;
  if (destination) swapShots(handle.dataset.swap,destination);
});
for (const type of ['pointercancel','lostpointercapture']) {
  shotList.addEventListener(type,event => {
    if (shotDrag?.pointer === event.pointerId) cancelShotDrag();
  });
}
shotList.addEventListener('keydown',event => {
  if (event.key === 'Escape') {
    cancelShotDrag();
    selectSwapSource();
    selectedShot = undefined;
    updateShotTools();
  }
});
shotList.addEventListener('click',event => {
  const handle = event.target.closest('[data-swap]');
  if (handle) {
    if (handle.disabled) return;
    if (event.detail && handle === ignoredSwapClick) {
      ignoredSwapClick = undefined;
      return;
    }
    const id = handle.dataset.swap;
    if (swapSource && swapSource !== id) swapShots(swapSource,id);
    else selectSwapSource(swapSource === id ? undefined : id);
    return;
  }
  const button = event.target.closest('[data-shot]');
  if (!button || button.disabled) return;
  const id = button.dataset.shot;
  if (swapSource) return swapShots(swapSource,id);
  const target = shotTarget(id);
  const index = state.project.shots.findIndex(shot => shot.id === id);
  if (!state.project.shots[index].asset) return selectPhotos(target);
  selectedShot = id;
  updateShotTools();
  if (previewURL()) {
    const seconds = state.project.shots[index].sourceStart !== undefined ? state.project.shots[index].sourceStart/1000 : state.project.shots.slice(0,index).reduce((sum,shot) => sum + shot.duration,0)/1000;
    seek(seconds);
  }
});
byId('replacement').addEventListener('click',async event => {
  const decision = event.target.closest('[data-replacement]')?.dataset.replacement;
  if (!decision || !state.replacement) return;
  const result = await perform('正在处理替换…',() => api('replacement',{id:state.replacement.id,decision}));
  if (result && !state.replacement) byId('prompt').focus({preventScroll:true});
});

byId('reference-file').addEventListener('change',async event => {
  const input = event.target;
  const file = input.files[0];
  if (!file) return;
  const name = file.name.replace(/\.[^.]+$/,'');
  await perform('正在提交参考视频…',() => api('reference/upload?queue=1&name=' + encodeURIComponent(name),file),
    {after:referenceImported});
  input.value = '';
});
async function importFiles(event) {
  const input = event.target;
  const files = [...input.files];
  const target = fileTarget;
  fileTarget = undefined;
  input.value = '';
  if (!files.length) return;
  await importPhotos(target,async () => {
    let next;
    let failed = 0;
    const assetIds = [];
    for (const [index,file] of files.entries()) {
      status('正在导入 ' + (index+1) + '/' + files.length + ' 项…','',fillDialog.open ? 'fill-status' : 'status');
      try {
        const result = await api('upload?name=' + encodeURIComponent(file.name),file);
        next = result.state;
        assetIds.push(result.assetId);
      } catch (error) {
        if (files.length === 1) throw error;
        failed++;
      }
    }
    return {state:next,assetIds,failed};
  },'正在导入素材…');
}
byId('asset-file').addEventListener('change',importFiles);
byId('fill-file').addEventListener('change',importFiles);

byId('composer').addEventListener('submit',async event => {
  event.preventDefault();
  const input = byId('prompt');
  const text = input.value.trim();
  if (!text || busy || !state) return;
  input.blur();
  const question = pendingQuestion();
  if (question) {
    const result = await answerQuestion(question,{text});
    if (result) input.value = '';
    return;
  }
  if (readyTrial() && editMode === 'ai' && byId('prompt').dataset.revise) {
    const result = await perform('正在继续试剪…',()=>api('trial',{draftId:state.draft.id,id:state.trial.id,decision:'revise',text}));
    if (result) { input.value = ''; delete input.dataset.revise; }
    return;
  }
  const url = text.match(/https?\\?:\/\/[^\s\u3000〈〉《》【】？，。]+/i)?.[0]
    .replace('\\:',':').replace(/[.,;!！、)）\]]+$/u,'');
  if (!url && !state.config?.edit) {
    byId('connect-model').hidden = false;
    status('先配置一个剪辑模型。这句指令会保留在输入框。');
    return;
  }
  if (!url && !state.project.shots.length && !state.assets.length) {
    status('先上传要剪的照片或视频，再发送这句指令。');
    byId('start-assets').focus();
    return;
  }
  pendingReference = null;
  if (!url) {
    const draftId = state.draft.id;
    const targetId = state.project.shots.find(shot => shot.id === selectedShot && shot.asset)?.id;
    if (submission?.text !== text || submission?.draftId !== draftId || submission?.targetId !== targetId) {
      const bytes = crypto.getRandomValues(new Uint8Array(16));
      const id = Array.from(bytes,byte => byte.toString(16).padStart(2,'0')).join('');
      submission = {id,draftId,text,targetId};
    }
    const result = await perform('正在加入队列…',() => api('chat',submission));
    if (result) {
      submission = null;
      if (input.value.trim() === text) input.value = '';
      input.blur();
      if (!state.draft) showSubmission('已发送剪辑指令');
      syncState();
    }
    return;
  }
  let address;
  try {
    address = new URL(url);
    if (address.protocol === 'http:') address.protocol = 'https:';
    if (address.username || address.password) address = null;
  } catch { address = null; }
  if (!address) {
    status('链接格式无效，请粘贴完整的网址。','error');
    return;
  }
  const xiaohongshu = xiaohongshuLink(address.href);
  const douyin = douyinLink(address.href);
  pendingReference = {url:xiaohongshu || douyin || address.href,text,
    kind:xiaohongshu ? 'xiaohongshu' : douyin ? 'douyin' : 'web'};
  input.blur();
  draw();
  await openReferencePage();
});
byId('prompt').addEventListener('input',() => {
  if (!pendingReference || busy) return;
  pendingReference = null;
  status();
  draw();
});
byId('prompt').addEventListener('keydown',event => {
  if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') byId('composer').requestSubmit();
});

const modelInputs = [modelForm.elements.edit,modelForm.elements.vision];
function showModelFields(models = []) {
  for (const input of modelInputs) {
    const current = modelForm.elements[input.name];
    const value = current.value;
    if (!models.length) {
      if (current !== input) current.replaceWith(input);
      input.value = value;
      continue;
    }
    const select = document.createElement('select');
    select.name = input.name;
    select.add(new Option(input.name === 'edit' ? '选择支持工具调用的模型' : '暂不配置视觉模型',''));
    for (const id of models) select.add(new Option(id,id));
    if (value && !models.includes(value)) select.add(new Option(value + '（当前填写）',value));
    select.value = value;
    current.replaceWith(select);
  }
  byId('manual-models').hidden = !models.length;
}

function openModelSettings() {
  showModelFields();
  modelForm.reset();
  for (const name of ['endpoint','edit','vision']) modelForm.elements[name].value = state?.config?.[name] ?? '';
  for (const control of modelForm.elements) control.disabled = busy;
  modelForm.elements.key.placeholder = state?.config?.keySaved ? '已保存，留空沿用' : '本地无认证接口可留空';
  status('','','model-status');
  byId('settings-dialog').showModal();
}
byId('settings').addEventListener('click',openModelSettings);
byId('connect-model').addEventListener('click',openModelSettings);
function configPayload() { return Object.fromEntries(new FormData(modelForm)); }
for (const name of ['endpoint','key']) {
  modelForm.elements[name].addEventListener('input',() => {
    showModelFields();
    status('','','model-status');
  });
}
byId('manual-models').addEventListener('click',() => {
  showModelFields();
  status('','','model-status');
  modelForm.elements.edit.focus();
});
byId('fetch-models').addEventListener('click',async () => {
  if (!modelForm.elements.endpoint.reportValidity()) return;
  const {endpoint,key} = configPayload();
  const result = await perform('正在获取模型…',() => api('models',{endpoint,key}),{statusId:'model-status'});
  if (!result || !byId('settings-dialog').open) return;
  showModelFields(result.models);
  status(result.models.length ? '已获取 ' + result.models.length + ' 个模型。' : '接口未返回可选模型，可以手动输入模型 ID。','','model-status');
  modelForm.elements.edit.focus();
});
modelForm.addEventListener('submit',event => {
  event.preventDefault();
  const config = configPayload();
  perform('正在保存…',() => api('config',config),{statusId:'model-status',after:() => {
    byId('settings-dialog').close();
    byId('connect-model').hidden = Boolean(state.config?.edit);
    status('模型设置已保存。');
    byId('prompt').focus();
  }});
});
for (const button of modelForm.querySelectorAll('[data-test]')) {
  button.addEventListener('click',() => {
    if (!modelForm.reportValidity()) return;
    const config = {...configPayload(),kind:button.dataset.test};
    perform('正在调用模型…',() => api('test',config),
      {statusId:'model-status',after:result => status(result.message,'','model-status')});
  });
}
byId('undo').addEventListener('click',async () => {
  const refresh = Boolean(state.rendered);
  const result = await perform('正在撤销…',() => api('undo',{}),{after:note});
  if (result && refresh && !byId('render').disabled) await previewMedia();
});

function captionOverlays(project) {
  const {width,height} = project.canvas;
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const context = canvas.getContext('2d');
  const size = Math.max(12, Math.round(Math.min(width,height)*.047));
  context.font = '600 ' + size + 'px sans-serif';
  context.textAlign = 'center';
  context.textBaseline = 'middle';
  return project.shots.map(shot => {
    if (!shot.caption) return null;
    context.clearRect(0,0,width,height);
    const lines = [];
    let line = '';
    for (const char of shot.caption) {
      if (char === '\n' || context.measureText(line+char).width > width*.83) {
        lines.push(line);
        line = char === '\n' ? '' : char;
      } else line += char;
    }
    if (line) lines.push(line);
    for (const [index,text] of lines.entries()) {
      const y = height*.88 - (lines.length-1-index)*size*1.25;
      const measured = context.measureText(text).width;
      context.fillStyle = 'rgba(0,0,0,.67)';
      context.fillRect((width-measured)/2-size*.3,y-size*.62,measured+size*.6,size*1.23);
      context.fillStyle = '#fff';
      context.fillText(text,width/2,y);
    }
    return canvas.toDataURL('image/png').split(',')[1];
  });
}

const overlayPayload = () => state.project.template ? {} : {overlays:captionOverlays(state.project)};

let previewFrame;
let previewSignature;
function syncInlinePreview() {
  if (!window.nousCutLocal || previewFrame) return;
  previewFrame = requestAnimationFrame(() => {
    previewFrame = undefined;
    const trialOpen = byId('trial-dialog').open;
    const url = previewURL() ?? '';
    const target = byId(trialOpen ? 'trial-inline-player' : 'inline-player');
    const rect = target.getBoundingClientRect();
    const viewport = window.visualViewport;
    const offsetLeft = viewport?.offsetLeft ?? 0;
    const offsetTop = viewport?.offsetTop ?? 0;
    const scale = viewport?.scale ?? 1;
    const viewportBottom = offsetTop + (viewport?.height ?? innerHeight);
    const repeatDialogs = [...document.querySelectorAll('dialog[open]')].some(dialog=>dialog.id !== 'trial-dialog');
    const overlays = [...document.querySelectorAll('.home-nav, .compose-wrap')]
      .filter(node=>node.getClientRects().length && ['sticky','fixed'].includes(getComputedStyle(node).position));
    if (!trialOpen && !byId('trial-controls').hidden) overlays.push(byId('trial-controls'));
    const overlayTop = overlays.reduce((bottom,node)=>Math.min(bottom,node.getBoundingClientRect().top),viewportBottom);
    const blocked = !trialOpen && (!byId('question-card').hidden || document.body.classList.contains('history-open'));
    const layout = !url || !rect.width || !rect.height || document.hidden || viewingReferences || repeatDialogs || blocked ? null : {
      left:(rect.left-offsetLeft)*scale, top:(rect.top-offsetTop)*scale,
      width:rect.width*scale, height:rect.height*scale, bottom:(overlayTop-offsetTop)*scale
    };
    const signature = JSON.stringify([url,layout]);
    if (signature === previewSignature) return;
    previewSignature = signature;
    window.nousCutLocal.inlinePreview(url,layout).catch(error => {
      previewSignature = undefined;
      status(error.message,'error');
    });
  });
}

function previewMedia() {
  return perform('正在生成预览…',() => api('render',overlayPayload()),{after:() => {
    byId('preview').hidden = false;
    syncInlinePreview();
  }});
}
byId('render').addEventListener('click',previewMedia);
byId('preview-generate').addEventListener('click',previewMedia);
byId('mode-switch').addEventListener('click',event=>{
  const mode=event.target.closest('[data-mode]')?.dataset.mode;
  if (mode) { editMode=mode; byId('prompt').blur(); draw(); }
});
function bindPlayback(videoId,buttonId) {
  const video=byId(videoId), button=byId(buttonId);
  const update=()=>{
    button.textContent=video.paused ? '▶' : 'Ⅱ';
    button.setAttribute('aria-label',video.paused ? '播放预览' : '暂停预览');
  };
  button.onclick=()=>{
    if(video.paused) video.play().catch(error=>status(error.message,'error'));
    else video.pause();
  };
  for(const event of ['play','pause','ended']) video.addEventListener(event,update);
}
bindPlayback('player','preview-play');
bindPlayback('trial-player','trial-play');
for(const type of ['gesturestart','gesturechange','gestureend']) {
  document.addEventListener(type,event=>event.preventDefault(),{passive:false});
}
document.addEventListener('touchmove',event=>{
  if(event.touches.length>1) event.preventDefault();
},{passive:false});
function seek(seconds) {
  playhead=seconds;
  byId('playhead').value=seconds;
  byId('timeline-time').textContent=timecode(seconds)+' / '+timecode(Number(byId('playhead').max));
  if (!previewURL()) return;
  if (window.nousCutLocal) window.nousCutLocal.seekPreview(seconds).catch(()=>{});
  else if (Number.isFinite(byId('player').duration)) byId('player').currentTime=seconds;
}
byId('playhead').addEventListener('input',event=>seek(Number(event.target.value)));
byId('player').addEventListener('timeupdate',()=>{
  playhead=byId('player').currentTime;
  byId('playhead').value=playhead;
  byId('timeline-time').textContent=timecode(playhead)+' / '+timecode(Number(byId('playhead').max));
});
if (window.nousCutLocal) setInterval(async()=>{
  if (!previewURL() || document.hidden || viewingReferences || (document.querySelector('dialog[open]') && !byId('trial-dialog').open)) return;
  try {
    const seconds=await window.nousCutLocal.previewTime();
    if (byId('trial-dialog').open) { updateTrialTime(seconds); return; }
    if (Number.isFinite(seconds) && !byId('playhead').matches(':active')) {
      playhead=seconds;
      byId('playhead').value=seconds;
      byId('timeline-time').textContent=timecode(seconds)+' / '+timecode(Number(byId('playhead').max));
    }
  } catch {}
},500);
byId('timeline-add').onclick=()=>selectPhotos();
byId('free-add').onclick=()=>selectPhotos();
byId('free-drafts').onclick=openDraftBox;
const trialDialog = byId('trial-dialog');
function updateTrialPlayer() {
  if (!readyTrial()) return;
  const trial = state.trial;
  const url = trialOriginal ? trial.originalUrl : trial.url;
  byId('trial-compare').textContent = trialOriginal ? '看试剪' : '看原稿';
  byId('trial-compare').disabled = !trial.originalUrl;
  byId('trial-change').setAttribute('aria-pressed',String(trialClipOnly));
  byId('trial-full').setAttribute('aria-pressed',String(!trialClipOnly));
  byId('trial-scope').textContent = trialOriginal ? '原稿' : '试剪';
  byId('trial-no-video').hidden = Boolean(url);
  const player = byId('trial-player');
  player.hidden = Boolean(window.nousCutLocal) || !url;
  byId('trial-play').hidden = Boolean(window.nousCutLocal || !url);
  byId('trial-inline-player').hidden = !window.nousCutLocal || !url;
  if (!window.nousCutLocal && url && player.getAttribute('src') !== url) player.src = url;
  const start = trialClipOnly ? trial.start : 0;
  const end = trialClipOnly ? trial.start+trial.duration : trial.totalDuration;
  byId('trial-seek').min = start;
  byId('trial-seek').max = end;
  byId('trial-seek').value = start;
  byId('trial-clock').textContent = timecode(0)+' / '+timecode(Math.max(0,end-start));
  syncInlinePreview();
}
function openTrialPreview() {
  if (!readyTrial()) return;
  trialOriginal = false;
  trialClipOnly = Boolean(state.trial.duration);
  byId('player').pause();
  trialDialog.showModal();
  updateTrialPlayer();
  if (trialClipOnly) setTimeout(()=>seekTrial(state.trial?.start ?? 0),150);
}
function seekTrial(seconds) {
  if (!trialDialog.open || !readyTrial()) return;
  byId('trial-seek').value = seconds;
  if (window.nousCutLocal) window.nousCutLocal.seekPreview(seconds).catch(()=>{});
  else if (Number.isFinite(byId('trial-player').duration)) byId('trial-player').currentTime = seconds;
}
function updateTrialTime(seconds) {
  if (!trialDialog.open) return;
  const slider = byId('trial-seek');
  const start = Number(slider.min), end = Number(slider.max);
  if (trialClipOnly && seconds >= end && end>start) {
    if (window.nousCutLocal) window.nousCutLocal.pausePreview().catch(()=>{});
    else byId('trial-player').pause();
    seekTrial(end);
  }
  slider.value = seconds;
  byId('trial-clock').textContent = timecode(Math.max(0,Math.min(end,seconds)-start))+' / '+timecode(Math.max(0,end-start));
}
byId('trial-seek').oninput = event=>seekTrial(Number(event.target.value));
byId('trial-player').ontimeupdate = ()=>updateTrialTime(byId('trial-player').currentTime);
byId('trial-open').onclick = openTrialPreview;
byId('trial-original').onclick = ()=>{trialOriginal=!trialOriginal;draw();};
byId('trial-back').onclick = ()=>trialDialog.close();
byId('trial-change').onclick = ()=>{trialClipOnly=true;updateTrialPlayer();seekTrial(state.trial.start);};
byId('trial-full').onclick = ()=>{trialClipOnly=false;updateTrialPlayer();seekTrial(0);};
byId('trial-compare').onclick = ()=>{
  trialOriginal=!trialOriginal;
  draw();
  updateTrialPlayer();
  setTimeout(()=>seekTrial(trialClipOnly ? state.trial?.start ?? 0 : 0),150);
};
trialDialog.addEventListener('close',()=>{
  byId('trial-player').pause();
  if (window.nousCutLocal) window.nousCutLocal.pausePreview().catch(()=>{});
  trialOriginal=false;
  draw();
});
async function decideTrial(decision) {
  if (!readyTrial()) return;
  if (decision === 'revise') {
    trialDialog.close();
    byId('prompt').dataset.revise='1';
    byId('prompt').placeholder='描述这次试剪还需要怎么调整…';
    byId('prompt').focus({preventScroll:true});
    return;
  }
  const result = await perform('正在处理试剪…',()=>api('trial',{draftId:state.draft.id,id:state.trial.id,decision}));
  if (result && decision==='apply' && !state.rendered && state.project.shots.length) await previewMedia();
  if (!result && decision==='apply') {
    trialConflictId = state.trial?.id;
    byId('trial-rebase').hidden=false;
    trialDialog.close();
  }
}
byId('trial-controls').addEventListener('click',event=>{
  const decision = event.target.closest('[data-trial]')?.dataset.trial;
  if (decision) decideTrial(decision);
});
byId('trial-apply').onclick = ()=>decideTrial('apply');
byId('trial-revise').onclick = ()=>decideTrial('revise');
byId('ai-later').onclick = openCreationHome;
byId('ai-cancel').onclick = ()=>{const job=activeEdit();if(job) actOnQueue(job,'cancel');};
byId('editor-history').onclick = ()=>{
  document.body.classList.toggle('history-open');
  syncInlinePreview();
};

const manualDefinitions = [
  ['时长','edit_shot',[['duration','时长（秒）',.2,120,.1,shot=>shot.duration/1000]]],
  ['分割','split_shot',[['at','从片段第几秒分割',.2,null,.01,shot=>shot.duration/2000]]],
  ['变速','edit_shot',[['speed','速度倍数',.25,4,.05,shot=>shot.speed??1]],'video'],
  ['音量','edit_shot',[['volume','音量 (%)',0,100,1,shot=>shot.volume??100]],'video'],
  ['动画','edit_shot',[['fade_in','淡入（秒）',0,null,.1,shot=>shot.fadeIn??0],['fade_out','淡出（秒）',0,null,.1,shot=>shot.fadeOut??0]]],
  ['调节','edit_shot',[['brightness','亮度',-1,1,.05,shot=>shot.brightness??0],['contrast','对比度',.25,2,.05,shot=>shot.contrast??1],['saturation','饱和度',0,2,.05,shot=>shot.saturation??1]]],
  ['防抖','edit_shot',[['stabilize','平移防抖强度（0—1，会裁剪边缘）',0,1,.05,shot=>shot.stabilize??0]],'video'],
  ['节拍','edit_shot',[['detect_beats','根据原声分析节拍','choice',[['true','分析节拍'],['false','清除标记']],null,()=> 'true']],'video'],
  ['音频降噪','edit_shot',[['denoise','降噪强度（0—1）',0,1,.05,shot=>shot.denoise??0]],'video'],
  ['音频分离','detach_audio',[],'video'],
  ['字幕','edit_shot',[['caption','字幕内容','text',42,null,shot=>shot.caption??'']]],
  ['人像抠像','edit_shot',[['person_cutout','自动分离人物与背景','choice',[['true','开启'],['false','关闭']],null,shot=>String(!shot.personCutout)]], 'native'],
  ['智能裁剪','edit_shot',[['smart_crop','按人物位置自动取景','choice',[['true','开启'],['false','关闭']],null,shot=>String(!shot.smartCrop)]], 'native'],
  ['滤镜','edit_shot',[['filter','滤镜','choice',[['none','无'],['warm','暖色'],['cool','冷色'],['mono','黑白'],['film','胶片']],null,shot=>shot.filter??'none']]],
  ['清晰度','edit_shot',[['sharpness','基础锐化',0,1,.05,shot=>shot.sharpness??0]]],
  ['蒙版','edit_shot',[['mask.shape','形状','choice',[['none','无'],['circle','圆形'],['rectangle','矩形']],null,shot=>shot.mask?.shape??'none'],['mask.size','大小 (%)',10,100,1,shot=>shot.mask?.size??80]]],
  ['倒放','edit_shot',[['reverse','播放方向（倒放时原声静音）','choice',[['true','倒放'],['false','正向']],null,shot=>String(!shot.reverse)]],'video'],
  ['定格','edit_shot',[['freeze_at','原视频定格时间（秒）',0,'source',.01,shot=>shot.freezeAt??(shot.offset??0)/1000],['duration','停留时长（秒）',.2,120,.1,shot=>shot.duration/1000]],'video'],
  ['解除定格','edit_shot',[['clear_freeze','恢复视频','choice',[['true','恢复正常播放']],null,()=>'true']], 'video'],
  ['画中画','set_picture_in_picture',[['asset','选择叠加素材','assets',null,null,shot=>shot.pictureInPicture?.asset??''],['size','大小 (%)',10,70,1,shot=>shot.pictureInPicture?.size??30],['x','横向位置 (%)',0,100,1,shot=>shot.pictureInPicture?.x??96],['y','纵向位置 (%)',0,100,1,shot=>shot.pictureInPicture?.y??94]]],
  ['基础属性','edit_shot',[['zoom','缩放倍数',1,3,.05,shot=>shot.zoom??1]]],
  ['不透明度','edit_shot',[['opacity','不透明度 (%)',0,100,1,shot=>shot.opacity??100]]],
  ['复制','duplicate_shot',[]],['删除','remove_shot',[]]
];
function drawManualTools(shot,asset,locked) {
  const signature=JSON.stringify([shot?.id,state.version,locked,asset?.kind,state.project.template]);
  if (manualSignature===signature) return;
  manualSignature=signature;
  const primary=byId('manual-tools'), end=byId('manual-end'), more=byId('more-tools-list');
  for (const holder of [primary,end,more]) holder.replaceChildren();
  byId('more-tools').hidden=true;
  if (!shot || !asset || state.project.template || state.project.reference) return;
  for (const definition of manualDefinitions) {
    const [label,name,fields,kind]=definition;
    if (kind==='native' && !window.nousCutLocal || kind==='video' && asset.kind!=='video') continue;
    if (label==='解除定格' && shot.freezeAt===undefined) continue;
    if (['音频分离','音频降噪'].includes(label) && (asset.audio===false || asset.hasAudio===false || shot.volume===0)) continue;
    const button=document.createElement('button');
    button.className='subtle'; button.type='button';
    button.textContent=label==='调节' ? '调色' : label;
    button.disabled=locked;
    button.onclick=()=>{
      if (byId('more-tools-dialog').open) byId('more-tools-dialog').close();
      openManual(shot,definition);
    };
    const holder=['时长','分割'].includes(label) ? primary : ['调节','复制'].includes(label) ? end : more;
    holder.append(button);
  }
  byId('more-tools').hidden=!more.childElementCount;
  byId('more-tools').disabled=locked;
}
byId('more-tools').onclick=()=>byId('more-tools-dialog').showModal();

function drawAudioTracks(locked) {
  const tracks=state.project.audioClips??[];
  const signature=JSON.stringify([tracks,locked,state.version,editMode]);
  if (audioSignature===signature) return;
  audioSignature=signature;
  const holder=byId('audio-tracks');
  holder.hidden=!tracks.length;
  holder.replaceChildren(...tracks.map(track=>{
    const button=document.createElement('button');
    button.type='button';button.className='audio-clip';button.disabled=locked||editMode==='ai';
    button.textContent='♫ '+track.label+' · '+timecode(track.start/1000)+' · '+(track.duration/1000).toFixed(1)+'s';
    button.onclick=()=>openManual(track,['独立音轨','edit_audio',[['volume','音量 (%)',0,100,1,clip=>clip.volume],
      ['start','起始位置（秒）',0,120,.1,clip=>clip.start/1000],
      ['denoise','降噪强度（0—1）',0,1,.05,clip=>clip.denoise??0],
      ['remove','删除音轨','choice',[['false','保留'],['true','删除']],null,()=>'false']]]);
    return button;
  }));
}
function openManual(shot,[label,name,fields]) {
  manualTarget={draftId:state.draft.id,version:state.version,name,shotId:shot.id};
  byId('manual-title').textContent=label;
  const holder=byId('manual-fields');holder.replaceChildren();
  if (!fields.length) { const hint=document.createElement('p');hint.textContent='确认'+label+'当前镜头？';holder.append(hint); }
  for (const [key,title,min,max,step,value] of fields) {
    const row=document.createElement('label');row.textContent=title;
    const input=document.createElement(min==='choice'||min==='assets'?'select':'input');
    input.name=key;
    if (min==='choice'||min==='assets') {
      const options=min==='assets'?[['','移除画中画'],...state.assets.filter(asset=>['image','video'].includes(asset.kind)).map(asset=>[asset.id,asset.name])]:max;
      for(const [id,label] of options) input.add(new Option(label,id));
      input.dataset.kind='string';
    } else if (min==='text') {
      input.type='text';input.maxLength=max;input.dataset.kind='string';
    } else {
      input.type='number';input.min=min;input.max=max==='source'?Math.max(0,(state.assets.find(asset=>asset.id===shot.asset)?.duration??0)-.04):max??(shot.duration/1000-(key==='at'?.2:0));input.step=step;input.required=true;
    }
    input.value=value(shot);
    row.append(input);holder.append(row);
  }
  status('','','manual-status');byId('manual-dialog').showModal();
}
byId('manual-form').addEventListener('submit',async event=>{
  event.preventDefault();
  const args=manualTarget.name==='edit_audio'?{audio_id:manualTarget.shotId}:{shot_id:manualTarget.shotId};
  for (const [key,value] of new FormData(event.target)) {
    const field=event.target.elements.namedItem(key);
    const parsed=['clear_freeze','remove','reverse','person_cutout','smart_crop','detect_beats'].includes(key)?value==='true':field.dataset.kind==='string'?value:Number(value);
    const [parent,child]=key.split('.');
    if(child) (args[parent]??={})[child]=parsed;
    else args[key]=parsed;
  }
  const {draftId,version,name}=manualTarget;
  const result=await perform('正在应用…',()=>api('manual',{draftId,version,name,args}),{statusId:'manual-status',after:()=>byId('manual-dialog').close()});
  if (result && state.project.shots.length) await previewMedia();
});
byId('voice').addEventListener('click',async()=>{
  const button=byId('voice');
  if (button.getAttribute('aria-pressed')==='true') { window.nousCutLocal?.stopDictation(); return; }
  button.setAttribute('aria-pressed','true');
  const input=byId('prompt');
  const prefix=input.value;
  try {
    if (window.nousCutLocal) {
      const result=await window.nousCutLocal.dictate();
      if (result) input.value=prefix+(prefix?' ':'')+result;
    } else {
      const Recognition=window.SpeechRecognition || window.webkitSpeechRecognition;
      if (!Recognition) throw new Error('当前浏览器不支持语音听写。');
      const result=await new Promise((resolve,reject)=>{
        const recognition=new Recognition();recognition.lang='zh-CN';
        recognition.onresult=event=>resolve(event.results[0][0].transcript);
        recognition.onerror=event=>reject(new Error('语音识别失败：'+event.error));
        recognition.onend=()=>resolve('');recognition.start();
      });
      if (result) input.value=prefix+(prefix?' ':'')+result;
    }
  } catch(error) {status(error.message,'error');}
  finally {button.setAttribute('aria-pressed','false');}
});
function saveCurrentTemplate(statusId='status') {
  return perform('正在保存模板…',()=>api('template/save',{draftId:state.draft.id,version:state.version}),{statusId,after:()=>status('已保存到我的模板。','',statusId)});
}
byId('save-template').onclick=()=>saveCurrentTemplate();
byId('export-template').onclick=()=>saveCurrentTemplate('export-status');

const exportDialog = byId('export-dialog');
const exportForm = byId('export-form');
const exportFields = exportForm.elements;
let reviewingExportSettings = false;

function chosenSettings() {
  return {resolution:Number(exportFields.resolution.value),fps:Number(exportFields.fps.value),
    bitrate:exportFields.bitrate.value,hdr:exportFields.hdr.checked,enhance:exportFields.enhance.checked};
}

function exportDetails() {
  const settings = chosenSettings();
  const {width,height} = state.project.canvas;
  const scale = settings.resolution / Math.min(width,height);
  const dimensions = [width,height].map(side => Math.max(2,Math.round(side*scale/2)*2));
  byId('export-size').textContent = dimensions.join(' × ') + ' · ' + settings.fps + ' 帧/秒 · ' + (settings.hdr ? 'HDR · HEVC' : 'MP4 · H.264');
  const exported = state.exported;
  const current = exported && Object.entries(settings).every(([key,value]) => exported.spec?.[key] === value);
  const link = byId('download');
  link.hidden = !current;
  if (current) link.href = exported.url + '?download=1';
  else link.removeAttribute('href');
  byId('export-submit').hidden = Boolean(current);
  const complete = Boolean(current) && !reviewingExportSettings;
  exportDialog.dataset.phase = complete ? 'complete' : 'settings';
  byId('export-title').textContent = complete ? '导出完成' : '导出设置';
  byId('edit-export').hidden = !complete;
  byId('save-export').hidden = complete;
}

function openExport() {
  reviewingExportSettings = false;
  const cover = byId('preview-cover').getAttribute('src');
  byId('export-cover-wrap').hidden = !cover;
  if (cover) byId('export-cover').src = cover;
  byId('export-duration').textContent = timecode(state.project.sourceDuration ?? state.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000);
  exportFields.enhance.disabled = !state.canEnhance;
  byId('enhance-hint').textContent = state.canEnhance ? '用本地 AI 增强画面细节，导出耗时会增加。' :
    window.nousCutLocal ? '此版本支持本机 SDR 导出。' : '当前服务尚未启用超清模型。';
  for (const [key,value] of Object.entries(state.exportSettings)) {
    if (exportFields[key].type === 'checkbox') exportFields[key].checked = value && !exportFields[key].disabled;
    else exportFields[key].value = value;
  }
  status('','','export-status');
  exportDetails();
  exportDialog.showModal();
}

async function handleExport(render) {
  if (busy) return;
  const settings = chosenSettings();
  const changeable = [...exportFields].filter(control => !control.disabled);
  for (const control of changeable) control.disabled = true;
  exportDialog.querySelector('.close').disabled = true;
  byId('export-progress').hidden = !render;
  if (render) {
    reviewingExportSettings = false;
    exportDialog.dataset.phase = 'running';
    byId('export-title').textContent = '导出进度';
  }
  try {
    await perform(render ? '正在生成视频，请保持页面打开…' : '正在保存设置…',
      () => render ? api('export',{settings,...overlayPayload()}) : api('export/settings',settings),
      {statusId:'export-status',after:result => {
        exportDetails();
        status(render ? '视频已生成 · ' + (result.size/1024/1024).toFixed(1) + ' MB' : '设置已保存到草稿。','','export-status');
      }});
  } finally {
    byId('export-progress').hidden = true;
    exportDetails();
    for (const control of changeable) control.disabled = false;
    exportDialog.querySelector('.close').disabled = false;
  }
}
byId('export').addEventListener('click',openExport);
if (window.nousCutLocal) {
  const preview = byId('inline-player');
  const observer = new ResizeObserver(syncInlinePreview);
  observer.observe(preview);
  observer.observe(byId('work'));
  observer.observe(byId('trial-inline-player'));
  observer.observe(byId('trial-controls'));
  const dialogs = new MutationObserver(syncInlinePreview);
  for (const dialog of document.querySelectorAll('dialog')) {
    dialogs.observe(dialog,{attributes:true,attributeFilter:['open']});
  }
  window.addEventListener('scroll',syncInlinePreview,{passive:true});
  window.addEventListener('resize',syncInlinePreview);
  window.visualViewport?.addEventListener('resize',syncInlinePreview);
  window.visualViewport?.addEventListener('scroll',syncInlinePreview);
  document.addEventListener('visibilitychange',syncInlinePreview);
  byId('download').addEventListener('click',event => {
    event.preventDefault();
    const url = state?.exported?.url;
    if (url) window.nousCutLocal.media(url,'share').catch(error => status(error.message,'error','export-status'));
  });
  exportFields.hdr.disabled = true;
}
byId('save-export').addEventListener('click',() => handleExport(false));
byId('edit-export').addEventListener('click',()=>{reviewingExportSettings=true;exportDetails();});
exportForm.addEventListener('change',() => { status('','','export-status'); exportDetails(); });
exportForm.addEventListener('submit',event => { event.preventDefault(); handleExport(true); });
exportDialog.addEventListener('cancel',event => { if (busy) event.preventDefault(); });

const draftDialog = byId('drafts-dialog');
let draftToDelete;
let managedDraft;
let draftTab = 'videos';

function confirmDraftDeletion(draft) {
  draftToDelete = draft;
  byId('delete-label').textContent = draft.name;
  byId('delete-title').textContent = draft.deletedAt ? '永久删除草稿？' : '删除草稿？';
  byId('delete-detail').textContent = draft.deletedAt ? '删除后无法恢复。' : '草稿会移入最近删除，可在草稿箱恢复。';
  byId('delete-draft').textContent = draft.deletedAt ? '永久删除' : '删除草稿';
  status('','','delete-status');
  byId('delete-dialog').showModal();
}

function openDraftManagement(draft) {
  if (draft.deletedAt) { confirmDraftDeletion(draft); return; }
  managedDraft = draft;
  const cover = byId('draft-manage-cover');
  cover.hidden = !draft.cover;
  if (draft.cover) cover.src = draft.cover;
  byId('draft-manage-duration').textContent = timecode(draft.duration ?? 0);
  byId('draft-manage-name').value = draft.name;
  status('','','draft-manage-status');
  byId('draft-manage-dialog').showModal();
}

byId('draft-manage-form').addEventListener('submit',event=>{
  event.preventDefault();
  const name=byId('draft-manage-name').value;
  perform('正在保存名称…',()=>api('draft/name',{id:managedDraft.id,name}),{statusId:'draft-manage-status',after:()=>{
    managedDraft={...managedDraft,name:name.trim()};
    status('已保存名称。','','draft-manage-status');
    refreshDrafts();
  }});
});
byId('draft-manage-edit').onclick=()=>{
  perform('正在打开草稿…',()=>api('draft/open',{id:managedDraft.id}),{statusId:'draft-manage-status',after:()=>{
    byId('draft-manage-dialog').close();
    draftDialog.close();
    showReferenceTasks(false);
  }});
};
byId('draft-manage-delete').onclick=()=>confirmDraftDeletion(managedDraft);

function restoreConversation() {
  drawHistory();
  byId('prompt').value = '';
  byId('connect-model').hidden = true;
  byId('shots').scrollLeft = 0;
  pendingReference = null;
}

function makeDraft(draft) {
  const row = document.createElement('article');
  row.className = 'draft-card';
  const cover = document.createElement('span');
  cover.className = 'draft-cover';
  if (draft.cover) {
    const image = document.createElement('img');
    image.src = draft.cover;
    image.alt = '';
    cover.append(image);
  } else cover.textContent = '未预览';
  const duration = document.createElement('small');
  duration.textContent = timecode(draft.duration ?? 0);
  cover.append(duration);
  const title = document.createElement('strong');
  title.textContent = draft.name;
  const description = document.createElement('span');
  description.className = 'hint';
  description.textContent = draft.deletedAt ? '已删除' : draft.exported ? '已导出' : '编辑中';
  const open = document.createElement('button');
  open.type = 'button';
  open.className = 'draft-open';
  open.append(cover,title,description);
  open.addEventListener('click',() => {
    if (draft.deletedAt) {
      perform('正在恢复草稿…',()=>api('draft/restore',{id:draft.id}),{statusId:'drafts-status',after:refreshDrafts});
      return;
    }
    setDraftControls(true);
    perform('正在打开草稿…',() => api('draft/open',{id:draft.id}),{statusId:'drafts-status',after:() => {
      draftDialog.close();
      showReferenceTasks(false);
    }}).finally(() => setDraftControls(false));
  });
  const remove = document.createElement('button');
  remove.type = 'button';
  remove.className = 'text-button draft-delete';
  remove.textContent = '···';
  remove.setAttribute('aria-label','管理草稿 ' + draft.name);
  remove.addEventListener('click',() => openDraftManagement(draft));
  row.append(open,remove);
  return row;
}

function setDraftControls(disabled) {
  for (const button of draftDialog.querySelectorAll('button')) button.disabled = disabled;
}

async function refreshDrafts() {
  setDraftControls(true);
  byId('drafts-empty').hidden = true;
  status('正在读取草稿…','','drafts-status');
  try {
    const {drafts} = await api('drafts');
    const videos = drafts.filter(draft=>!draft.deletedAt);
    const trash = drafts.filter(draft=>draft.deletedAt);
    const visible = draftTab === 'trash' ? trash : videos;
    byId('draft-videos').textContent = '视频 '+videos.length;
    byId('draft-trash').textContent = '最近删除 '+trash.length;
    byId('draft-videos').setAttribute('aria-pressed',String(draftTab==='videos'));
    byId('draft-trash').setAttribute('aria-pressed',String(draftTab==='trash'));
    byId('draft-list').replaceChildren(...visible.map(makeDraft));
    byId('drafts-empty').querySelector('strong').textContent = draftTab==='trash' ? '最近删除为空' : '还没有草稿';
    byId('drafts-empty').querySelector('p').hidden=draftTab==='trash';
    byId('drafts-empty').hidden = visible.length > 0;
    status('','','drafts-status');
  } catch (error) {
    status(error.message,'error','drafts-status');
  } finally { setDraftControls(false); }
}

function openDraftBox() {
  if (window.nousCutLocal) byId('drafts-storage').textContent = '草稿自动保存在此设备。';
  if (!draftDialog.open) { draftTab='videos'; draftDialog.showModal(); }
  refreshDrafts();
}
byId('drafts').addEventListener('click',openDraftBox);
byId('draft-videos').onclick=()=>{draftTab='videos';refreshDrafts();};
byId('draft-trash').onclick=()=>{draftTab='trash';refreshDrafts();};
byId('draft-jobs').onclick=()=>{draftDialog.close();showReferenceTasks(true);};
byId('draft-templates').onclick=()=>{draftDialog.close();chooseTemplate();};
byId('draft-model').onclick=()=>{draftDialog.close();openModelSettings();};
byId('template-import').onclick=()=>{byId('template-dialog').close();requestReference();};
byId('leave').addEventListener('click',() => {
  perform('正在返回草稿箱…',() => api('draft/leave',{}),{after:() => {
    openDraftBox();
  }});
});
function navigateBack() {
  if (busy) return;
  if (document.activeElement?.matches('input,textarea')) document.activeElement.blur();
  const dialogs = [...document.querySelectorAll('dialog[open]')];
  if (dialogs.length) { dialogs.at(-1).close(); return; }
  if (document.body.classList.contains('history-open')) {
    document.body.classList.remove('history-open'); syncInlinePreview(); return;
  }
  if (state?.draft && !viewingReferences) byId('leave').click();
  else if (viewingReferences) showReferenceTasks(false);
}
window.nousCutBack = navigateBack;
if (!window.nousCutLocal) {
  let edgeStart;
  document.addEventListener('touchstart',event=>{
    const touch=event.touches[0];
    edgeStart = event.touches.length===1 && touch.clientX<=24 ? {x:touch.clientX,y:touch.clientY} : null;
  },{passive:true});
  document.addEventListener('touchend',event=>{
    if (!edgeStart) return;
    const touch=event.changedTouches[0];
    if (touch.clientX-edgeStart.x>70 && Math.abs(touch.clientY-edgeStart.y)<50) navigateBack();
    edgeStart=null;
  },{passive:true});
  document.addEventListener('touchcancel',()=>{edgeStart=null;},{passive:true});
}
function fitEditorViewport() {
  const viewport=window.visualViewport;
  const keyboard=viewport && innerHeight-viewport.height>100 && Math.abs(viewport.scale-1)<.01;
  document.documentElement.style.setProperty('--editor-height', (keyboard ? viewport.height : innerHeight)+'px');
  document.body.classList.toggle('keyboard-open',Boolean(keyboard));
  syncInlinePreview();
}
window.addEventListener('resize',fitEditorViewport);
window.visualViewport?.addEventListener('resize',fitEditorViewport);
fitEditorViewport();
byId('new-draft').addEventListener('click',() => {
  if (!state.draft) { draftDialog.close(); showReferenceTasks(false); byId('prompt').focus(); return; }
  perform('正在新建作品…',() => api('draft/leave',{}),{statusId:'drafts-status',after:() => {
    draftDialog.close();
    showReferenceTasks(false);
    byId('prompt').focus();
  }});
});
byId('delete-draft').addEventListener('click',() => {
  perform('正在删除草稿…',() => api(draftToDelete.deletedAt?'draft/purge':'draft/delete',{id:draftToDelete.id}),{statusId:'delete-status',after:() => {
    byId('delete-dialog').close();
    if (byId('draft-manage-dialog').open) byId('draft-manage-dialog').close();
    refreshDrafts();
  }});
});
const renameForm = byId('rename-form');
byId('rename').addEventListener('click',() => {
  renameForm.elements.name.value = state.draft.name;
  status('','','rename-status');
  byId('rename-dialog').showModal();
  renameForm.elements.name.select();
});
renameForm.addEventListener('submit',event => {
  event.preventDefault();
  perform('正在保存名称…',() => api('draft/name',{name:renameForm.elements.name.value}),
    {statusId:'rename-status',after:() => byId('rename-dialog').close()});
});

setupHelp({state:() => state,selectedShotId:() => selectedShot,openExport,usePrompt:text => {
  const prompt = byId('prompt');
  if (prompt.value.trim() && !window.confirm('用示例替换输入框中还没发送的文字？')) return false;
  prompt.value = text;
  requestAnimationFrame(() => {
    if (text.startsWith('【')) prompt.setSelectionRange(0,text.length);
    else prompt.setSelectionRange(text.length,text.length);
  });
  return true;
}});

async function syncState() {
  if (syncing || busy || document.hidden) return;
  syncing = true;
  const before = state;
  try {
    const next = await api('state');
    if (!window.nousCutLocal) { try { webEditJobs = (await api('edit-jobs')).editJobs; drawReferenceTasks(); } catch {} }
    if (busy || before !== state || JSON.stringify(before) === JSON.stringify(next)) return;
    updateState(next);
    draw();
  } catch (error) {
    if (!state) status(window.nousCutLocal ? '无法打开本机草稿。' + (error?.message ?? '') :
      '无法连接本地服务，请检查 Mac 上的剪辑服务。','error');
  } finally {
    syncing = false;
  }
}
document.addEventListener('visibilitychange',syncState);
window.addEventListener('focus',syncState);
window.addEventListener('pageshow',syncState);
setInterval(syncState,2000);
syncState();
