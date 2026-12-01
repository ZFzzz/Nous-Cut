import assert from 'node:assert/strict';
import {test} from 'node:test';
import {applyTools,checkShotScope,fill,modelProject} from '../../ai/project.mjs';
import {planEdit} from '../../ai/model.mjs';

const id = value => value.repeat(32);
const draft = value => ({id:id(value),name:value,updatedAt:'2026-11-27T00:00:00.000Z',
  project:{canvas:{width:720,height:1280},shots:[{id:'shot-'+value,asset:'photo',duration:1000,offset:0}]},
  assets:[{id:'photo',kind:'image'}],jobs:[],undo:[],history:[],version:0});
async function fixture(items,manifest,options = {}) {
  let saved = manifest ?? {format:1,active:items[0]?.id,drafts:items,referenceTemplates:[],referenceJobs:[]};
  let failSave = false,failFiles = false,live;
  const removed = [];
  globalThis.window = globalThis;
  globalThis.nousCutNative = {postMessage:async body => {
    if (body.operation === 'load') { live = structuredClone(saved); return {library:live,config:options.config,capabilities:options.capabilities}; }
    if (body.operation === 'save') {
      if (failSave) throw new Error('disk full');
      saved = structuredClone(body.library); return null;
    }
    if (body.operation === 'deleteFiles') {
      if (failFiles) throw new Error('file busy');
      removed.push(body.draftId); return null;
    }
    if (options.handle) return options.handle(body);
    throw new Error('Unexpected operation '+body.operation);
  }};
  await import('../Standalone/local.mjs?case='+Math.random());
  const api = globalThis.nousCutLocal.api;
  await api('state');
  return {api,saved:()=>saved,live:()=>live,removed,failSave:value=>{failSave=value;},failFiles:value=>{failFiles=value;}};
}

test('saving configuration and refreshing models proceed while an old model list is pending',async()=>{
  let releaseOld,started,timeout;
  const oldResponse=new Promise(resolve=>{releaseOld=resolve;});
  const oldStarted=new Promise(resolve=>{started=resolve;});
  const requests=[],saved=[];
  const endpoint='https://models.test/v1';
  const f=await fixture([],undefined,{
    config:{url:endpoint+'/chat/completions',key:'saved-before',edit:'original'},
    handle:async body=>{
      if(body.operation==='setConfig') { saved.push(body.config);return null; }
      if(body.operation==='provider') {
        requests.push(body);
        const first=requests.length===1;
        if(first) { started();await oldResponse; }
        return {status:200,body:JSON.stringify({data:[{id:first?'old-model':'new-model'}]})};
      }
      throw new Error('Unexpected operation '+body.operation);
    }
  });
  const oldModels=f.api('models',{endpoint,key:''});
  await oldStarted;
  const saving=f.api('config',{endpoint,key:'saved-after',edit:'manual-model',vision:''});
  try {
    const configured=await Promise.race([
      saving,
      new Promise((_,reject)=>{timeout=setTimeout(()=>reject(new Error('Saving waited for the old model list')),1000);})
    ]);
    clearTimeout(timeout);
    assert.equal(configured.state.config.edit,'manual-model');
    assert.equal(saved[0].key,'saved-after');
    const refreshed=await f.api('models',{endpoint,key:''});
    assert.deepEqual(refreshed.models,['new-model']);
    assert.equal(requests[0].headers.authorization,'Bearer saved-before');
    assert.equal(requests[1].headers.authorization,'Bearer saved-after');
  } finally {
    clearTimeout(timeout);
    releaseOld();
    await saving;
  }
  assert.deepEqual((await oldModels).models,['old-model']);
  assert.equal((await f.api('state')).config.edit,'manual-model');
});

test('batch deletion, restore and purge preserve drafts and clean every selected folder',async()=>{
  const f = await fixture([draft('a'),draft('b'),draft('c')]);
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'delete'});
  assert.equal(f.saved().active,null);
  assert.equal(f.saved().drafts.filter(item=>item.deletedAt).length,2);
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'restore'});
  assert.ok(f.saved().drafts.every(item=>!item.deletedAt));
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'delete'});
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'purge'});
  assert.deepEqual(f.saved().drafts.map(item=>item.id),[id('c')]);
  assert.deepEqual(f.removed,[id('a'),id('b')]);
  assert.deepEqual(f.saved().fileCleanup,[]);
});

async function waitForState(api,ready) {
  for (let attempt = 0;attempt < 200;attempt++) {
    const state = await api('state');
    if (ready(state)) return state;
    await new Promise(resolve=>setTimeout(resolve,10));
  }
  throw new Error('Native editing worker did not reach the expected state.');
}

test('migrated trials restore previews without calling the model and remain actionable',async()=>{
  const makeDraft = status => {
    const item = draft('a');
    const proposed = structuredClone(item.project);
    proposed.shots[0].duration = 2000;
    item.jobs = [{id:'migrated-job',status,revision:0}];
    item.trial = {id:'migrated-trial',jobId:'migrated-job',base:structuredClone(item.project),
      project:proposed,operations:['trimClip'],baseVersion:0,rendered:null,original:null,needsRender:true};
    return item;
  };
  let release,started;
  const pending = new Promise(resolve=>{release=resolve;});
  const rendering = new Promise(resolve=>{started=resolve;});
  let calls = 0, requestId, stage = '排队等待处理素材';
  const f = await fixture([makeDraft('preview')],undefined,{
    handle:async body=>{
      if (body.operation === 'trialRenderProgress') return {[requestId]:stage};
      assert.equal(body.operation,'render');
      assert.equal(body.reportTrialProgress,true);
      requestId = body.requestId;
      calls++;
      if (calls === 1) { started(); await pending; }
      return {url:'nous-cut://test/restored-'+calls+'.mp4'};
    }
  });
  await rendering;
  const waiting = await f.api('state');
  assert.equal(waiting.jobs[0].status,'ready');
  assert.equal(waiting.trial.rendering,true);
  assert.equal(waiting.trial.needsRender,true);
  assert.equal(waiting.jobs[0].engineProgress,'排队等待处理素材');
  assert.equal(waiting.editJobs[0].progress,'排队等待处理素材');
  assert.match(waiting.trial.error,/正在重新生成/);
  await assert.rejects(f.api('trial',{draftId:id('a'),id:'migrated-trial',decision:'apply'}),/请先生成试剪预览/);
  stage = '正在合成试剪画面';
  assert.equal((await f.api('state')).jobs[0].engineProgress,stage);
  release();
  const ready = await waitForState(f.api,state=>Boolean(state.trial?.url));
  assert.equal(calls,1);
  assert.equal(ready.jobs[0].engineProgress,undefined);
  assert.equal(ready.editJobs[0].progress,'试剪完成 · 待预览');
  assert.equal(ready.trial.rendering,false);
  assert.equal(ready.trial.needsRender,false);
  assert.deepEqual(ready.trial.operations,['trimClip']);
  assert.equal(f.saved().drafts[0].trial.needsRender,undefined);
  await f.api('trial',{draftId:id('a'),id:'migrated-trial',decision:'apply'});
  assert.equal(f.saved().drafts[0].project.shots[0].duration,2000);

  const failed = await fixture([makeDraft('ready')],undefined,{
    handle:body=>{ assert.equal(body.operation,'render'); throw new Error('render failed'); }
  });
  const state = await waitForState(failed.api,value=>value.trial?.error?.includes('失败'));
  assert.equal(state.jobs[0].status,'ready');
  assert.equal(state.trial.rendering,false);
  assert.equal(state.trial.needsRender,true);
  assert.equal(failed.saved().drafts[0].trial.needsRender,true);
  await failed.api('trial',{draftId:id('a'),id:'migrated-trial',decision:'discard'});
  assert.equal(failed.saved().drafts[0].trial,null);

  let finishRender,renderStarted;
  const renderPending = new Promise(resolve=>{finishRender=resolve;});
  const renderBegan = new Promise(resolve=>{renderStarted=resolve;});
  const canceled = [];
  let renderCount = 0;
  const discarded = await fixture([makeDraft('ready')],undefined,{
    handle:async body=>{
      if (body.operation === 'cancelRequest') { canceled.push(body.requestId); return null; }
      assert.equal(body.operation,'render');
      renderCount++;
      renderStarted();
      await renderPending;
      return {url:'nous-cut://test/late.mp4'};
    }
  });
  await renderBegan;
  await discarded.api('trial',{draftId:id('a'),id:'migrated-trial',decision:'discard'});
  assert.equal(canceled.length,1);
  finishRender();
  await new Promise(resolve=>setTimeout(resolve,20));
  assert.equal(renderCount,1);
  assert.equal((await discarded.api('state')).trial,null);
  assert.equal(discarded.saved().drafts[0].trial,null);
});

test('native chat asks for a selected photo cutout before opening Concat or calling the provider',async()=>{
  const item=draft('a');
  const source={...item.assets[0],file:id('b')+'.png'};
  item.assets=[source];
  const path='/draft/'+source.file;
  item.project.concat={document:{},links:{'shot-a':'clip-a'},mediaPaths:[{id:source.id,path}],
    view:{activeTimelineId:'timeline',media:[{id:'media',path}],
      timelines:[{id:'timeline',clips:[{id:'clip-a',kind:'image',mediaId:'media'}]}]}};
  const operations=[];
  const f=await fixture([item],undefined,{
    config:{url:'https://example.com/chat/completions',edit:'mock'},
    capabilities:{concat:{}},
    handle:body=>{operations.push(body.operation);throw new Error('Unexpected operation '+body.operation);}
  });
  await f.api('chat',{draftId:item.id,id:'cutout-job',targetId:'shot-a',text:'抠图'});
  const state=await waitForState(f.api,value=>['question','failed'].includes(value.jobs[0]?.status));
  assert.equal(state.jobs[0].status,'question',state.jobs[0].error);
  assert.deepEqual(state.jobs[0].question.visualTarget,{clipId:'shot-a',purpose:'cutout',sourceAssetId:'photo',quality:'refined'});
  assert.deepEqual(operations,[]);
});

test('native conversation asks, renders cutout as a trial, applies and undoes through public routes',async()=>{
  const requests = [],renders = [];
  const f = await fixture([draft('a')],undefined,{
    config:{url:'https://example.com/chat/completions',edit:'mock'},
    handle:body=>{
      if (body.operation === 'provider') {
        const request = JSON.parse(body.body);
        requests.push(request);
        const action = requests.length === 1 ?
          {name:'ask_user',arguments:JSON.stringify({question:'要保留哪个主体？',options:[{label:'人物',shot_id:'shot-a'}]})} :
          {name:'set_cutout',arguments:JSON.stringify({shot_id:'shot-a',mode:'person'})};
        return {status:200,body:JSON.stringify({choices:[{message:{tool_calls:[{type:'function',function:action}]}}]})};
      }
      if (body.operation === 'render') {
        renders.push(structuredClone(body.project));
        return {url:'nous-cut://test/trial-'+renders.length+'.mp4'};
      }
      throw new Error('Unexpected operation '+body.operation);
    }
  });
  await f.api('chat',{draftId:id('a'),id:'cutout-job',targetId:'shot-a',text:'把这段的主体抠出来'});
  const question = await waitForState(f.api,state=>state.jobs[0]?.status==='question');
  assert.equal(question.project.shots[0].cutout,undefined);
  assert.equal(renders.length,0);
  await f.api('chat/queue',{draftId:id('a'),id:'cutout-job',revision:question.jobs[0].revision,action:'answer',optionId:'1'});
  const ready = await waitForState(f.api,state=>state.jobs[0]?.status==='ready');
  assert.equal(ready.project.shots[0].cutout,undefined);
  assert.ok(ready.trial.url);
  assert.equal(renders[0].shots[0].cutout.mode,'person');
  assert.ok(requests.every(request=>request.tools.some(tool=>tool.function.name==='set_cutout')));
  assert.match(JSON.parse(requests[1].messages.at(-1).content).request,/用户回答：人物/);
  const applied = await f.api('trial',{draftId:id('a'),id:ready.trial.id,decision:'apply'});
  assert.equal(applied.state.project.shots[0].cutout.mode,'person');
  assert.equal(applied.state.trial,null);
  assert.equal(f.saved().drafts[0].project.shots[0].cutout.mode,'person');
  const undone = await f.api('undo',{});
  assert.equal(undone.state.project.shots[0].cutout,undefined);
});

test('native cutout render failures preserve the draft and expose a retryable error',async()=>{
  const f = await fixture([draft('a')],undefined,{
    config:{url:'https://example.com/chat/completions',edit:'mock'},
    handle:body=>{
      if (body.operation === 'provider') return {status:200,body:JSON.stringify({choices:[{message:{tool_calls:[call({shot_id:'shot-a',mode:'person'})]}}]})};
      if (body.operation === 'render') throw new Error('这一帧没有识别到人物。');
      throw new Error('Unexpected operation '+body.operation);
    }
  });
  await f.api('chat',{draftId:id('a'),id:'failed-cutout',targetId:'shot-a',text:'抠出人物'});
  const failed = await waitForState(f.api,state=>state.jobs[0]?.status==='failed');
  assert.match(failed.jobs[0].error,/没有识别到人物/);
  assert.equal(failed.project.shots[0].cutout,undefined);
  assert.equal(failed.trial,null);
  assert.equal(failed.version,0);
});

test('invalid batch and failed storage leave all selected drafts intact',async()=>{
  const f = await fixture([draft('a'),draft('b')]);
  await assert.rejects(f.api('draft/batch',{ids:[id('a'),'unknown'],action:'delete'}));
  f.failSave(true);
  await assert.rejects(f.api('draft/batch',{ids:[id('a'),id('b')],action:'delete'}));
  const state = await f.api('state');
  const items = (await f.api('drafts')).drafts;
  assert.equal(state.draft.id,id('a'));
  assert.ok(items.every(item=>!item.deletedAt));
});

test('draft batch cancels running and queued jobs only after persistence and does not revive them',async()=>{
  const first = draft('a');
  const second = draft('b');
  first.jobs = [{id:'queued',status:'queued',text:'test',revision:0}];
  second.jobs = [{id:'running',status:'running',text:'test',revision:0}];
  const f = await fixture([first,second]);
  f.live().drafts[1].jobs[0].status = 'running';
  f.failSave(true);
  await assert.rejects(f.api('draft/batch',{ids:[id('a'),id('b')],action:'delete'}),/disk full/);
  let state=await f.api('state');
  assert.deepEqual(state.editJobs.map(job=>job.status),['queued','running']);
  assert.ok((await f.api('drafts')).drafts.every(item=>!item.deletedAt));
  f.failSave(false);
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'delete'});
  assert.ok(f.saved().drafts.every(item=>item.deletedAt && item.jobs[0].status==='canceled'));
  await f.api('draft/batch',{ids:[id('a'),id('b')],action:'restore'});
  state=await f.api('state');
  assert.equal(state.editJobs.length,0);
  assert.ok(f.saved().drafts.every(item=>item.jobs[0].status==='canceled'));
});

test('purge retains a durable file cleanup queue when media deletion fails',async()=>{
  const f = await fixture([draft('a')]);
  await f.api('draft/batch',{ids:[id('a')],action:'delete'});
  f.failFiles(true);
  await f.api('draft/batch',{ids:[id('a')],action:'purge'});
  assert.deepEqual(f.saved().drafts,[]);
  assert.deepEqual(f.saved().fileCleanup,[id('a')]);
  const relaunched = await fixture([],f.saved());
  assert.deepEqual(relaunched.removed,[id('a')]);
  assert.deepEqual(relaunched.saved().fileCleanup,[]);
});

test('normal native manual entry applies cutout, undo restores it, and legacy draft actions use batch persistence',async()=>{
  const f = await fixture([draft('a')]);
  const applied = await f.api('manual',{draftId:id('a'),version:0,name:'set_cutout',args:{shot_id:'shot-a',mode:'chroma',key_color:'#00ff00'}});
  assert.equal(applied.state.project.shots[0].cutout.mode,'chroma');
  assert.equal(applied.state.version,1);
  const undone = await f.api('undo',{});
  assert.equal(undone.state.project.shots[0].cutout,undefined);
  await f.api('draft/delete',{id:id('a')});
  await f.api('draft/restore',{id:id('a')});
  assert.ok(!(await f.api('draft/open',{id:id('a')})).state.draft.deletedAt);
});

const project = {canvas:{width:720,height:1280},shots:[{id:'one',asset:'photo',duration:1000,offset:0},{id:'two',asset:'photo',duration:1000,offset:0}]};
const assets = new Map([['photo',{id:'photo',kind:'image'}],['new',{id:'new',kind:'image'}]]);
const call = args => ({type:'function',function:{name:'set_cutout',arguments:JSON.stringify(args)}});
test('AI and manual cutout preserve scope and existing brush corrections',()=>{
  const before = structuredClone(project);
  const strokes = [{mode:'keep',size:6,points:[{x:20,y:30},{x:30,y:40}]}];
  const first = applyTools(project,assets,[call({shot_id:'one',mode:'person',strokes})]);
  const next = applyTools(first,assets,[call({shot_id:'one',mode:'person',feather:2})]);
  assert.equal(next.shots[0].cutout.feather,2);
  assert.equal(next.shots[0].cutout.strokes.length,1);
  assert.deepEqual(next.shots[1],before.shots[1]);
  assert.deepEqual(project,before);
  checkShotScope(project,'one',[call({shot_id:'one',mode:'person'})]);
  assert.throws(()=>checkShotScope(project,'one',[call({shot_id:'two',mode:'person'})]));
  assert.equal(modelProject(next).shots[0].cutout.brush_strokes,1);
  assert.equal(modelProject(next).shots[0].cutout.strokes,undefined);
  fill(next.shots[0],assets.get('new'));
  assert.equal(next.shots[0].cutout,undefined);
});

test('invalid chroma and brush data reject the whole edit without mutating the project',()=>{
  for (const settings of [{mode:'chroma'}, {mode:'chroma',key_color:'#00ff00',tolerance:NaN},
    {mode:'custom',strokes:[{mode:'keep',size:8,points:[{x:101,y:20}]}]}, {mode:'circle'}]) {
    assert.throws(()=>applyTools(project,assets,[call({shot_id:'one',...settings})]));
  }
  assert.equal(project.shots[0].cutout,undefined);
});

test('native AI exposes the dedicated cutout tool within selected-shot scope',async()=>{
  let request;
  globalThis.nousCutProviderFetch = async (_,options)=> {
    request = JSON.parse(options.body);
    return {ok:true,json:async()=>({choices:[{message:{tool_calls:[call({shot_id:'one',mode:'person'})]}}]})};
  };
  const result = await planEdit({url:'https://example.com/chat/completions',edit:'mock'},modelProject(project),[...assets.values()],
    '把选中素材的人物抠出来',[],'one');
  assert.ok(request.tools.some(item=>item.function.name==='set_cutout'));
  assert.equal(result.tool_calls[0].function.name,'set_cutout');
  assert.ok(request.messages.some(item=>item.content.includes('禁止用 circle')));
});

test('AI cutout choices reflect the current device capability',async()=>{
  globalThis.nousCutCapabilities = {subjectCutout:false};
  let request;
  globalThis.nousCutProviderFetch = async (_,options)=> {
    request = JSON.parse(options.body);
    return {ok:true,json:async()=>({choices:[{message:{tool_calls:[call({shot_id:'one',mode:'person'})]}}]})};
  };
  try {
    await planEdit({url:'https://example.com/chat/completions',edit:'mock'},modelProject(project),[...assets.values()],
      '抠出选中素材的人物',[],'one');
    const tool = request.tools.find(item=>item.function.name==='set_cutout');
    assert.deepEqual(tool.function.parameters.properties.mode.enum,['none','person','chroma']);
  } finally { globalThis.nousCutCapabilities = {}; }
});

test('imported timeline remains through undo and legacy empty undo entries are removed',async()=>{
  const item = draft('a');
  item.project.shots = [];
  item.undo = [];
  item.assets.push({id:'second',kind:'image'});
  const f = await fixture([item]);
  let result = await f.api('fill/compose',{draftId:item.id,version:0,assetIds:['photo']});
  assert.equal(result.state.undo,false);
  const shotId = result.state.project.shots[0].id;
  result = await f.api('manual',{draftId:item.id,version:1,name:'set_cutout',args:{shot_id:shotId,mode:'person'}});
  result = await f.api('fill/compose',{draftId:item.id,version:2,assetIds:['second']});
  assert.equal(result.state.project.shots.length,2);
  result = await f.api('undo',{});
  assert.equal(result.state.project.shots.length,2);
  assert.equal(result.state.project.shots[0].cutout,undefined);
  const legacy = structuredClone(f.saved());
  delete legacy.drafts[0].undoImportBaseline;
  legacy.drafts[0].undo = [{canvas:{width:720,height:1280},shots:[],music:null},
    {...legacy.drafts[0].project,shots:legacy.drafts[0].project.shots.slice(0,1)}];
  const reopened = await fixture([],legacy);
  assert.equal((await reopened.api('state')).undo,false);
  assert.equal((await reopened.api('undo',{})).state.project.shots.length,2);
});

test('task deletion persists before cancellation and rolls back failed saves',async()=>{
  const item = draft('a');
  item.jobs = [{id:'queued',status:'queued',text:'edit',revision:0}];
  const manifest = {format:1,active:item.id,drafts:[item],referenceTemplates:[],referenceJobs:[{id:'reference',status:'failed'},{id:'linked',status:'done',draftId:item.id}]};
  const f = await fixture([],manifest);
  const targets = [{kind:'edit',id:item.id},{kind:'reference',id:'reference'}];
  f.failSave(true);
  await assert.rejects(f.api('task/batch',{action:'delete',targets}),/disk full/);
  assert.equal((await f.api('state')).editJobs.length,1);
  assert.equal((await f.api('state')).referenceJobs.length,2);
  f.failSave(false);
  await f.api('task/batch',{action:'delete',targets});
  assert.equal(f.saved().drafts[0].jobs[0].status,'canceled');
  assert.ok(f.saved().drafts[0].deletedAt);
  assert.equal(f.saved().referenceJobs.length,0);
  await f.api('draft/restore',{id:item.id});
  assert.equal((await f.api('state')).editJobs.length,0);
});

test('running reference cannot recreate a draft after deletion',async()=>{
  let release,started;
  const pending = new Promise(resolve=>{release=resolve;});
  const begun = new Promise(resolve=>{started=resolve;});
  const f = await fixture([],undefined,{handle:async body=>{
    if (body.operation === 'referenceURL') { started(); return pending; }
    if (body.operation === 'cancelRequest') return null;
    if (body.operation === 'referenceProgress') return null;
    throw new Error('Unexpected operation '+body.operation);
  }});
  const created = await f.api('reference/link',{name:'test',url:'https://example.com'});
  await begun;
  await f.api('task/batch',{action:'delete',targets:[{kind:'reference',id:created.referenceJobId}]});
  release({canvas:{width:720,height:1280},shots:[],titles:[],duration:1});
  await new Promise(resolve=>setTimeout(resolve,20));
  assert.equal(f.saved().drafts.length,0);
  assert.equal(f.saved().referenceJobs.length,0);
});

test('running edits cannot write back after deletion from either entry',async()=>{
  for (const route of ['task/batch','draft/batch']) {
    let release,started,canceled = 0;
    const pending = new Promise(resolve=>{release=resolve;});
    const begun = new Promise(resolve=>{started=resolve;});
    const item = draft('a');
    const f = await fixture([item],undefined,{config:{url:'https://example.com/chat/completions',edit:'mock'},handle:async body=>{
      if (body.operation === 'provider') { started(); return pending; }
      if (body.operation === 'cancelRequest') { canceled++; return null; }
      throw new Error('Unexpected operation '+body.operation);
    }});
    await f.api('chat',{draftId:item.id,id:'running-edit',text:'修改'});
    await begun;
    const data = route === 'task/batch' ? {action:'delete',targets:[{kind:'edit',id:item.id}]} : {action:'delete',ids:[item.id]};
    f.failSave(true);
    await assert.rejects(f.api(route,data));
    assert.equal(canceled,0);
    f.failSave(false);
    await f.api(route,data);
    assert.equal(canceled,1);
    release({status:200,body:JSON.stringify({choices:[{message:{content:'继续？'}}]})});
    await new Promise(resolve=>setTimeout(resolve,20));
    assert.equal(f.saved().drafts[0].jobs[0].status,'canceled');
    assert.ok(f.saved().drafts[0].deletedAt);
  }
});

test('conversation preserves old entries and records question and answer without duplication',async()=>{
  const item = draft('a');
  item.history = Array.from({length:60},(_,index)=>({role:'user',content:'旧记录 '+index}));
  const f = await fixture([item],undefined,{config:{url:'https://example.com/chat/completions',edit:'mock'},handle:body=>{
    if (body.operation === 'provider') return {status:200,body:JSON.stringify({choices:[{message:{tool_calls:[{type:'function',function:{name:'ask_user',arguments:JSON.stringify({question:'选哪一项？',options:[{label:'第一项'}]})}}]}}]})};
    throw new Error('Unexpected operation '+body.operation);
  }});
  await f.api('chat',{draftId:item.id,id:'question',text:'原始要求'});
  const question = await waitForState(f.api,state=>state.jobs[0]?.status==='question');
  await f.api('chat/queue',{draftId:item.id,id:'question',revision:question.jobs[0].revision,action:'answer',optionId:'1'});
  const history=(await f.api('state')).history;
  assert.equal(history[0].content,'旧记录 0');
  assert.equal(history.filter(entry=>entry.content==='原始要求').length,1);
  assert.ok(history.some(entry=>entry.content.includes('选哪一项？')));
  assert.equal(history.at(-1).content,'第一项');
});

test('saving a template rolls back existing and new templates on storage failure',async()=>{
  const item=draft('a');
  item.project.template={id:'template',name:'reference'};
  item.project.reference=true;
  const template={id:'template',name:'reference',saved:false,source:'reference-url',shots:[],titles:[]};
  const f=await fixture([], {format:1,active:item.id,drafts:[item],referenceTemplates:[template],referenceJobs:[]});
  f.failSave(true);
  await assert.rejects(f.api('template/save',{draftId:item.id,version:0}),/disk full/);
  assert.equal((await f.api('templates')).templates.length,0);
  f.failSave(false);
  await f.api('template/save',{draftId:item.id,version:0});
  assert.equal((await f.api('templates')).templates.length,1);

  const other=draft('b');
  other.exported={version:0,type:'video',url:'video-url'};
  const g=await fixture([other],undefined,{handle:body=>{
    if(body.operation==='saveTemplate') return {shots:[],titles:[]};
    throw new Error('Unexpected operation '+body.operation);
  }});
  g.failSave(true);
  await assert.rejects(g.api('template/save',{draftId:other.id,version:0}),/disk full/);
  assert.equal((await g.api('templates')).templates.length,0);
  assert.equal(g.removed.length,1);
});

test('export validates formats and template creation uses a video after GIF export',async()=>{
  const item=draft('a');
  const renders=[],templates=[];
  const f=await fixture([item],undefined,{handle:body=>{
    if(body.operation==='render') {
      renders.push(body.settings);
      return {url:body.settings.type==='gif'?'gif-url':'video-url',type:body.settings.type};
    }
    if(body.operation==='saveTemplate') { templates.push(body.url); return {shots:[],titles:[]}; }
    throw new Error('Unexpected operation '+body.operation);
  }});
  const settings={type:'gif',gifQuality:'hd',resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false};
  await assert.rejects(f.api('export',{settings:{...settings,type:'unknown'}}),/导出格式/);
  await assert.rejects(f.api('export',{settings:{...settings,resolution:999}}),/导出设置/);
  await f.api('export',{settings});
  assert.equal(renders[0].resolution,720);
  assert.equal(renders[0].type,'gif');
  await f.api('template/save',{draftId:item.id,version:0});
  assert.equal(renders[1].type,'video');
  assert.deepEqual(templates,['video-url']);
});

test('adapted upload reports conversion and restores the draft when saving fails',async()=>{
  const operations=[];
  const f=await fixture([draft('a')],undefined,{handle:body=>{
    operations.push(body);
    if (['beginUpload','appendUpload','discardPhotos','cancelUpload'].includes(body.operation)) return null;
    if (body.operation==='finishUpload') return {id:'converted',file:'converted.png',kind:'image',imageAdapted:true};
    throw new Error('Unexpected operation '+body.operation);
  }});
  const file={name:'new.dng',size:1,slice:()=>({arrayBuffer:async()=>new Uint8Array([1]).buffer})};
  f.failSave(true);
  await assert.rejects(f.api('upload',file),/disk full/);
  const after=await f.api('state');
  assert.deepEqual(after.assets.map(asset=>asset.id),['photo']);
  assert.equal(after.draft.name,'a');
  assert.ok(operations.some(item=>item.operation==='discardPhotos' && item.files[0]==='converted.png'));
  f.failSave(false);
  const result=await f.api('upload',file);
  assert.equal(result.adapted,true);
  assert.ok(result.state.assets.some(asset=>asset.id==='converted'));
});
