import { blankProject, checkShotScope, editShotMedia, replaceTemplateText, applyTools, applyReplacements, modelProject } from '../../ai/project.mjs';
import { ask, configuration, listModels, testEditModel } from '../../ai/model.mjs';

import { nativeHelp } from '../../ai/help.js';
import { resolveBeatMarkers } from '../../ai/beats.mjs';
import { proposeEdit, makeTrial, trialSummary, trialDecision, updateJob, nextJob, jobList, outstanding, taskLabels, same } from '../../ai/edit-session.mjs';
import { openConcatSession, manualConcat, mediaConcat, previewConcatCutout } from '../../ai/concat-project.mjs';
import { converseConcat, preflightPhotoCutout, toolCatalogue } from '../../ai/concat-edit.mjs';
import { editLocale, editMessage } from '../../ai/edit-language.mjs';
import { validateSchema, requestForTool, projectFromConcat, activeTimeline } from '../../ai/concat-api.mjs';
import { exportSubtitles } from '../../ai/concat-subtitles.mjs';

const handler = globalThis.nousCutNative ?? window.webkit.messageHandlers.nousCut;
const native = ({operation, ...data}) => handler.postMessage({operation,...data});
const defaults = {type:'video',gifQuality:'hd',resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false};
const uuid = () => [...crypto.getRandomValues(new Uint8Array(16))].map(byte => byte.toString(16).padStart(2,'0')).join('');
const fresh = (name = '新作品') => ({
  id:uuid(),name,updatedAt:new Date().toISOString(),project:blankProject(),
  assets:[],history:[],jobs:[],undo:[],undoImportBaseline:1,version:0,exportSettings:{...defaults}
});
const ordered = (items, id) => items.find(item => item.id === id);
const mapAssets = draft => new Map(draft.assets.map(asset => [asset.id,asset]));
let library;
let config;
let templates;
let tail = Promise.resolve();
const workers = new Set();
const cancellations = new Map();
const trialRenders = new Map();
const referenceCancellations = new Map();
const cutoutPreviews = new Map();
let concatCatalogue;
let referenceTail = Promise.resolve();
let referenceProgress;

async function cancellableNative(payload, signal) {
  const requestId=payload.requestId ?? uuid();
  if (signal?.aborted) throw new Error('剪辑已打断。');
  const abort=()=>native({operation:'cancelRequest',requestId}).catch(()=>{});
  signal?.addEventListener('abort',abort,{once:true});
  try { return await native({...payload,requestId}); }
  finally { signal?.removeEventListener('abort',abort); }
}

window.nousCutProviderFetch = async (url, options, timeout) => {
  const {status,body} = await cancellableNative({operation:'provider',url,method:options.method ?? 'GET',
    headers:options.headers ?? {},body:options.body ?? '',timeout},options.signal);
  return {ok:status >= 200 && status < 300,status,json:async () => JSON.parse(body)};
};

function exclusive(work) {
  const result = tail.then(work);
  tail = result.catch(() => {});
  return result;
}

async function initialize() {
  if (library) return;
  const data = await native({operation:'load'});
  globalThis.nousCutCapabilities = data.capabilities ?? {};
  const saved = data.library;
  const next = saved?.format === 1 ? saved : {format:1,active:null,drafts:[]};
  next.referenceTemplates ??= [];
  next.referenceJobs ??= [];
  next.fileCleanup ??= [];
  const interrupted = next.referenceJobs.filter(job => ['queued','running'].includes(job.status));
  for (const job of interrupted) {
    job.status = 'failed';
    job.error = '上次解析已中断，请重新导入参考视频。';
  }
  let migratedUndo = false;
  for (const draft of next.drafts) {
    if (draft.undoImportBaseline !== 1) {
      draft.undo = [];
      draft.undoImportBaseline = 1;
      migratedUndo = true;
    }
    draft.jobs = draft.jobs.filter(job => job.status !== 'preview' || draft.trial?.jobId === job.id);
    if (draft.trial && !draft.trial.needsRender && draft.jobs.some(job => job.id === draft.trial.jobId && job.status === 'preview')) {
      draft.trial = null;
      for (const job of draft.jobs) if (job.status === 'preview') job.status = 'queued';
    }
    const trialJob = draft.jobs.find(job => job.id === draft.trial?.jobId);
    if (draft.trial?.needsRender && ['ready','preview'].includes(trialJob?.status)) {
      trialJob.status = 'ready';
      draft.trial.error = '正在重新生成试剪预览…';
      draft.trial.rendering = true;
    }
    for (const job of draft.jobs) {
      if (job.status === 'running') {
        job.status = 'queued';
        job.steps=job.steps?.map(step=>step.status==='running'?{...step,status:'paused'}:step);
      }
    }
    draft.undo ??= [];
  }
  config = data.config;
  templates = [];
  library = next;
  await cleanDeletedFiles();
  if (interrupted.length || migratedUndo) {
    try { await save(); }
    catch (error) { library = undefined; throw error; }
    for (const {id} of interrupted) await native({operation:'deleteFiles',draftId:id}).catch(() => {});
  }
  for (const draft of next.drafts) {
    if (draft.trial?.needsRender) restoreTrialPreview(draft.id);
    wake(draft.id);
  }
}

function active() {
  const draft = ordered(library.drafts,library.active);
  return draft?.deletedAt ? undefined : draft;
}

async function save(draft) {
  if (draft) draft.updatedAt = new Date().toISOString();
  await native({operation:'save',library});
}

async function cleanDeletedFiles() {
  const pending = [...library.fileCleanup];
  for (const id of pending) {
    try {
      await native({operation:'deleteFiles',draftId:id});
      library.fileCleanup = library.fileCleanup.filter(value => value !== id);
    } catch { /* The persisted queue retries after the next launch or purge. */ }
  }
  if (pending.length !== library.fileCleanup.length) {
    try { await save(); }
    catch { library.fileCleanup = pending; }
  }
}

function createDraft(name) {
  const draft = fresh(name);
  library.drafts.push(draft);
  library.active = draft.id;
  return draft;
}

function commit(draft, project) {
  draft.undo = [...draft.undo.slice(-19),draft.project];
  draft.redo = [];
  draft.project = project;
  for (const asset of project.concat?.generatedAssets??[]) {
    if (!draft.assets.some(item=>item.id===asset.id)) draft.assets=[...draft.assets,asset];
  }
  draft.replacement = null;
  draft.version++;
  draft.rendered = null;
  draft.exported = null;
}

const usesConcat = project => Boolean(globalThis.nousCutCapabilities?.concat) && !project.template && !project.reference;
const hasContent = project => Boolean(project.shots.length || project.concat && project.sourceDuration > 0);

async function concatInfo() {
  const info=globalThis.nousCutCapabilities?.concat;
  if (!info?.schema) throw new Error('此安装包未包含完整 Concat 引擎。');
  concatCatalogue ??= toolCatalogue(info.schema);
  return {...info,tools:concatCatalogue};
}

async function withConcat(draftId,project,assets,signal,work,onProgress) {
  const session=await openConcatSession(native,draftId,project,assets,signal,onProgress);
  try { return await work(session); }
  finally { await session.close(); }
}

async function commitSaved(draft,project) {
  const previous={...draft};
  commit(draft,project);
  try { await save(draft); }
  catch (error) { Object.assign(draft,previous); throw error; }
  wake(draft.id);
}

function snapshot() {
  const draft = active();
  const visibleJobs = item => jobList(item?.jobs ?? []).map(job => {
    const render = trialRenders.get(job.id);
    const renderingTrial = job.status === 'preview' || job.status === 'ready' && item.trial?.rendering && item.trial.jobId === job.id;
    const engineProgress = renderingTrial
      ? (render?.draftId === item.id ? render.label : undefined)
      : job.status === 'running' ? job.engineProgress : undefined;
    return {...job,engineProgress};
  });
  const settings = config && {
    endpoint:config.url.replace(/\/chat\/completions$/,''),edit:config.edit,
    vision:config.vision,keySaved:Boolean(config.key)
  };
  return {
    draft:draft ? {id:draft.id,name:draft.name,updatedAt:draft.updatedAt} : null,
    project:draft?.project ?? blankProject(),assets:draft?.assets ?? [],version:draft?.version ?? 0,
    history:draft?.history ?? [],jobs:visibleJobs(draft),trial:trialSummary(draft?.trial),undo:Boolean(draft?.undo.length),redo:Boolean(draft?.redo?.length),
    replacement:draft?.replacement ?? null,exported:draft?.exported ?? null,
    rendered:draft?.rendered?.url ?? (draft?.version === 0 ? referenceTemplate(draft)?.source : null) ?? null,
    exportSettings:draft?.exportSettings ?? defaults,canEnhance:Boolean(globalThis.nousCutCapabilities?.concat),config:settings,
    editJobs:library.drafts.filter(item=>!item.deletedAt).flatMap(item => visibleJobs(item).map(job => ({id:job.id,draftId:item.id,name:item.name,
      status:job.status,progress:job.error ?? job.engineProgress ?? (taskLabels[job.status] && editMessage(job.locale,job.status)),cover:item.project.shots[0]?.cover ??
        item.assets.find(asset => asset.id === item.project.shots[0]?.asset)?.cover,kind:'edit'}))),
    referenceJobs:library.referenceJobs.map(job => job.status === 'running' && job.id === referenceProgress?.id
      ? {...job,progress:referenceProgress.status} : job)
  };
}

function addHistory(draft, role, content) {
  if (content) draft.history = [...draft.history,{role,content}];
}

function requireText(value, limit) {
  const text = typeof value === 'string' ? value.trim() : '';
  if (!text || [...text].length > limit) throw new Error('请输入 1 至 ' + limit + ' 字。');
  return text;
}

async function upload(file, draftId, reference = false, signal) {
  if (file.size > 160 * 1024 * 1024) throw new Error('单个文件最多 160 MB。');
  const fileId = uuid();
  await native({operation:'beginUpload',draftId,fileId,name:file.name});
  try {
    for (let offset = 0; offset < file.size; offset += 512 * 1024) {
      if (signal?.aborted) throw new Error('解析已取消。');
      const block = await file.slice(offset,offset+512*1024).arrayBuffer();
      const bytes = new Uint8Array(block);
      let raw = '';
      for (let cursor = 0; cursor < bytes.length; cursor += 8192) {
        raw += String.fromCharCode(...bytes.subarray(cursor,cursor+8192));
      }
      await native({operation:'appendUpload',fileId,bytes:btoa(raw)});
    }
    if (signal?.aborted) throw new Error('解析已取消。');
    return await cancellableNative({operation:reference ? 'finishReference' : 'finishUpload',fileId},signal);
  } catch (error) {
    await native({operation:'cancelUpload',fileId}).catch(() => {});
    throw error;
  }
}

async function readBeatAudio(draftId,asset,offset,duration) {
  const encoded=await native({operation:'beatAudio',draftId,file:asset.file,offset,duration});
  const bytes=Uint8Array.from(atob(encoded),character=>character.charCodeAt(0));
  return new Int16Array(bytes.buffer);
}

async function render(draft, options, signal, trialJobId) {
  const reference = referenceTemplate(draft);
  if (!hasContent(draft.project) || (!draft.project.concat && !reference && draft.project.shots.some(shot => !shot.asset))) {
    throw new Error('请先填好每个镜头。');
  }
  const renderSettings = options.type === 'gif' ? {...options,resolution:{sd:480,hd:720,uhd:1080}[options.gifQuality],fps:24,hdr:false} : options;
  const trialRender = trialJobId ? {draftId:draft.id,requestId:uuid(),label:'正在合成试剪'} : null;
  if (trialRender) trialRenders.set(trialJobId,trialRender);
  let result;
  try {
    result = await cancellableNative({operation:'render',draftId:draft.id,project:draft.project,
      assets:draft.assets,settings:renderSettings,referenceSource:reference?.source ?? null,referenceTitles:reference?.titles ?? [],
      ...(trialRender ? {requestId:trialRender.requestId,reportTrialProgress:true} : {})},signal);
  } finally {
    if (trialRender && trialRenders.get(trialJobId) === trialRender) trialRenders.delete(trialJobId);
  }
  if (trialRender) return {...result,spec:options,version:draft.version};
  if (usesConcat(draft.project) && options.type === 'video' && result.url &&
      (await concatInfo()).tools.some(tool=>tool.method==='media.quality')) {
    try {
      const prefix='nouscut-file://'+draft.id+'/';
      const filename=result.url.startsWith(prefix) ? result.url.slice(prefix.length) : '';
      if (!/^[a-zA-Z0-9._-]+$/.test(filename)) throw new Error('无法定位生成的视频。');
      const quality=await withConcat(draft.id,draft.project,mapAssets(draft),signal,async api=>{
        const root=api.storageRoot;
        if (!root || typeof root!=='string') throw new Error('无法定位生成的视频。');
        const timeline=api.view.timelines?.find(item=>item.id===api.view.activeTimelineId) ?? api.view.timelines?.[0];
        const audible=(timeline?.clips??[]).some(clip=>{
          const track=timeline.tracks?.find(item=>item.id===clip.trackId);
          if (clip.muted || track?.muted || clip.volume===0) return false;
          if (draft.project.originalAudioMuted && (clip.kind==='video' || clip.soundOf)) return false;
          const media=api.view.media?.find(item=>item.id===clip.mediaId);
          const asset=draft.assets.find(item=>media?.path?.endsWith('/'+item.file));
          return clip.kind==='audio' || (clip.kind==='video' && (asset?.hasAudio===true || asset?.audio===true || media?.hasAudio===true));
        });
        const {width,height}=draft.project.canvas;
        const scale=renderSettings.resolution/Math.min(width,height);
        const started=await api.call({method:'media.quality',file:root.replace(/\/$/,'')+'/'+draft.id+'/'+filename,
          expectedWidth:Math.round(width*scale/2)*2,expectedHeight:Math.round(height*scale/2)*2,
          ...(audible ? {expectAudio:true} : {})});
        return api.wait(started,'media.quality');
      });
      result.qualityWarnings=(quality.warnings ?? []).map(warning=>({...warning,message:{
        dark_frame:'抽样画面较暗，请检查是否存在意外黑场。',audio_missing:'成片没有音轨，请检查原声和配乐。',
        dimensions_mismatch:'成片尺寸与预期不一致。'}[warning.code] ?? '成片检查发现一项需要留意的情况。'}));
      result.qualityStatus='checked';
    } catch (error) {
      if (signal?.aborted) throw error;
      result.qualityWarnings=[{code:'quality_check_failed',message:'成片检查未完成：'+error.message}];
      result.qualityStatus='failed';
    }
  }
  return {...result,spec:options,version:draft.version};
}

function restoreTrialPreview(id) {
  setTimeout(async () => {
    const task = await exclusive(() => {
      const draft = ordered(library.drafts,id);
      const trial = draft?.trial;
      const job = draft?.jobs.find(item => item.id === trial?.jobId);
      if (draft?.deletedAt || !trial?.needsRender || job?.status !== 'ready') return null;
      const controller = new AbortController();
      cancellations.set(job.id,controller);
      return {id,version:draft.version,assets:structuredClone(draft.assets),trial:structuredClone(trial),controller};
    });
    if (!task) return;
    const current = () => {
      const draft = ordered(library.drafts,id);
      const trial = draft?.trial;
      const job = draft?.jobs.find(item => item.id === trial?.jobId);
      return !draft?.deletedAt && trial?.id === task.trial.id && trial.needsRender && job?.status === 'ready' ? {draft,trial} : null;
    };
    try {
      const settings = {...defaults,resolution:480};
      const input = {id,version:task.version,assets:task.assets,project:task.trial.project};
      const rendered = hasContent(task.trial.project) ? await render(input,settings,task.controller.signal,task.trial.jobId) : null;
      if (task.controller.signal.aborted) return;
      await exclusive(async () => {
        const live = current();
        if (!live) return;
        const previous = structuredClone(live.trial);
        live.trial.rendered = rendered;
        delete live.trial.needsRender;
        delete live.trial.rendering;
        delete live.trial.error;
        try { await save(live.draft); }
        catch (error) { live.draft.trial = previous; throw error; }
      });
    } catch (error) {
      await exclusive(async () => {
        const live = current();
        if (!live) return;
        live.trial.rendering = false;
        live.trial.error = '试剪预览重新生成失败，请重新打开应用重试或放弃试剪。';
        await save(live.draft);
      }).catch(() => {});
    } finally {
      if (cancellations.get(task.trial.jobId) === task.controller) cancellations.delete(task.trial.jobId);
    }
  },0);
}

function checkedSettings(data) {
  const {resolution,fps,bitrate,hdr,enhance} = data ?? {};
  const type = data?.type ?? 'video', gifQuality = data?.gifQuality ?? 'hd';
  if (!['video','gif','live'].includes(type) || !['sd','hd','uhd'].includes(gifQuality)) throw new Error('请检查导出格式。');
  if (![480,720,1080,1440,2160].includes(resolution) || ![24,25,30,50,60,120].includes(fps) ||
      !['lower','recommended','higher','low','high'].includes(bitrate)) throw new Error('请检查导出设置。');
  const project = active()?.project ?? {};
  const document = project.concat?.document;
  const color = document?.sequences?.[document?.view?.showing]?.frame?.color;
  if (hdr && (!usesConcat(project) || !['hlg','pq'].includes(color) || type === 'gif')) throw new Error('当前时间线为 SDR，无法导出 HDR。');
  if (enhance) throw new Error('请先使用画质提升工具处理素材，再导出作品。');
  return {type,gifQuality,resolution,fps,bitrate,hdr:Boolean(hdr),enhance:false};
}

function wake(id) {
  if (workers.has(id) || !config?.edit) return;
  workers.add(id);
  setTimeout(async () => {
    try {
      while (true) {
        const task = await exclusive(async () => {
          const draft = ordered(library.drafts,id);
          const job = nextJob(draft);
          if (!job || !config?.edit) return null;
          job.status = 'running';
          delete job.engineProgress;
          await save(draft);
          return {job:structuredClone(job),version:draft.version,project:structuredClone(draft.project),
            assets:structuredClone(draft.assets),history:structuredClone(draft.history),config:{...config},
            rendered:draft.rendered,drafts:library.drafts.filter(item=>!item.deletedAt).map(({id,name})=>({id,name}))};
        });
        if (!task) return;
        const controller=new AbortController();
        cancellations.set(task.job.id,controller);
        const currentJob = () => {
          const draft = ordered(library.drafts,id);
          const job = draft && ordered(draft.jobs,task.job.id);
          return !draft?.deletedAt && job?.revision === task.job.revision && ['running','preview'].includes(job.status) ? {draft,job} : null;
        };
        const stagedHighlights=[];
        try {
          if (!currentJob()) continue;
          const base = task.job.revisionBase?.base ?? task.project;
          const source = task.job.revisionBase?.project ?? task.project;
          const assets=new Map(task.assets.map(asset=>[asset.id,asset]));
          const onProgress=progress => {
            const current=currentJob();
            if (!current) return;
            if (progress.type==='plan') {
              current.job.steps=progress.steps;
              void exclusive(async()=>{ const live=currentJob(); if (live) await save(live.draft); }).catch(()=>{});
              return;
            }
            const method=progress.method ?? '';
            const label=method==='media.cutout' || method==='setClipCutout' ? '正在抠出主体' :
              method==='media.erase' ? '正在修复背景' : method.startsWith('captions.') || method==='placeCaptions' ? '正在识别口播与字幕' :
              method==='concat_remove_speech_pauses' ? '正在定位口播停顿' :
              method==='concat_align_shots_to_beats' ? '正在对齐音乐节拍' :
              method==='concat_duck_background_music' ? '正在调整人声与配乐' :
              method==='concat_follow_subject_vertical' ? '正在分析人物构图' :
              ['setClipTransform','frameClip','updateClip','setTimelineVideo'].includes(method) ? '正在调整画面' :
              ['project.prepare','preview.frame','export.run'].includes(method) ? '正在生成试剪' : '正在剪辑';
            const stages = {queued:'排队等待处理素材',refining:'正在细化抠像边缘',writing:'正在写入处理后的素材'};
            const stageLabel = Object.hasOwn(stages,progress.stage) ? stages[progress.stage] : label;
            current.job.engineProgress=stageLabel;
          };
          const executor=usesConcat(source) ? async () => {
            const immediate=preflightPhotoCutout(task.config,source,assets,task.job,controller.signal);
            if (immediate) return immediate;
            const info=await concatInfo();
            return withConcat(id,source,assets,controller.signal,
              api=>converseConcat(task.config,source,assets,{...task.job,drafts:task.drafts,contextValid:Number.isInteger(task.job.contextVersion) && task.job.contextVersion===task.version && Number.isFinite(task.job.playhead)},task.history,controller.signal,api,info.schema,onProgress,info.catalogue),onProgress);
          } : undefined;
          const outcome = await proposeEdit(task.config,source,assets,task.job,task.history,controller.signal,executor);
          if (outcome.project && !outcome.project.concat) await resolveBeatMarkers(outcome.project,assets,(asset,offset,duration)=>readBeatAudio(id,asset,offset,duration));
          if (outcome.lifecycle?.action==='highlights') {
            onProgress({method:'captions.place',stage:'executing'});
            for (const item of outcome.lifecycle.items) {
              if (controller.signal.aborted) throw new Error('剪辑已打断。');
              const created=fresh(requireText(item.name,60));
              stagedHighlights.push(created);
              const [imported]=await native({operation:'concat.assets',draftId:created.id,media:[item.media]});
              if (!imported?.id) throw new Error('无法导入精华片段的原始素材。');
              const {path,mediaId,...asset}=imported;
              created.assets=[asset];
              const {width,height}=item.canvas??{};
              if (width>0 && height>0) created.project.canvas={width,height};
              created.project.shots=[{id:uuid(),asset:asset.id,duration:Math.round((item.end-item.start)*1000),
                offset:Math.round(item.sourceStart*1000),caption:''}];
              created.project=await withConcat(created.id,created.project,mapAssets(created),controller.signal,async api=>{
                const clip=activeTimeline(api.view)?.clips.find(clip=>clip.kind==='video');
                if (!clip) throw new Error('未能创建精华片段。');
                const segments=item.captions.map(segment=>({...segment,end:Math.min(segment.end,clip.duration)}))
                  .filter(segment=>segment.end>segment.start);
                if (segments.length) await api.call({method:'captions.place',clipId:clip.id,segments,size:'small'});
                return api.project(created.project);
              });
            }
          }
          const trial = await exclusive(async () => {
            const current = currentJob();
            if (!current) return null;
            const {draft,job} = current;
            job.steps=job.steps?.map(step=>step.status==='running'?{...step,status:'paused'}:step);
            if (outcome.lifecycle) {
              if ((outcome.lifecycle.action!=='highlights' && library.active!==id) || draft.version!==task.version || draft.trial) throw new Error('草稿状态已改变，请重新执行。');
              const previous=structuredClone(library);
              const createdIds=[];
              try {
                const action=outcome.lifecycle;
                if (action.action==='open') {
                  const destination=ordered(library.drafts,action.draftId);
                  if (!destination || destination.deletedAt) throw new Error('草稿已移除，请重新选择。');
                  library.active=destination.id;
                  addHistory(draft,'assistant','已打开「'+destination.name+'」。');
                } else if (action.action==='close') {
                  library.active=null;
                  addHistory(draft,'assistant','草稿已保存，已返回首页。');
                } else if (action.action==='create' || action.action==='instantiate') {
                  const created=createDraft(requireText(action.name,60));
                  createdIds.push(created.id);
                  const media=(action.project.concat.view.media??[]).filter(item=>['image','video','audio'].includes(item.kind));
                  const imported=media.length ? await native({operation:'concat.assets',draftId:created.id,media}) : [];
                  const replacements=new Map(imported.map(asset=>[media.find(item=>item.id===asset.mediaId)?.path,asset.path]));
                  const fonts=Object.values(action.project.concat.document.fonts??{}).map(font=>font?.path).filter(path=>typeof path==='string' && path);
                  const fontCopies=fonts.length ? await native({operation:'concat.fonts',draftId:created.id,paths:[...new Set(fonts)]}) : [];
                  for (const font of fontCopies) replacements.set(font.source,font.path);
                  const replacePaths=value=>typeof value==='string' ? replacements.get(value)??value : Array.isArray(value) ? value.map(replacePaths) :
                    value && typeof value==='object' ? Object.fromEntries(Object.entries(value).map(([key,item])=>[key,replacePaths(item)])) : value;
                  const view=replacePaths(action.project.concat.view);
                  const document=replacePaths(action.project.concat.document);
                  const mediaPaths=imported.map(asset=>({id:asset.id,path:asset.path}));
                  created.assets=imported.map(({path,mediaId,...asset})=>asset);
                  created.project=projectFromConcat(action.project,{view:{project:view,document},mediaPaths,storageRoot:action.project.concat.storageRoot});
                  created.project.concat.generatedAssets=[];
                  addHistory(draft,'assistant','已创建草稿「'+created.name+'」。');
                } else if (action.action==='highlights') {
                  library.drafts.push(...stagedHighlights);
                  const names=stagedHighlights.map(item=>'「'+item.name+'」');
                  addHistory(draft,'assistant','已保存 '+names.length+' 条精华，可在草稿箱打开：'+names.join('、')+'。');
                } else throw new Error('未知的草稿操作。');
                job.status='done';
                await save(draft);
                stagedHighlights.length=0;
              } catch (error) {
                library=previous;
                await Promise.allSettled(createdIds.map(draftId=>native({operation:'deleteFiles',draftId})));
                throw error;
              }
              return null;
            }
            if (outcome.question) {
              job.status = 'question';
              job.question = outcome.question;
              addHistory(draft,'assistant',[outcome.question.title,...(outcome.question.options ?? []).map(option => option.label)].filter(Boolean).join('\n'));
              if (outcome.attachments?.length) draft.history[draft.history.length-1].attachments=outcome.attachments;
              if (outcome.partialProject) {
                job.revisionBase={base,project:outcome.partialProject,version:task.job.revisionBase?.version ?? task.version};
                job.completedOperations=outcome.partialOperations??[];
                job.completedCommands=outcome.partialCommands??[];
                job.visualSelection=null;
                for (const asset of outcome.partialProject.concat?.generatedAssets??[]) {
                  if (!draft.assets.some(item=>item.id===asset.id)) draft.assets.push(asset);
                }
              }
              await save(draft);
              return null;
            }
            if (same(source,outcome.project) && !task.job.revisionBase) {
              if ((outcome.attachment || outcome.attachments?.length) && draft.version!==task.version) throw new Error('草稿已更新，请重新导出文件。');
              job.status = 'done';
              addHistory(draft,'assistant',outcome.answer);
              if (outcome.attachment) draft.history[draft.history.length-1].attachment=outcome.attachment;
              if (outcome.attachments?.length) draft.history[draft.history.length-1].attachments=outcome.attachments;
              await save(draft);
              return null;
            }
            const trial = makeTrial(base,outcome.project,[...(task.job.completedOperations??[]),...outcome.operations],job.id,task.job.revisionBase?.version ?? task.version);
            draft.trial = trial;
            job.status = 'preview';
            await save(draft);
            return structuredClone(trial);
          });
          if (!trial) continue;
          const input = {id,assets:task.assets,project:trial.project,version:task.version};
          const settings = {...defaults,resolution:480};
          const result = hasContent(trial.project) ? await render(input,settings,controller.signal,task.job.id) : null;
          const original = task.rendered?.version === task.version && same(trial.base,task.project) ? task.rendered : null;
          await exclusive(async () => {
            const current = currentJob();
            if (!current || current.draft.trial?.id !== trial.id) return;
            current.draft.trial.rendered = result;
            current.draft.trial.original = original;
            current.job.status = 'ready';
            current.job.steps=current.job.steps?.map(step=>step.status==='running'?{...step,status:'paused'}:step);
            current.job.revisionBase = null;
            const message = editMessage(current.job.locale,outcome.warning ? 'trialPartial' : 'trialReady');
            addHistory(current.draft,'assistant',outcome.warning ? message+'\n'+outcome.warning : message);
            await save(current.draft);
          });
        } catch (error) {
          await exclusive(async () => {
            const current = currentJob();
            if (!current) return;
            current.job.status = 'failed';
            current.job.steps=current.job.steps?.map(step=>step.status==='running'?{...step,status:'failed'}:step);
            current.job.error = error.message;
            addHistory(current.draft,'assistant',editMessage(current.job.locale,'failed'));
            current.draft.trial = null;
            await save(current.draft);
          });
        } finally {
          await Promise.allSettled(stagedHighlights.map(({id:draftId})=>native({operation:'deleteFiles',draftId})));
          cancellations.delete(task.job.id);
        }
      }
    } catch (error) {
      console.error('无法保存剪辑任务',error.message);
    } finally {
      workers.delete(id);
      if (nextJob(ordered(library.drafts,id))?.status === 'queued') wake(id);
    }
  },0);
}

function referenceTemplate(draft) {
  return draft.project.reference ? ordered(library.referenceTemplates,draft.project.template?.id) : undefined;
}

function selectTemplate(template, open = true) {
  const {id,name,canvas,shots,titles,source,duration} = template;
  const draft = fresh(name);
  draft.project = {template:{id,name},canvas,shots:shots.map(shot => ({...shot,asset:null})),
    titles:structuredClone(titles),music:null,sourceDuration:duration};
  if (source) draft.project.reference = true;
  if (template.analysis) draft.project.referenceAnalysis = structuredClone(template.analysis);
  library.drafts.push(draft);
  if (open) library.active = draft.id;
  return draft;
}

async function updateReferenceJob(id, changes) {
  const previous = library.referenceJobs;
  if (!ordered(previous,id)) return false;
  library.referenceJobs = previous.map(job => job.id === id ? {...job,...changes} : job);
  try { await save(); }
  catch (error) {
    library.referenceJobs = previous;
    throw error;
  }
  return true;
}

async function processReference(job, route, data) {
  const {id,name} = job;
  const controller = new AbortController();
  let completed = false;
  referenceCancellations.set(id,controller);
  try {
    const exists = await exclusive(() => updateReferenceJob(id,{status:'running'}));
    if (!exists || controller.signal.aborted) return;
    const reference = route === 'reference/native'
      ? await cancellableNative({operation:'referenceFile',draftId:id,sourceDraft:data.sourceDraft,file:data.file},controller.signal)
      : route === 'reference/upload'
      ? await upload(data,id,true,controller.signal)
      : await cancellableNative({operation:route === 'reference/xiaohongshu' ? 'xiaohongshuVideo' : 'referenceURL',
          draftId:id,url:data.url,pageURL:data.pageURL},controller.signal);
    if (!reference || typeof reference !== 'object' || !Array.isArray(reference.shots) || !Array.isArray(reference.titles) ||
        !reference.shots.every(shot => shot && typeof shot === 'object' && !Array.isArray(shot))) {
      throw new Error('参考视频分析结果无效，请重新导入。');
    }
    if (config?.edit && reference.analysis && typeof reference.analysis === 'object' && !Array.isArray(reference.analysis)) {
      const analysis = reference.analysis;
      const scenes = Array.isArray(analysis.scenes) ? analysis.scenes.slice(0,60).map((scene,index) => ({
        index:index+1,start:scene?.start,end:scene?.end,labels:Array.isArray(scene?.labels) ? scene.labels.filter(label => typeof label === 'string').slice(0,10) : []
      })) : [];
      const titles = reference.titles.slice(0,60).map(title => ({start:title?.start,text:typeof title?.text === 'string' ? title.text.slice(0,300) : ''}));
      const transcript = Array.isArray(analysis.transcript) ? analysis.transcript.slice(0,60).map(item => ({
        start:item?.start,end:item?.end,text:typeof item?.text === 'string' ? item.text.slice(0,300) : ''
      })) : [];
      try {
        const reply = await ask(config,config.edit,[
          {role:'system',content:'根据提供的本地检测证据给剪辑建议。不要编造画面内容或修改时间。只输出 JSON 对象，格式为 {"summary":"简短建议","scenes":[{"index":1,"guidance":"替换或剪辑建议"}]}。没有足够证据时说明需要查看原片。'},
          {role:'user',content:JSON.stringify({scenes,titles,transcript})}
        ],{},controller.signal);
        const content = typeof reply?.content === 'string' ? reply.content.trim().replace(/^```(?:json)?\s*/i,'').replace(/\s*```$/,'') : '';
        const result = JSON.parse(content);
        if (!result || typeof result !== 'object' || Array.isArray(result) || typeof result.summary !== 'string' ||
            !Array.isArray(result.scenes) || result.scenes.length > 60 || !result.scenes.every(item =>
              item && Number.isInteger(item.index) && item.index >= 1 && item.index <= scenes.length && typeof item.guidance === 'string')) {
          throw new Error('模型建议格式无效');
        }
        analysis.modelGuidance = {summary:result.summary.slice(0,1000),scenes:result.scenes.map(item => ({index:item.index,guidance:item.guidance.slice(0,500)}))};
      } catch (error) {
        if (controller.signal.aborted) throw error;
        analysis.modelGuidanceStatus = 'unavailable';
      }
    }
    const template = {...reference,id,name,saved:false,
      shots:reference.shots.map((shot,index) => ({...shot,id:uuid(),label:'素材 ' + (index+1),offset:0,volume:100,caption:''}))};
    await exclusive(async () => {
      if (!ordered(library.referenceJobs,id) || controller.signal.aborted) return;
      const draft = selectTemplate(template,false);
      library.referenceTemplates.unshift(template);
      try {
        await updateReferenceJob(id,{status:'done',draftId:draft.id,slots:template.shots.length,
          titles:template.titles.length,cover:template.shots[0]?.cover,retryInput:undefined});
        completed = true;
      } catch (error) {
        library.drafts.pop();
        library.referenceTemplates.shift();
        throw error;
      }
    });
  } catch (error) {
    await native({operation:'deleteFiles',draftId:id}).catch(() => {});
    const message = /[\u3400-\u9fff]/u.test(error.message) ? error.message : '无法完成解析，请重新导入参考视频。';
    await exclusive(() => updateReferenceJob(id,{status:'failed',error:message}));
  } finally {
    referenceCancellations.delete(id);
    if (!completed) await native({operation:'deleteFiles',draftId:id}).catch(() => {});
    if (route === 'reference/native') await native({operation:'deleteFiles',draftId:data.sourceDraft}).catch(() => {});
  }
}

async function route(path, data) {
  await initialize();
  let [route] = path.split('?');
  const batchActions = {'draft/delete':'delete','draft/restore':'restore','draft/purge':'purge'};
  if (Object.hasOwn(batchActions,route)) {
    data = {ids:[data.id],action:batchActions[route]};
    route = 'draft/batch';
  }
  let draft = active();
  if (route === 'preview/input') {
    if (!draft) throw new Error('请先打开草稿。');
    const reference = referenceTemplate(draft);
    return {draftId:draft.id,project:draft.project,assets:draft.assets,referenceSource:reference?.source,referenceTitles:reference?.titles ?? []};
  }
  if (route === 'state') {
    if (trialRenders.size) {
      const pending = [...trialRenders.values()];
      const progress = await native({operation:'trialRenderProgress'});
      for (const render of pending) {
        if (typeof progress?.[render.requestId] === 'string') render.label = progress[render.requestId];
      }
    }
    if (library.referenceJobs.some(job => job.status === 'running')) {
      const progress = await native({operation:'referenceProgress'});
      if (progress) referenceProgress = progress;
    }
    return snapshot();
  }
  if (route === 'drafts') return {drafts:library.drafts.filter(item=>item.project.shots.length || item.project.concat || item.jobs.some(outstanding)).map(item => ({
    id:item.id,name:item.name,updatedAt:item.updatedAt,count:item.project.shots.length,
    filled:item.project.shots.filter(shot => shot.asset).length,deletedAt:item.deletedAt ?? null,
    duration:item.project.sourceDuration ?? item.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000,exported:item.exported?.version===item.version,
    cover:item.project.cover ?? item.assets.find(asset => asset.cover)?.cover ?? item.project.shots.find(shot => shot.cover)?.cover
  })).sort((left,right) => right.updatedAt.localeCompare(left.updatedAt))};
  if (route === 'templates') return {templates:library.referenceTemplates.filter(item=>item.saved!==false).map(item =>
    ({id:item.id,name:item.name,slots:item.shots.length,titles:item.titles.length,duration:item.duration,cover:item.shots[0]?.cover,source:'reference'}))};
  if (route === 'help') {
    const tools=globalThis.nousCutCapabilities?.concat ? (await concatInfo()).tools : undefined;
    return nativeHelp(draft?.project,draft?.assets,data?.targetId,tools);
  }
  if (route === 'concat/tools') {
    if (!globalThis.nousCutCapabilities?.concat) return {tools:[],effects:[],available:false};
    const info=await concatInfo();
    return {tools:info.tools,effects:info.catalogue,available:true};
  }
  if (route === 'assets/import') {
    if (data.draftId && (!draft || draft.id!==data.draftId)) throw new Error('草稿已切换，请重新选择素材。');
    if (!draft) draft = createDraft();
    draft.assets.push(...data.assets);
    await save(draft);
    return {state:snapshot()};
  }
  if (route === 'config/key') return {key:await native({operation:'getConfigKey'})};
  if (route === 'test') {
    const candidate = configuration(data,config ?? undefined);
    const model = data.kind === 'vision' ? candidate.vision : candidate.edit;
    if (!model) throw new Error('请先选择要验证的模型。');
    if (data.kind === 'edit') return {message:await testEditModel(candidate),state:snapshot()};
    await ask(candidate,model,[{role:'user',content:'请回复 OK。'}]);
    return {message:'模型已响应。',state:snapshot()};
  }
  if (route === 'config') {
    const next = configuration(data,config ?? undefined);
    await native({operation:'setConfig',config:next});
    config = next;
    for (const item of library.drafts) wake(item.id);
    return {state:snapshot()};
  }
  if (route === 'template/select') {
    const template = ordered(library.referenceTemplates,data.id);
    if (!template) throw new Error('模板已移除，请重新选择。');
    const prior = library.active;
    draft = selectTemplate(template);
    try { await save(draft); }
    catch (error) {
      library.active = prior;
      library.drafts.pop();
      throw error;
    }
    return {message:'已打开「' + draft.name + '」。点加号替换素材。',state:snapshot()};
  }
  if (route === 'reference/native' || route === 'reference/upload' || route === 'reference/link' || route === 'reference/xiaohongshu' || route === 'reference/web') {
    const name = (['reference/upload','reference/native'].includes(route) ? data.name.replace(/\.[^.]+$/,'') : data.name)?.trim().slice(0,60);
    const job = {id:uuid(),name:name || '参考视频',status:'queued',createdAt:new Date().toISOString(),
      ...(typeof data.retryInput === 'string' ? {retryInput:data.retryInput.slice(0,5000)} : {})};
    const previous = library.referenceJobs;
    library.referenceJobs = [job,...previous];
    try { await save(); }
    catch (error) { library.referenceJobs = previous; throw error; }
    referenceTail = referenceTail.then(() => processReference(job,route,data)).catch(error => {
      console.error('无法保存解析结果',error.message);
    });
    return {referenceJobId:job.id,state:snapshot()};
  }
  if (route === 'upload') {
    const isNew = !draft;
    if (!draft) draft = createDraft();
    const previousAssets = [...draft.assets], previousName = draft.name, previousUpdatedAt = draft.updatedAt;
    let asset;
    try {
      asset = await upload(data,draft.id);
      draft.assets.push(asset);
      if (draft.name === '新作品') draft.name = data.name.replace(/\.[^.]+$/,'').slice(0,60) || draft.name;
      await save(draft);
      return {assetId:asset.id,adapted:asset.imageAdapted === true,state:snapshot()};
    } catch (error) {
      draft.assets = previousAssets;
      draft.name = previousName;
      draft.updatedAt = previousUpdatedAt;
      if (asset?.file) await native({operation:'discardPhotos',draftId:draft.id,files:[asset.file]}).catch(() => {});
      if (isNew) { library.drafts.pop(); library.active = null; }
      throw error;
    }
  }
  if (route === 'photos') {
    const id = draft?.id ?? uuid();
    const {assets,assetIds,failed,failureMessage,confirmed} = await native({operation:'selectPhotos',draftId:id,limit:data.limit,
      durationLimit:data.durationLimit ?? null});
    if (!assets.length) return {assetIds:[],failed,failureMessage};
    const isNew = !draft;
    const previous = draft && {...draft};
    if (!draft) {
      draft = {...fresh(),id};
      library.drafts.push(draft);
      library.active = id;
    }
    draft.assets = [...draft.assets,...assets];
    if (draft.name === '新作品') draft.name = assets[0].name.replace(/\.[^.]+$/,'').slice(0,60) || draft.name;
    try { await save(draft); }
    catch (error) {
      if (isNew) {
        library.drafts.pop();
        library.active = null;
      } else Object.assign(draft,previous);
      await native({operation:'discardPhotos',draftId:id,files:assets.map(asset => asset.file)}).catch(() => {});
      throw error;
    }
    return {assetIds,failed,failureMessage,adapted:assets.filter(asset => asset.imageAdapted === true).length,confirmed,state:snapshot()};
  }
  if (route === 'draft/leave') {
    library.active = null;
    await save();
    return {state:snapshot()};
  }
  if (route === 'task/batch') {
    const {targets,action} = data;
    if (action !== 'delete' || !Array.isArray(targets) || !targets.length ||
        targets.some(target => !target || !['edit','reference'].includes(target.kind) || typeof target.id !== 'string') ||
        new Set(targets.map(target => target.kind + ':' + target.id)).size !== targets.length) {
      throw new Error('请选择有效的任务。');
    }
    const edits = targets.filter(target => target.kind === 'edit').map(target => ordered(library.drafts,target.id));
    const references = targets.filter(target => target.kind === 'reference').map(target => ordered(library.referenceJobs,target.id));
    if (edits.some(item => !item || item.deletedAt || !item.jobs.some(outstanding)) || references.some(item => !item)) {
      throw new Error('部分任务已更新，请重新选择。');
    }
    const previous = structuredClone(library);
    const timestamp = new Date().toISOString();
    const editIds = new Set(edits.map(item => item.id));
    const referenceIds = new Set([...references.map(item => item.id),
      ...library.referenceJobs.filter(item => editIds.has(item.draftId)).map(item => item.id)]);
    const jobIds = [];
    for (const item of edits) {
      item.deletedAt = timestamp;
      item.updatedAt = timestamp;
      for (const job of item.jobs) if (outstanding(job)) {
        jobIds.push(job.id);
        job.status = 'canceled';
        job.revision++;
      }
      item.trial = null;
      item.replacement = null;
    }
    library.referenceJobs = library.referenceJobs.filter(item => !referenceIds.has(item.id));
    if (editIds.has(library.active)) library.active = null;
    try { await save(); }
    catch (error) { library = previous; throw error; }
    for (const id of jobIds) cancellations.get(id)?.abort();
    for (const id of referenceIds) referenceCancellations.get(id)?.abort();
    return {state:snapshot()};
  }
  if (route === 'draft/batch') {
    const {ids,action} = data;
    if (!Array.isArray(ids) || !ids.length || ids.length > library.drafts.length ||
        ids.some(id => typeof id !== 'string') || new Set(ids).size !== ids.length ||
        !['delete','restore','purge'].includes(action)) throw new Error('请选择有效的草稿和操作。');
    const selected = ids.map(id => ordered(library.drafts,id));
    if (selected.some(item => !item)) throw new Error('部分草稿已移除，请重新选择。');
    if (selected.some(item => Boolean(item.deletedAt) !== (action !== 'delete'))) {
      throw new Error('草稿状态已更新，请重新选择。');
    }
    const previous = structuredClone(library);
    const jobIds = [];
    const referenceIds = action === 'restore' ? [] : library.referenceJobs.filter(job => ids.includes(job.draftId)).map(job => job.id);
    const timestamp = new Date().toISOString();
    if (action === 'delete') {
      for (const item of selected) {
        for (const job of item.jobs) if (outstanding(job)) {
          jobIds.push(job.id);
          job.status = 'canceled';
          job.revision++;
        }
        item.trial = null;
        item.replacement = null;
      }
    }
    if (action === 'purge') {
      library.drafts = library.drafts.filter(item => !ids.includes(item.id));
      library.fileCleanup = [...new Set([...library.fileCleanup,...ids])];
    } else {
      for (const item of selected) { item.deletedAt = action === 'delete' ? timestamp : null; item.updatedAt = timestamp; }
    }
    if (action !== 'restore') {
      library.referenceJobs = library.referenceJobs.filter(job => !ids.includes(job.draftId));
      if (ids.includes(library.active)) library.active = null;
    }
    try { await save(); }
    catch (error) { library = previous; throw error; }
    for (const id of jobIds) cancellations.get(id)?.abort();
    for (const id of referenceIds) referenceCancellations.get(id)?.abort();
    if (action === 'restore') for (const item of selected) wake(item.id);
    if (action === 'purge') await cleanDeletedFiles();
    return {state:snapshot()};
  }
  if (route === 'draft/open') {
    const item = ordered(library.drafts,data.id);
    if (!item) throw new Error('草稿已移除。');
    if (item.deletedAt) throw new Error('请先恢复这份草稿。');
    const previous = library.active;
    library.active = data.id;
    try { await save(item); }
    catch (error) { library.active = previous; throw error; }
    return {state:snapshot()};
  }
  if (route === 'draft/name') {
    const item = data.id ? ordered(library.drafts,data.id) : draft;
    if (!item || item.deletedAt) throw new Error('找不到这份草稿。');
    const previous = {...item};
    item.name = requireText(data.name,60);
    try { await save(item); }
    catch (error) { Object.assign(item,previous); throw error; }
    return {state:snapshot()};
  }
  if (!draft) throw new Error('请先打开一个草稿。');
  const mediaEdit = ['fill','fill/batch','fill/swap','fill/crop','fill/compose'].includes(route);
  if (draft.replacement && (mediaEdit || ['template/text','undo','redo'].includes(route))) {
    throw new Error('请等当前剪辑完成。');
  }
  if (mediaEdit) {
    const assets=mapAssets(draft);
    let next;
    if (usesConcat(draft.project)) {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿或素材已更新，请重新选择。');
      next=await withConcat(draft.id,draft.project,assets,undefined,api=>mediaConcat(api,draft.project,assets,route,data));
    } else next=editShotMedia(draft.project,assets,route,data,draft.id,draft.version);
    if (next !== draft.project) {
      const previous = {...draft};
      if (route === 'fill/compose') {
        const rebased = [];
        for (const project of draft.undo.filter(hasContent)) {
          try {
            const imported = usesConcat(project)
              ? await withConcat(draft.id,project,assets,undefined,api=>mediaConcat(api,project,assets,route,data))
              : editShotMedia(project,assets,route,data,draft.id,draft.version);
            rebased.push(imported);
          } catch { /* A historical state that cannot accept the import is no longer a safe undo target. */ }
        }
        commit(draft,next);
        draft.undo = rebased;
      } else commit(draft,next);
      try { await save(draft); }
      catch (error) { Object.assign(draft,previous); throw error; }
      wake(draft.id);
    }
    return {state:snapshot()};
  }
  let reply = {};
  const previousDraft = structuredClone(draft);
  const previousTemplates = route === 'template/save' ? structuredClone(library.referenceTemplates) : null;
  let createdTemplateId;
  let cancelAfterSave;
  switch (route) {
    case 'concat/cutout-preview': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新打开抠像。');
      if (!usesConcat(draft.project)) throw new Error('当前作品未使用 Concat 引擎。');
      return previewConcatCutout(native,draft.id,structuredClone(draft.project),mapAssets(draft),data.shotId,data.settings,data.previewSignal);
    }
    case 'template/text':
      commit(draft,replaceTemplateText(draft.project,data.id,data.text));
      reply.message = '已保存文字。';
      break;
    case 'undo':
      if (draft.undo.length) {
        draft.redo = [...(draft.redo ?? []).slice(-19),draft.project];
        draft.project = draft.undo.pop();
        draft.version++;
        draft.rendered = draft.exported = null;
        reply.message = '已撤销上次剪辑。';
      }
      break;
    case 'redo':
      if (draft.redo?.length) {
        draft.undo = [...draft.undo.slice(-19),draft.project];
        draft.project = draft.redo.pop();
        draft.version++;
        draft.rendered = draft.exported = null;
        reply.message = '已重做上次剪辑。';
      }
      break;
    case 'chat':
      if (draft.id !== data.draftId) throw new Error('草稿已切换。');
      if (!config?.edit) throw new Error('请先配置剪辑模型。');
      if (draft.jobs.filter(outstanding).length >= 30) throw new Error('请先处理待完成的剪辑任务。');
      if (!ordered(draft.jobs,data.id)) {
        if (draft.project.concat && data.targetId!==undefined) {
          if (![...draft.project.shots,...(draft.project.audioClips??[])].some(clip=>clip.id===data.targetId)) throw new Error('所选素材已移除。');
        } else checkShotScope(draft.project,data.targetId);
        if (data.playhead!==undefined || data.contextVersion!==undefined) {
          const duration=draft.project.sourceDuration ?? draft.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000;
          if (!Number.isFinite(data.playhead) || data.playhead<0 || data.playhead>duration ||
              !Number.isInteger(data.contextVersion) || data.contextVersion<0) throw new Error('播放位置已失效，请重新定位后再试。');
        }
        const text = requireText(data.text,1800);
        addHistory(draft,'user',text);
        draft.jobs.push({id:data.id,targetId:data.targetId,text,locale:editLocale(data.locale),revision:0,status:'queued',
          ...(data.playhead!==undefined ? {playhead:data.playhead,contextVersion:data.contextVersion} : {})});
      }
      break;
    case 'chat/queue': {
      if (draft.id !== data.draftId) throw new Error('草稿已切换。');
      const job = ordered(draft.jobs,data.id);
      const locale = editLocale(data.locale) ?? job?.locale;
      const answer = data.action === 'answer' ? (job?.question?.visualTarget ? editMessage(locale,'targetSelected') :
        job?.question?.options?.find(option => option.id === data.optionId)?.label ?? data.text?.trim()) : null;
      updateJob(draft,job,data);
      if (locale) job.locale = locale;
      if (answer) addHistory(draft,'user',answer);
      if (data.action === 'cancel') { addHistory(draft,'assistant',editMessage(locale,'cancelled')); cancelAfterSave = data.id; }
      if (data.action === 'edit') addHistory(draft,'user',data.text.trim());
      break;
    }
    case 'manual': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新。');
      if (draft.project.template || draft.project.reference) throw new Error('参考模板仅支持保留原布局的替换与裁剪。');
      if (!['edit_shot','set_cutout','split_shot','duplicate_shot','remove_shot','set_picture_in_picture','set_music','add_audio','detach_audio','edit_audio','reorder_shots'].includes(data.name)) throw new Error('无效的编辑操作。');
      const assets=mapAssets(draft);
      if (usesConcat(draft.project)) {
        const next=await withConcat(draft.id,draft.project,assets,undefined,api=>manualConcat(api,draft.project,assets,data.name,data.args));
        await commitSaved(draft,next);
        return {state:snapshot()};
      }
      const next=applyTools(draft.project,assets,[{type:'function',function:{name:data.name,arguments:JSON.stringify(data.args)}}]);
      commit(draft,await resolveBeatMarkers(next,assets,(asset,offset,duration)=>readBeatAudio(draft.id,asset,offset,duration)));
      break;
    }
    case 'audio/original': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新操作。');
      if (!usesConcat(draft.project) || typeof data.muted!=='boolean') throw new Error('无法调整原声。');
      if (Boolean(draft.project.originalAudioMuted)!==data.muted) await commitSaved(draft,{...draft.project,originalAudioMuted:data.muted});
      return {state:snapshot()};
    }
    case 'cover/set': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新设置封面。');
      if (!usesConcat(draft.project) || !Number.isFinite(data.time) || data.time<0 || data.time>=draft.project.sourceDuration) throw new Error('请选择时间线内的画面。');
      let cover;
      try {
        const project=await withConcat(draft.id,draft.project,mapAssets(draft),undefined,async api=>{
          await api.edit({op:'setCover',cover:{kind:'frame',time:data.time}});
          cover=await api.cover();
          return {...await api.project(draft.project),cover:cover.url};
        });
        await commitSaved(draft,project);
      } catch (error) {
        if (cover?.file) await native({operation:'discardPhotos',draftId:draft.id,files:[cover.file]}).catch(()=>{});
        throw error;
      }
      return {state:snapshot()};
    }
    case 'concat/manual': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新打开工具。');
      if (!usesConcat(draft.project)) throw new Error('请在自由剪辑作品中使用 Concat 工具。');
      const info=await concatInfo();
      const tool=info.tools.find(item=>item.function.name===data.name);
      if (!tool) throw new Error('剪辑工具已更新，请重新打开工具。');
      validateSchema(data.args,tool.function.parameters);
      const output=await withConcat(draft.id,draft.project,mapAssets(draft),undefined,async api=>{
        const request=requestForTool(tool,data.args);
        let result=await api.call(request);
        if (result?.job && request.method!=='export.status') result=await api.wait(result,request.method);
        const project=await api.project(draft.project);
        project.concat.links=draft.project.concat?.links??api.links;
        return {result,project};
      });
      if (!same(output.project.concat.document,draft.project.concat?.document)) await commitSaved(draft,output.project);
      return {result:output.result,state:snapshot()};
    }
    case 'subtitle/export': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新导出。');
      if (!usesConcat(draft.project)) throw new Error('请在自由剪辑作品中导出字幕。');
      const result=await withConcat(draft.id,draft.project,mapAssets(draft),undefined,async api=>
        exportSubtitles(api.view,{trackId:data.trackId,format:data.format,targetId:data.targetId}));
      const filename='captions.'+data.format;
      const output=await native({operation:'interchange.write',draftId:draft.id,format:data.format,files:[{path:filename,text:result.text}]});
      return {...output,warnings:result.warnings,count:result.count};
    }
    case 'subtitle/import': {
      if (data.draftId!==draft.id || data.version!==draft.version) throw new Error('草稿已更新，请重新导入。');
      if (!usesConcat(draft.project)) throw new Error('请在自由剪辑作品中导入字幕。');
      const info=await concatInfo();
      const tool=info.tools.find(item=>item.method==='subtitles.import');
      const args={fileName:data.fileName,input:data.input};
      validateSchema(args,tool.function.parameters);
      const output=await withConcat(draft.id,draft.project,mapAssets(draft),undefined,async api=>{
        const result=await api.call({method:'subtitles.import',...args});
        return {result,project:await api.project(draft.project)};
      });
      await commitSaved(draft,output.project);
      return {result:output.result,state:snapshot()};
    }
    case 'trial': {
      if (draft.id !== data.draftId) throw new Error('草稿已切换。');
      const job = ordered(draft.jobs,draft.trial?.jobId);
      const recoveringJob = draft.trial?.needsRender ? draft.trial.jobId : null;
      trialDecision(draft,data,commit);
      const locale = editLocale(data.locale) ?? job?.locale;
      if (locale && job) job.locale = locale;
      if (recoveringJob) cancelAfterSave = recoveringJob;
      if (data.decision === 'revise') addHistory(draft,'user',data.text.trim());
      if (data.decision === 'apply') addHistory(draft,'assistant',editMessage(locale,'trialApplied'));
      if (data.decision === 'discard') addHistory(draft,'assistant',editMessage(locale,'trialDiscarded'));
      break;
    }
    case 'replacement': {
      const proposed = draft.replacement;
      if (proposed?.id !== data.id || !['apply','discard','cancel','reject'].includes(data.decision)) throw new Error('替换操作已失效。');
      if (data.decision === 'apply') commit(draft,proposed.project);
      draft.replacement = null;
      draft.jobs = draft.jobs.filter(job => job.id !== proposed.jobId);
      reply.message = data.decision === 'apply' ? '已应用替换。' : '已取消替换。';
      break;
    }
    case 'template/save': {
      if (data.draftId !== draft.id || data.version !== draft.version) throw new Error('草稿已更新。');
      const current = referenceTemplate(draft);
      if (current && draft.version === 0) { current.saved = true; break; }
      const video = draft.exported?.version === draft.version && (!draft.exported.type || draft.exported.type === 'video') ? draft.exported :
        draft.rendered?.version === draft.version ? draft.rendered : await render(draft,defaults);
      const id = uuid();
      const reference = await native({operation:'saveTemplate',draftId:id,url:video.url});
      createdTemplateId = id;
      library.referenceTemplates.unshift({...reference,id,name:draft.name,saved:true,
        shots:reference.shots.map((shot,index)=>({...shot,id:uuid(),label:'素材 '+(index+1),offset:0,volume:100,caption:''}))});
      break;
    }
    case 'render':
      draft.rendered = await render(draft,{...defaults,resolution:480});
      break;
    case 'export/settings':
      draft.exportSettings = checkedSettings(data);
      break;
    case 'export': {
      const settings = checkedSettings(data.settings);
      draft.exported = await render(draft,settings);
      draft.exportSettings = settings;
      reply = draft.exported;
      break;
    }
    default:
      throw new Error('当前版本暂未接入此操作。');
  }
  const recent = new Set(draft.jobs.filter(job=>!outstanding(job)).slice(-50).map(job=>job.id));
  draft.jobs = draft.jobs.filter(job=>outstanding(job) || recent.has(job.id));
  try { await save(draft); }
  catch (error) {
    Object.assign(draft,previousDraft);
    if (previousTemplates) library.referenceTemplates = previousTemplates;
    if (createdTemplateId) await native({operation:'deleteFiles',draftId:createdTemplateId}).catch(() => {});
    throw error;
  }
  if (cancelAfterSave) cancellations.get(cancelAfterSave)?.abort();
  wake(draft.id);
  return {...reply,state:snapshot()};
}

window.nousCutLocal = {
  api: (path,data) => {
    if (path.split('?')[0]==='models') {
      return exclusive(async()=>{
        await initialize();
        return config ? {...config} : undefined;
      }).then(previous=>listModels(data,previous)).then(models=>({models}));
    }
    if (path==='concat/cutout-cancel') {
      cutoutPreviews.get(data.draftId)?.abort();
      return Promise.resolve({});
    }
    if (path==='concat/cutout-preview') {
      cutoutPreviews.get(data.draftId)?.abort();
      const controller=new AbortController();
      cutoutPreviews.set(data.draftId,controller);
      return route(path,{...data,previewSignal:controller.signal}).finally(()=>{
        if (cutoutPreviews.get(data.draftId)===controller) cutoutPreviews.delete(data.draftId);
      });
    }
    return exclusive(() => route(path,data));
  },
  media: (url, operation) => native({operation,url}),
  inlinePreview: (url,layout) => native({operation:'inlinePreview',url,layout}),
  previewTime: () => native({operation:'previewTime'}),
  pausePreview: () => native({operation:'pausePreview'}),
  seekPreview: seconds => native({operation:'seekPreview',seconds}),
  dictate: () => native({operation:'dictate'}),
  stopDictation: () => native({operation:'stopDictation'}),
};
