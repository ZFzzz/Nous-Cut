import { constants } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { cp, mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { blankProject } from './project.mjs';

export const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const missing = error => error.code === 'ENOENT';

async function readJSON(path, fallback) {
  try { return JSON.parse(await readFile(path,'utf8')); }
  catch (error) { if (missing(error)) return fallback; throw error; }
}

async function saveJSON(path, data) {
  const temp = path + '.' + randomUUID();
  try {
    await writeFile(temp,JSON.stringify(data),{mode:0o600,flag:'wx',flush:true});
    await rename(temp,path);
  } finally { await rm(temp,{force:true}).catch(() => {}); }
}

export function emptyDraft(dir) {
  return {
    dir,draftId:null,draftName:'',updatedAt:null,deletedAt:null,exportSettings:null,exported:null,
    project:blankProject(),files:new Map(),assets:new Map(),templates:new Map(),
    undo:[],history:[],jobs:[],version:0,replacement:null,trial:null,rendered:null
  };
}

function stored(state) {
  const pathOf = path => basename(path);
  return {
    format:1,name:state.draftName,updatedAt:state.updatedAt,deletedAt:state.deletedAt,exportSettings:state.exportSettings,
    project:state.project,version:state.version,undo:state.undo,history:state.history,jobs:state.jobs,
    replacement:state.replacement,trial:state.trial,rendered:state.rendered,exported:state.exported,
    assets:[...state.assets].map(([id,asset]) => [id,{...asset,path:pathOf(asset.path)}]),
    files:[...state.files].map(([name,file]) => [name,{...file,path:pathOf(file.path)}]),
    templates:[...state.templates].filter(([,item]) => item.path.startsWith(state.dir + '/'))
      .map(([id,item]) => [id,{...item,path:pathOf(item.path)}])
  };
}

export async function loadDraft(home, id) {
  if (!uuid.test(id)) return null;
  const dir = join(home,id);
  const saved = await readJSON(join(dir,'draft.json'),null);
  if (!saved || saved.format !== 1) return null;
  const paths = values => new Map(values.map(([id,value]) => [id,{...value,path:join(dir,basename(value.path))}]));
  return {...emptyDraft(dir),draftId:id,draftName:saved.name,updatedAt:saved.updatedAt,deletedAt:saved.deletedAt ?? null,project:saved.project,
    version:saved.version,undo:saved.undo,history:saved.history ?? [],jobs:saved.jobs ?? [],
    replacement:saved.replacement,trial:saved.trial ?? null,rendered:saved.rendered,exported:saved.exported,
    exportSettings:saved.exportSettings,assets:paths(saved.assets),files:paths(saved.files),templates:paths(saved.templates)};
}

export async function activeDraft(home) {
  const value = await readJSON(join(home,'active.json'),null);
  const draft = value?.id ? await loadDraft(home,value.id) : null;
  return draft?.deletedAt ? null : draft;
}

export function activate(home, id) {
  return saveJSON(join(home,'active.json'),{id});
}

export const loadSavedTemplates = home => readJSON(join(home,'templates.json'),[]);
export const saveSavedTemplates = (home,templates) => saveJSON(join(home,'templates.json'),templates);

export const loadReferenceJobs = home => readJSON(join(home,'references.json'),[]);
export const saveReferenceJobs = (home,jobs) => saveJSON(join(home,'references.json'),jobs);

export async function listDrafts(home, includeDeleted = false) {
  const entries = await readdir(home,{withFileTypes:true}).catch(error => { if (missing(error)) return []; throw error; });
  const rows = await Promise.all(entries.filter(entry => entry.isDirectory() && uuid.test(entry.name)).map(async ({name:id}) => {
    const saved = await readJSON(join(home,id,'draft.json'),null);
    if (!saved || saved.format !== 1 || (saved.deletedAt && !includeDeleted)) return null;
    const {project} = saved;
    const covers = new Map(saved.assets.map(([asset,info]) => [asset,info.cover]));
    const cover = project.shots.map(shot => covers.get(shot.asset) ?? shot.cover).find(Boolean) ||
      saved.assets.map(([,asset]) => asset.cover).find(Boolean);
    return {id,name:saved.name,updatedAt:saved.updatedAt,cover:cover?.replace('/file/','/draft-file/' + id + '/'),
      count:project.shots.length,filled:project.shots.filter(shot => shot.asset).length,deletedAt:saved.deletedAt ?? null,
      duration:project.sourceDuration ?? project.shots.reduce((sum,shot)=>sum+shot.duration,0)/1000,exported:saved.exported?.version===saved.version};
  }));
  return rows.filter(Boolean).sort((a,b) => b.updatedAt.localeCompare(a.updatedAt));
}

export async function saveDraft(state) {
  const changed = new Date().toISOString();
  const document = {...stored(state),updatedAt:changed};
  await saveJSON(join(state.dir,'draft.json'),document);
  state.updatedAt = changed;
}

export async function copyTemplate(state, id, template) {
  const path = join(state.dir,'template-' + id);
  await cp(template.path,path,{recursive:true,errorOnExist:true,force:false,verbatimSymlinks:true,mode:constants.COPYFILE_FICLONE});
  return {...template,path};
}

export async function removeDraft(home,id) {
  await rm(join(home,id),{recursive:true,force:true});
}

export async function prepareDraft(state) {
  const draftId = randomUUID();
  const dir = join(state.home,draftId);
  await mkdir(dir,{mode:0o700});
  return {...state,...emptyDraft(dir),draftId,
    templates:new Map(state.templates),draftName:'新作品'};
}
