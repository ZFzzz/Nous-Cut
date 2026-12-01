import { createServer } from 'node:http';
import { randomUUID } from 'node:crypto';
import { createReadStream, createWriteStream } from 'node:fs';
import { copyFile, mkdir, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { homedir, hostname, networkInterfaces, tmpdir } from 'node:os';
import { join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { inspect, thumbnail, scan, canvas, render, transcodeExport, restoreReferenceAudio, readBeatAudio } from './media.mjs';
import { byteLimit, mediaLimit, fetchReference } from './reference.mjs';
import { configuration, labelFrames, listModels, testEditModel } from './model.mjs';
import { blankProject, checkShotScope, applyReplacements, applyTools, editShotMedia, modelProject, projectDurationLimit, replaceTemplateText } from './project.mjs';
import { renderTemplate } from './native.mjs';
import { activeDraft, activate, copyTemplate, emptyDraft, listDrafts, loadDraft, prepareDraft, removeDraft, saveDraft, uuid } from './drafts.mjs';
import { loadReferenceJobs, saveReferenceJobs, loadSavedTemplates, saveSavedTemplates } from './drafts.mjs';
import { douyinLink } from './share-links.js';
import { enhancementAvailable } from './enhance.mjs';
import { defaults, exportSettings, exportSpec } from './export.mjs';
import { captionFiles } from './captions.mjs';
import { resolveBeatMarkers } from './beats.mjs';
import { proposeEdit, makeTrial, trialSummary, trialDecision, updateJob, nextJob, jobList, outstanding, working, taskLabels, same } from './edit-session.mjs';

const port = Number(process.env.CONCAT_AI_PORT || 8771);
const bind = process.env.CONCAT_AI_BIND || '127.0.0.1';
const sessionCookie = 'nous_cut_' + port;
const hostnames = new Set(['localhost','127.0.0.1','[::1]',bind]);
if (bind === '0.0.0.0' || bind === '::') {
  const localName = hostname().toLowerCase();
  if (localName.endsWith('.local')) hostnames.add(localName);
  for (const item of Object.values(networkInterfaces()).flat()) {
    if (item.family === 'IPv4') hostnames.add(item.address);
  }
}
const root = await mkdtemp(join(tmpdir(),'concat-ai-'));
const draftsRoot = process.env.CONCAT_DRAFT_ROOT ?? join(homedir(),'Library','Application Support','Nous Cut','drafts',String(port));
await mkdir(draftsRoot,{recursive:true,mode:0o700});
const sessions = new Map();
const loading = new Map();
const locks = new WeakMap();
const workers = new WeakMap();
const cancellations = new WeakMap();
const referenceQueues = new WeakMap();
const canEnhance = await enhancementAvailable;
const staticFiles = new Map([
  ['/', ['index.html','text/html']], ['/app.js',['app.js','text/javascript']],
  ['/style.css',['style.css','text/css']], ['/help.js',['help.js','text/javascript']], ['/shot-guide.js',['shot-guide.js','text/javascript']],
  ['/share-links.js',['share-links.js','text/javascript']],
  ['/logo.svg',['../logo-appicon.svg','image/svg+xml']],
  ['/apple-touch-icon.png',['../ios/ConcatAI/Assets.xcassets/AppIcon.appiconset/AppIcon.png','image/png']]
]);
const failure = (message,status = 400) => Object.assign(new Error(message),{status});
const json = (res,data,status = 200) => {
  res.writeHead(status,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'});
  res.end(JSON.stringify(data));
};
async function body(req) {
  let bytes = 0;
  const chunks = [];
  for await (const chunk of req) {
    bytes += chunk.length;
    if (bytes > 8*1024*1024) throw failure('请求内容过大。',413);
    chunks.push(chunk);
  }
  try { return JSON.parse(Buffer.concat(chunks).toString()); }
  catch { throw failure('请求内容无法读取。'); }
}
async function serve(req,res,path,type,download = false) {
  const {size} = await stat(path);
  const base = {'Content-Type':type,'Accept-Ranges':'bytes','Cache-Control':'private, no-store'};
  if (download) base['Content-Disposition'] = 'attachment; filename="Nous-Cut.mp4"';
  let start = 0;
  let end = size-1;
  if (req.headers.range) {
    const match = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
    if (!match || !(match[1] || match[2])) throw failure('无效的媒体范围。',416);
    start = match[1] ? Number(match[1]) : Math.max(0,size-Number(match[2]));
    if (match[1] && match[2]) end = Math.min(end,Number(match[2]));
    if (start > end) throw failure('无效的媒体范围。',416);
    base['Content-Range'] = 'bytes ' + start + '-' + end + '/' + size;
  }
  res.writeHead(req.headers.range ? 206 : 200,{...base,'Content-Length':end-start+1});
  if (req.method === 'HEAD') res.end();
  else await pipeline(createReadStream(path,{start,end}),res);
}
async function session(req,res,create) {
  const cookies = (req.headers.cookie || '').split(/;\s*/);
  const cookie = name => cookies.find(value => value.startsWith(name + '='))?.slice(name.length+1);
  const cookieId = cookie(sessionCookie) || cookie('concat_ai');
  const setCookie = id => res.setHeader('Set-Cookie',sessionCookie + '=' + id + '; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000');
  if (uuid.test(cookieId ?? '') && !cookie(sessionCookie)) setCookie(cookieId);
  if (uuid.test(cookieId ?? '')) {
    if (sessions.has(cookieId)) return sessions.get(cookieId);
    if (!loading.has(cookieId)) {
      const open = async () => {
        const home = join(draftsRoot,cookieId);
        const info = await stat(home).catch(error => { if (error.code !== 'ENOENT') throw error; });
        if (!info?.isDirectory()) return null;
        const restored = await activeDraft(home);
        const state = {...(restored ?? emptyDraft(root)),home};
        await restoreReferences(state);
        sessions.set(cookieId,state);
        startWorker(state,state.draftId);
        return state;
      };
      loading.set(cookieId,open().finally(() => loading.delete(cookieId)));
    }
    const state = await loading.get(cookieId);
    if (state) return state;
  }
  if (!create) throw failure('会话已结束，请刷新页面。',401);
  const id = randomUUID();
  const home = join(draftsRoot,id);
  await mkdir(home,{mode:0o700});
  const state = {...emptyDraft(root),home};
  referenceQueues.set(state,{jobs:[],tail:Promise.resolve()});
  sessions.set(id,state);
  setCookie(id);
  return state;
}
function snapshot(state) {
  const {config,project,version,replacement} = state;
  return {project,version,replacement:replacement ? {id:replacement.id,slots:replacement.slots,titles:replacement.titles} : null,
    draft:state.draftId ? {id:state.draftId,name:state.draftName,updatedAt:state.updatedAt} : null,
    exportSettings:state.exportSettings ?? defaults,canEnhance,exported:state.exported?.version === version ? state.exported : null,
    history:state.history,trial:trialSummary(state.trial),jobs:jobList(state.jobs)
      .map(job => ({...job,status:job.status === 'running' && !config?.edit ? 'disconnected' : job.status})),
    undo:state.undo.length > 0,rendered:state.rendered?.version === version ? state.rendered.url : null,
    config:config ? {endpoint:config.url.replace(/\/chat\/completions$/,''),edit:config.edit,vision:config.vision,keySaved:Boolean(config.key)} : null,
    referenceJobs:referenceQueues.get(state)?.jobs ?? [],
    assets:[...state.assets.values()].map(({path,...asset}) => asset)};
}
function commit(state,project) {
  state.replacement = null;
  state.undo.push(state.project);
  if (state.undo.length > 30) state.undo.shift();
  state.project = project;
  state.version++;
}
async function saveShotMedia(req,state,url) {
  const next = editShotMedia(state.project,state.assets,url.pathname.slice(5),await body(req),state.draftId,state.version);
  if (next !== state.project) commit(state,next);
}
function publish(state,name,path,type) {
  state.files.set(name,{path,type});
  return '/file/' + name;
}
function promptOf(value) {
  const prompt = typeof value === 'string' ? value.trim() : '';
  if (!prompt || prompt.length > 1800) throw failure('请输入 1 至 1800 字的剪辑指令。');
  return prompt;
}
async function saveUpload(req,path) {
  if (Number(req.headers['content-length']) > mediaLimit) throw failure('单个文件最多 160 MB。',413);
  await pipeline(req,byteLimit(mediaLimit),createWriteStream(path,{mode:0o600}));
}
async function probe(path) {
  try { return await inspect(path); }
  catch { throw failure('无法读取文件，请选择常见格式的照片、视频或音频。'); }
}
async function assetFrom(req,state,name) {
  if (state.assets.size >= 60) throw failure('此会话最多导入 60 个素材。');
  const id = randomUUID();
  const path = join(state.dir,id);
  try {
    await saveUpload(req,path);
    const info = await probe(path);
    if (info.kind === 'unknown' || (info.kind !== 'image' && info.duration <= 0)) throw failure('该素材无法读取。');
    const asset = {id,path,name,...info};
    if (info.kind !== 'audio') {
      const cover = path + '.jpg';
      await thumbnail(path,0,cover);
      asset.cover = publish(state,id+'.jpg',cover,'image/jpeg');
    }
    state.assets.set(id,asset);
    if (state.draftName === '新作品') state.draftName = [...name.replace(/\.[^.]+$/,'')].slice(0,60).join('') || state.draftName;
    return asset;
  } catch (error) {
    await rm(path,{force:true});
    throw error;
  }
}
async function receiveReference(req,state,useLink) {
  const prefix = randomUUID();
  const path = join(state.dir,prefix);
  if (useLink) {
    const {url} = await body(req);
    if (typeof url !== 'string' || url.length > 4096) throw failure('请输入公开视频链接。');
    return {path,prefix,url};
  }
  try { await saveUpload(req,path); }
  catch (error) { await rm(path,{force:true}); throw error; }
  return {path,prefix};
}

async function createReference(state,{prefix,path,url}) {
  let retained = false;
  try {
    if (url !== undefined) {
      try { await fetchReference(url,path,AbortSignal.timeout(35000)); }
      catch (error) {
        const message = error.message;
        if (/[一-龥]/.test(message)) throw error;
        throw failure('暂时无法读取该链接。可以从相册上传参考视频。');
      }
    }
    const info = await probe(path);
    if (info.kind !== 'video' || info.duration <= 0 || Math.round(info.duration * 1000) > projectDurationLimit * 1000) {
      throw failure(`请选择 ${projectDurationLimit} 秒以内的视频。`);
    }
    const ranges = await scan(path,info.duration);
    const files = await Promise.all(ranges.map(async ({start,duration},index) => {
      const name = prefix + '-' + index + '.jpg';
      const coverPath = join(state.dir,name);
      const frame = await thumbnail(path,(start + Math.min(300,duration/2))/1000,coverPath);
      return {frame,cover:publish(state,name,coverPath,'image/jpeg')};
    }));
    let labels;
    let note = '';
    if (state.config?.vision) {
      try {
        labels = [];
        for (let i=0; i<files.length; i+=8) {
          labels.push(...await labelFrames(state.config,files.slice(i,i+8).map(file => file.frame)));
        }
      } catch { note = '视觉模型未返回标签，已保留检测出的切点。'; }
    } else { note = '已按画面切点拆镜。配置视觉模型可给镜头命名。'; }
    const referenceSource = publish(state,prefix+'.mp4',path,'video/mp4');
    commit(state,{reference:true,referenceSource,sourceDuration:info.duration,canvas:canvas(info.width,info.height),music:null,shots:ranges.map((range,index) => ({
      ...range,id:randomUUID(),label:labels?.[index] ?? '镜头 ' + (index+1),cover:files[index].cover,
      asset:null,offset:0,volume:100,caption:''
    }))});
    if (state.draftName === '新作品') state.draftName = '分镜参考';
    state.history = [];
    state.rendered={url:referenceSource,version:state.version,key:'null'};
    retained=true;
    return {message:'检测到 ' + ranges.length + ' 个镜头，可填入素材生成分镜试剪。原视频音轨会保留。网页版支持按整镜头替换。',note};
  } finally { if (!retained) await rm(path,{force:true}); }
}
async function renderVideo(state,data,settings) {
  const cached = settings ? state.exported : state.rendered;
  const key = JSON.stringify(settings ?? null);
  if (cached?.version === state.version && cached.key === key) return cached;
  const project = state.project;
  if (!project.shots.length || (!project.referenceSource && project.shots.some(shot => !shot.asset))) throw failure('先填好每个镜头，再生成视频。');
  const name = randomUUID();
  const work = await mkdtemp(join(state.dir,'render-'));
  const output = join(state.dir,name+'.mp4');
  const spec = settings ? exportSpec(settings,project.canvas) : null;
  try {
    if (project.referenceSource) {
      const source=state.files.get(project.referenceSource.slice(6));
      if (!source) throw failure('参考视频已移除。');
      const info=await probe(source.path);
      const originalId='reference-original';
      const assets=new Map(state.assets);
      assets.set(originalId,{...info,id:originalId,path:source.path});
      const sequence={...project,music:null,shots:project.shots.map(shot=>({
        ...shot,asset:shot.asset??originalId,offset:shot.asset ? 0 : shot.start??0,volume:0
      }))};
      const picture=join(work,'picture.mp4');
      await renderSequence(sequence,assets,work,picture,[],spec);
      await restoreReferenceAudio(picture,source.path,output);
    } else if (project.template) {
      const master = spec ? join(work,'master.mp4') : output;
      const nativeSpec = spec?.enhance ? {...spec,width:project.canvas.width,height:project.canvas.height} : spec;
      await renderTemplate(state.templates.get(project.template.id),project,state.assets,work,master,nativeSpec);
      if (spec) await transcodeExport(master,output,work,spec);
    } else if (spec?.enhance) {
      const master = join(work,'master.mp4');
      const masterSpec = {...spec,width:project.canvas.width,height:project.canvas.height,kbps:Math.max(10000,spec.kbps)};
      await renderSequence(project,state.assets,work,master,data.overlays ?? [],masterSpec);
      await transcodeExport(master,output,work,spec);
    } else {
      await renderSequence(project,state.assets,work,output,data?.overlays ?? (data ? [] : null),spec);
    }
    const url = publish(state,name+'.mp4',output,'video/mp4');
    const {size} = await stat(output);
    const result = {version:state.version,key,url,size,...(spec ? {spec} : {})};
    if (settings) state.exported = result;
    else state.rendered = result;
    return result;
  } catch (error) {
    await rm(output,{force:true});
    if (!/[一-龥]/.test(error.message.slice(0,120))) console.error(error.stderr?.slice(-3200) || error.message);
    throw failure(/[一-龥]/.test(error.message.slice(0,120)) ? error.message : '视频生成失败。请尝试降低分辨率或帧率后重试。');
  } finally { await rm(work,{recursive:true,force:true}); }
}

async function renderSequence(project,assets,work,output,list,spec) {
  if (list === null) return render(project,assets,work,output,await captionFiles(project,work),spec);
  const overlays = [];
  for (const [index,shot] of project.shots.entries()) {
    if (!shot.caption) continue;
    const value = list[index];
    if (typeof value !== 'string' || value.length > 550000 || !/^[A-Za-z0-9+/=]+$/.test(value)) {
      throw failure('字幕画面无法读取，请重试。');
    }
    const png = Buffer.from(value,'base64');
    if (png.length < 24 || png.subarray(0,8).toString('hex') !== '89504e470d0a1a0a' ||
        png.readUInt32BE(16) !== project.canvas.width || png.readUInt32BE(20) !== project.canvas.height) {
      throw failure('字幕画面尺寸无效。');
    }
    overlays[index] = join(work,'caption-' + index + '.png');
    await writeFile(overlays[index],png);
  }
  await render(project,assets,work,output,overlays,spec);
}

const savedOperations = new Set([
  '/api/template/select','/api/reference/upload','/api/reference/link','/api/upload','/api/fill',
  '/api/fill/batch','/api/fill/swap','/api/fill/crop','/api/fill/compose','/api/template/text','/api/replacement','/api/undo','/api/render','/api/export',
  '/api/export/settings','/api/trial','/api/manual','/api/template/save'
]);

function copyDraft(state) {
  return {...state,files:new Map(state.files),assets:new Map(state.assets),templates:new Map(state.templates),
    undo:[...state.undo],history:[...state.history],jobs:structuredClone(state.jobs),trial:structuredClone(state.trial)};
}

function completedReference(job,draft) {
  const cover = draft.project.shots[0]?.cover?.replace('/file/','/draft-file/' + draft.draftId + '/');
  return {...job,status:'done',draftId:draft.draftId,slots:draft.project.shots.length,
    titles:draft.project.titles?.length ?? 0,cover};
}

async function restoreReferences(state) {
  const saved = await loadReferenceJobs(state.home);
  const jobs = [];
  for (const job of saved) {
    if (job.status === 'queued' || job.status === 'running') {
      const draft = await loadDraft(state.home,job.id);
      if (draft) jobs.push(completedReference(job,draft));
      else {
        await removeDraft(state.home,job.id);
        jobs.push({...job,status:'failed',error:'上次解析已中断，请重新导入参考视频。'});
      }
    } else jobs.push(job);
  }
  if (jobs.some((job,index) => job !== saved[index])) await saveReferenceJobs(state.home,jobs);
  referenceQueues.set(state,{jobs,tail:Promise.resolve()});
}

async function storeReferences(state,jobs) {
  await saveReferenceJobs(state.home,jobs);
  referenceQueues.get(state).jobs = jobs;
}

async function queueReference(req,state,useLink,name) {
  const draft = await prepareDraft(state);
  draft.draftName = name || '参考视频';
  const job = {id:draft.draftId,name:draft.draftName,status:'queued',createdAt:new Date().toISOString()};
  const queue = referenceQueues.get(state);
  let source;
  try {
    source = await receiveReference(req,draft,useLink);
    await locked(state,() => storeReferences(state,[job,...queue.jobs]));
  } catch (error) {
    await removeDraft(state.home,draft.draftId).catch(() => {});
    throw error;
  }
  const update = next => storeReferences(state,queue.jobs.map(item => item.id === job.id ? next : item));
  queue.tail = queue.tail.then(async () => {
    let note;
    try {
      await locked(state,() => update({...job,status:'running'}));
      ({note} = await createReference(draft,source));
    } catch (error) {
      await removeDraft(state.home,draft.draftId).catch(() => {});
      const message = /[一-龥]/.test(error.message) ? error.message : '无法完成解析，请重新导入参考视频。';
      const result = {...job,status:'failed',error:message};
      if (error.action === 'open-xiaohongshu') result.noteURL = error.noteURL ?? source.url;
      else if (douyinLink(source.url)) {
        result.noteURL = source.url;
        result.error = '暂未取得抖音视频。可打开原帖，按页面提示登录或保存视频后上传。';
      }
      await locked(state,() => update(result));
      return;
    }
    await locked(state,async () => {
      try { await saveDraft(draft); }
      catch {
        await removeDraft(state.home,draft.draftId).catch(() => {});
        await update({...job,status:'failed',error:'无法保存解析出的草稿，请检查本机存储空间。'});
        return;
      }
      await update({...completedReference(job,draft),note});
    });
  }).catch(error => console.error('无法保存解析结果',error.message));
  return {referenceJobId:job.id,state:snapshot(state)};
}

async function locked(state, action) {
  const previous = locks.get(state);
  let release;
  const held = new Promise(resolve => { release = resolve; });
  locks.set(state,held);
  await previous;
  try { return await action(); }
  finally {
    release();
    if (locks.get(state) === held) locks.delete(state);
  }
}

const addHistory = (draft, ...messages) => {
  draft.history = [...draft.history,...messages].slice(-10);
};

async function saveWork(state,draft,previous = null) {
  const keep=new Set([draft.rendered?.url,draft.exported?.url,draft.project.referenceSource,
    draft.trial?.original?.url,draft.trial?.rendered?.url]);
  const oldFiles = [...new Map([previous?.rendered,previous?.exported,previous?.trial?.original,previous?.trial?.rendered]
    .filter(value=>value && !keep.has(value.url) && value.url!==previous?.project.referenceSource)
    .map(value=>[value.url,value])).values()];
  const oldPaths=oldFiles.map(file=>draft.files.get(file.url.slice(6))?.path).filter(Boolean);
  for (const file of oldFiles) draft.files.delete(file.url.slice(6));
  await saveDraft(draft);
  if (!previous) await activate(state.home,draft.draftId);
  if (!previous || state.draftId === draft.draftId) {
    const {config,...saved} = draft;
    Object.assign(state,saved);
  }
  await Promise.allSettled(oldPaths.map(path=>rm(path,{force:true})));
}

const findDraft = async (state,id) => state.draftId === id ? state : loadDraft(state.home,id);

function startWorker(state,id) {
  if (!id) return;
  const running = workers.get(state) ?? new Set();
  workers.set(state,running);
  if (running.has(id)) return;
  running.add(id);
  setImmediate(async () => {
    try {
      while (true) {
        const task = await locked(state,async () => {
          const current = await findDraft(state,id);
          // Resume an interrupted render using the saved request.
          if (current?.trial && current.jobs.some(job=>job.id===current.trial.jobId && job.status==='preview')) {
            current.trial = null;
            for (const job of current.jobs) if (job.status==='preview') job.status='queued';
          }
          const next = nextJob(current);
          if (!next || !state.config?.edit) return null;
          const draft = copyDraft(current);
          const job = draft.jobs.find(item => item.id === next.id);
          job.status = 'running';
          await saveWork(state,draft,current);
          return {draft,job,config:state.config};
        });
        if (!task) return;
        const {draft,job,config} = task;
        const controller = new AbortController();
        if (!cancellations.has(state)) cancellations.set(state,new Map());
        cancellations.get(state).set(job.id,controller);
        const valid = async () => {
          const current = await findDraft(state,id);
          const latest = current?.jobs.find(item=>item.id===job.id);
          return latest?.revision===job.revision && working(latest) ? current : null;
        };
        try {
          const base = job.revisionBase?.base ?? draft.project;
          const source = job.revisionBase?.project ?? draft.project;
          const outcome = await proposeEdit(config,source,draft.assets,job,draft.history,controller.signal);
          if (outcome.project) await resolveBeatMarkers(outcome.project,draft.assets,readBeatAudio);
          const trial = await locked(state,async () => {
            const current = await valid();
            if (!current) return null;
            const next = copyDraft(current);
            const active = next.jobs.find(item=>item.id===job.id);
            if (outcome.question) {
              active.status='question';
              active.question=outcome.question;
              await saveWork(state,next,current);
              return null;
            }
            if (same(source,outcome.project) && !job.revisionBase) {
              active.status='done';
              addHistory(next,{role:'user',content:job.text},{role:'assistant',content:outcome.answer});
              await saveWork(state,next,current);
              return null;
            }
            next.trial = makeTrial(base,outcome.project,outcome.operations,job.id,job.revisionBase?.version ?? draft.version);
            active.status='preview';
            await saveWork(state,next,current);
            return structuredClone(next.trial);
          });
          if (!trial) continue;
          const renderDraft = {...draft,project:trial.project,rendered:null,exported:null};
          const rendered = trial.project.shots.length ? await renderVideo(renderDraft) : null;
          let original;
          if (same(trial.base,draft.project) && draft.rendered?.version===draft.version) original=draft.rendered;
          else if (trial.base.shots.length && (trial.base.referenceSource || trial.base.shots.every(shot=>shot.asset))) {
            try { original=await renderVideo({...renderDraft,project:trial.base,rendered:null}); } catch {}
          }
          await locked(state,async () => {
            const current = await valid();
            if (!current || current.trial?.id!==trial.id) return;
            const next=copyDraft(current);
            for (const [name,file] of renderDraft.files) if (!next.files.has(name)) next.files.set(name,file);
            next.trial={...trial,rendered,original};
            const active=next.jobs.find(item=>item.id===job.id);
            active.status='ready';
            active.revisionBase=null;
            addHistory(next,{role:'user',content:job.text},{role:'assistant',content:'试剪完成，等待你预览。'});
            await saveWork(state,next,current);
          });
        } catch (error) {
          await locked(state,async () => {
            const current=await valid();
            if (!current) return;
            const next=copyDraft(current);
            const active=next.jobs.find(item=>item.id===job.id);
            active.status='failed';
            active.error=error.message;
            next.trial=null;
            await saveWork(state,next,current);
          });
        } finally {
          cancellations.get(state)?.delete(job.id);
        }
      }
    } catch (error) {
      console.error('无法保存剪辑任务',error.message);
    } finally {
      running.delete(id);
      const current=await findDraft(state,id).catch(()=>null);
      if (nextJob(current)?.status==='queued' && state.config?.edit) startWorker(state,id);
    }
  });
}

async function queueAction(state,path,data) {
  const {id,draftId,action,text} = data;
  if (typeof id !== 'string' || !/^[a-f0-9]{32}$/.test(id)) throw failure('无效的剪辑指令。');
  if (!draftId || draftId !== state.draftId) throw failure('当前草稿已切换，请刷新后再试。',409);
  const index = state.jobs.findIndex(job => job.id === id);
  if (path === '/api/chat' && index >= 0) return;
  const draft = copyDraft(state);
  if (path === '/api/chat') {
    if (!state.config?.edit) throw failure('请先在右上角配置支持工具调用的编辑模型。');
    if (draft.jobs.filter(outstanding).length >= 30) throw failure('已有 30 条剪辑指令，请等待队列处理。',409);
    checkShotScope(draft.project,data.targetId);
    draft.jobs.push({id,targetId:data.targetId,text:promptOf(text),status:'queued',revision:0});
  } else {
    try { updateJob(draft,draft.jobs[index],data); }
    catch (error) { throw failure(error.message,409); }
  }
  const recent = new Set(draft.jobs.filter(job => !outstanding(job)).slice(-100).map(job => job.id));
  draft.jobs = draft.jobs.filter(job => outstanding(job) || recent.has(job.id));
  await saveWork(state,draft,state);
  if (action === 'cancel') cancellations.get(state)?.get(id)?.abort();
  startWorker(state,draftId);
}

const mutate = {
  async '/api/draft/leave'(_req,state) {
    await activate(state.home,null);
    Object.assign(state,emptyDraft(root));
  },
  async '/api/draft/open'(req,state) {
    const {id} = await body(req);
    const draft = await loadDraft(state.home,id);
    if (!draft || draft.deletedAt) throw failure('找不到这份草稿。',404);
    await activate(state.home,id);
    Object.assign(state,draft);
    startWorker(state,id);
  },
  async '/api/draft/name'(req,state) {
    const {name,id=state.draftId} = await body(req);
    if (typeof name !== 'string' || !name.trim() || [...name.trim()].length > 60) throw failure('草稿名称需为 1 至 60 个字。');
    const draft = await findDraft(state,id);
    if (!draft || !draft.draftId || draft.deletedAt) throw failure('找不到这份草稿。',404);
    const renamed = copyDraft(draft);
    renamed.draftName = name.trim();
    await saveWork(state,renamed,draft);
  },
  async '/api/draft/delete'(req,state) {
    const {id} = await body(req);
    const draft = await findDraft(state,id);
    if (!draft || draft.deletedAt) throw failure('找不到这份草稿。',404);
    if (draft.jobs.some(working)) throw failure('请先打断这份草稿的剪辑任务，再删除。',409);
    const deleted = copyDraft(draft);
    deleted.deletedAt = new Date().toISOString();
    await saveDraft(deleted);
    if (state.draftId === id) {
      await activate(state.home,null);
      Object.assign(state,emptyDraft(root));
    }
    const {jobs} = referenceQueues.get(state);
    if (jobs.some(job => job.draftId === id)) await storeReferences(state,jobs.filter(job => job.draftId !== id));
  },
  async '/api/draft/restore'(req,state) {
    const {id} = await body(req);
    const draft = await loadDraft(state.home,id);
    if (!draft?.deletedAt) throw failure('这份草稿不在最近删除。',404);
    draft.deletedAt = null;
    await saveDraft(draft);
    startWorker(state,id);
  },
  async '/api/draft/purge'(req,state) {
    const {id} = await body(req);
    const draft = await loadDraft(state.home,id);
    if (!draft?.deletedAt) throw failure('这份草稿不在最近删除。',404);
    await removeDraft(state.home,id);
  },
  async '/api/config'(req,state) {
    state.config = configuration(await body(req),state.config);
    for (const {id} of await listDrafts(state.home)) startWorker(state,id);
    return {message:'模型设置已保存到当前会话。'};
  },
  async '/api/models'(req,state) {
    return {models:await listModels(await body(req),state.config)};
  },
  async '/api/test'(req,state) {
    const data = await body(req);
    const config = data.endpoint === undefined ? state.config : configuration(data,state.config);
    if (data.kind === 'vision') {
      if (!config?.vision) throw failure('请先选择视觉模型。');
      const test = await readFile(new URL('../studio-media/portrait.jpg',import.meta.url));
      await labelFrames(config,[test]);
      return {message:'视觉模型已成功识别测试图。'};
    }
    return {message:await testEditModel(config)};
  },
  async '/api/templates'(_req,state) {
    const templates=await loadSavedTemplates(state.home);
    return {templates:templates.map(({id,name,slots,duration,cover})=>({id,name,slots,duration,cover,titles:0,source:'reference'}))};
  },
  async '/api/template/save'(req,state) {
    const {draftId,version}=await body(req);
    if (state.draftId!==draftId || state.version!==version) throw failure('草稿已更新。',409);
    const rendered=await renderVideo(state);
    const source=state.files.get(rendered.url.slice(6));
    const id=randomUUID();
    const directory=join(state.home,'saved-templates');
    await mkdir(directory,{recursive:true});
    const path=join(directory,id+'.mp4');
    const coverPath=join(directory,id+'.jpg');
    await copyFile(source.path,path);
    try {
      await thumbnail(path,0,coverPath);
      const templates=await loadSavedTemplates(state.home);
      await saveSavedTemplates(state.home,[{id,name:state.draftName,slots:state.project.shots.length,
        duration:state.project.sourceDuration ?? state.project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000,
        cover:'/template-cover/'+id},...templates]);
    } catch (error) {await Promise.all([rm(path,{force:true}),rm(coverPath,{force:true})]);throw error;}
    return {message:'模板已保存。'};
  },
  async '/api/template/select'(req,state) {
    const {id} = await body(req);
    const saved=(await loadSavedTemplates(state.home)).find(template=>template.id===id);
    if (!saved || !uuid.test(id)) throw failure('请从模板库选择一个可用模板。');
    const prefix=randomUUID();
    const path=join(state.dir,prefix);
    await copyFile(join(state.home,'saved-templates',id+'.mp4'),path);
    state.draftName=saved.name;
    return createReference(state,{path,prefix});
  },
  async '/api/reference/upload'(req,state) { return createReference(state,await receiveReference(req,state,false)); },
  async '/api/reference/link'(req,state) { return createReference(state,await receiveReference(req,state,true)); },
  async '/api/upload'(req,state,url) {
    const asset = await assetFrom(req,state,(url.searchParams.get('name') || '未命名素材').slice(0,150));
    return {assetId:asset.id};
  },
  async '/api/fill'(req,state,url) { await saveShotMedia(req,state,url); },
  async '/api/fill/batch'(req,state,url) { await saveShotMedia(req,state,url); },
  async '/api/fill/swap'(req,state,url) { await saveShotMedia(req,state,url); },
  async '/api/fill/crop'(req,state,url) { await saveShotMedia(req,state,url); },
  async '/api/fill/compose'(req,state,url) { await saveShotMedia(req,state,url); },
  async '/api/template/text'(req,state) {
    const {id,text} = await body(req);
    const next = replaceTemplateText(state.project,id,text);
    if (next.titles.find(title => title.id === id).text !== state.project.titles.find(title => title.id === id).text) commit(state,next);
  },
  async '/api/replacement'(req,state) {
    const {id,decision} = await body(req);
    const pending = state.replacement;
    if (!pending || pending.id !== id) throw failure('这份替换方案已失效，请重新发送指令。',409);
    if (!['apply','discard'].includes(decision)) throw failure('请选择应用或取消替换。');
    if (decision === 'apply') commit(state,pending.draft);
    state.replacement = null;
    const message = decision === 'apply' ? '已替换 ' + (pending.slots.length + pending.titles.length) + ' 个位置。' : '已取消这次替换。';
    const job = state.jobs.find(item => item.id === pending.jobId);
    if (job) {
      job.status = decision === 'apply' ? 'preview' : 'done';
      if (decision === 'apply') job.message = message;
    }
    if (job?.status !== 'preview') addHistory(state,{role:'assistant',content:message});
    return {message};
  },
  async '/api/manual'(req,state) {
    const {draftId,version,name,args}=await body(req);
    if (draftId!==state.draftId || version!==state.version) throw failure('草稿已更新。',409);
    if (state.project.template || state.project.reference) throw failure('参考模板仅支持保留原布局的替换与裁剪。');
    if (!['edit_shot','split_shot','duplicate_shot','remove_shot','set_picture_in_picture','set_music','detach_audio','edit_audio'].includes(name)) throw failure('无效的编辑操作。');
    if (name === 'set_cutout' || args?.person_cutout!==undefined || args?.smart_crop!==undefined) throw failure('这项视觉工具仅支持 iOS 独立版。');
    const next=applyTools(state.project,state.assets,[{type:'function',function:{name,arguments:JSON.stringify(args)}}]);
    commit(state,await resolveBeatMarkers(next,state.assets,readBeatAudio));
  },
  async '/api/trial'(req,state) {
    const data=await body(req);
    if (data.draftId!==state.draftId) throw failure('草稿已切换。',409);
    trialDecision(state,data,commit);
  },
  async '/api/undo'(_req,state) {
    if (!state.undo.length) throw failure('没有可撤销的修改。');
    state.replacement = null;
    state.project = state.undo.pop();
    state.version++;
    state.history = [];
    return {message:'已撤销上一步。'};
  },
  async '/api/render'(req,state) { return renderVideo(state,await body(req)); },
  async '/api/export/settings'(req,state) {
    state.exportSettings = exportSettings(await body(req),canEnhance);
  },
  async '/api/export'(req,state) {
    const data = await body(req);
    state.exportSettings = exportSettings(data.settings,canEnhance);
    return renderVideo(state,data,state.exportSettings);
  }
};

const server = createServer(async (req,res) => {
  try {
    const host = new URL('http://' + req.headers.host).hostname;
    if (!hostnames.has(host)) throw failure('请使用启动时显示的地址。',403);
    res.setHeader('X-Content-Type-Options','nosniff');
    res.setHeader('Content-Security-Policy',"default-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; form-action 'self'; frame-ancestors 'self'; base-uri 'none'");
    const url = new URL(req.url,'http://' + req.headers.host);
    const path = url.pathname;
    const staticFile = staticFiles.get(path);
    const get = req.method === 'GET' || req.method === 'HEAD';
    if (get && staticFile) {
      if (path === '/') await session(req,res,true);
      return await serve(req,res,new URL(staticFile[0],import.meta.url),staticFile[1] + '; charset=utf-8');
    }
    if (get && path.startsWith('/template-cover/')) {
      const {home}=await session(req,res,false);
      const id=path.slice('/template-cover/'.length);
      if (!uuid.test(id) || !(await loadSavedTemplates(home)).some(template=>template.id===id)) throw failure('模板封面不存在。',404);
      return await serve(req,res,join(home,'saved-templates',id+'.jpg'),'image/jpeg');
    }
    if (get && (path.startsWith('/file/') || path.startsWith('/draft-file/'))) {
      const state = await session(req,res,false);
      const [,kind,first,name] = path.split('/');
      const draft = kind === 'draft-file' ? await loadDraft(state.home,first) : state;
      const file = draft?.files.get(kind === 'draft-file' ? name : first);
      if (!file || (kind === 'draft-file' && file.type !== 'image/jpeg')) throw failure('此文件已不可用。',404);
      return await serve(req,res,file.path,file.type,url.searchParams.has('download'));
    }
    if (req.headers['x-concat'] !== '1' ||
        (req.headers.origin && req.headers.origin !== url.origin)) throw failure('请在 Concat 页面中操作。',403);
    if (req.method === 'GET' && path === '/api/state') return json(res,snapshot(await session(req,res,true)));
    if (req.method === 'GET' && path === '/api/edit-jobs') {
      const state=await session(req,res,false);
      const rows=await listDrafts(state.home);
      const editJobs=(await Promise.all(rows.map(async row=>{
        const draft=state.draftId===row.id ? state : await loadDraft(state.home,row.id);
        return jobList(draft?.jobs ?? []).map(job=>({id:job.id,draftId:row.id,name:row.name,status:job.status,kind:'edit',
          progress:job.error ?? taskLabels[job.status],cover:row.cover}));
      }))).flat();
      return json(res,{editJobs});
    }
    if (req.method === 'GET' && path === '/api/drafts') {
      const {home} = await session(req,res,false);
      return json(res,{drafts:(await listDrafts(home,true)).filter(draft=>draft.count>0)});
    }
    const isQueue = path === '/api/chat' || path === '/api/chat/queue';
    if (req.method !== 'POST' || (!isQueue && !Object.hasOwn(mutate,path))) throw failure('找不到此操作。',404);
    const state = await session(req,res,false);
    if (url.searchParams.get('queue') === '1' && ['/api/reference/upload','/api/reference/link'].includes(path)) {
      const name = url.searchParams.get('name')?.trim().slice(0,60);
      return json(res,await queueReference(req,state,path === '/api/reference/link',name),202);
    }
    if (isQueue) {
      const data = await body(req);
      return await locked(state,async () => {
        await queueAction(state,path,data);
        json(res,{state:snapshot(state)},path === '/api/chat' ? 202 : 200);
      });
    }
    await locked(state,async () => {
      let result;
      if (savedOperations.has(path)) {
        const newWork = !state.draftId || (state.project.shots.length > 0 &&
          ['/api/template/select','/api/reference/upload','/api/reference/link'].includes(path));
        if (!newWork && !['/api/draft/name','/api/export/settings','/api/trial','/api/manual','/api/template/save'].includes(path)) {
          if (state.replacement && !['/api/replacement','/api/render','/api/export'].includes(path)) {
            throw failure('请先应用或取消待确认的替换。',409);
          }
        }
        const draft = newWork ? await prepareDraft(state) : copyDraft(state);
        try {
          result = await mutate[path](req,draft,url);
          await saveWork(state,draft,newWork ? null : state);
          if (path === '/api/replacement' || path === '/api/trial') startWorker(state,draft.draftId);
        } catch (error) {
          if (newWork) await removeDraft(state.home,draft.draftId).catch(() => {});
          throw error;
        }
      } else {
        result = await mutate[path](req,state,url);
      }
      json(res,{...result,state:snapshot(state)});
    });
  } catch (error) {
    if (res.headersSent || res.destroyed) return;
    const message = /[一-龥]/.test(error.message) ? error.message : '操作失败，请检查文件格式或模型设置后重试。';
    const action = error.action === 'open-xiaohongshu' ? {action:error.action,noteURL:error.noteURL} : {};
    json(res,{error:message,...action},error.status || 400);
  }
});
server.requestTimeout = 240000;
server.listen(port,bind,() => {
  const address = server.address();
  console.log('Nous Cut  http://' + (bind === '0.0.0.0' ? '127.0.0.1' : bind) + ':' + address.port);
  if (bind === '0.0.0.0') {
    for (const host of hostnames) {
      if (!['localhost','127.0.0.1','[::1]',bind].includes(host)) console.log('局域网  http://' + host + ':' + port);
    }
  }
});
for (const signal of ['SIGINT','SIGTERM']) {
  process.once(signal,() => server.close(async () => { await rm(root,{recursive:true,force:true}); process.exit(0); }));
}
