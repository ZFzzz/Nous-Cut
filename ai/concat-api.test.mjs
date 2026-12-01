import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {concatTools,resolveSchema,validateSchema,requestForTool,checkConcatScope,projectFromConcat} from './concat-api.mjs';
import {mergeTrial,trialSummary} from './edit-session.mjs';
import {importSubtitles} from './concat-subtitles.mjs';
import {openConcatSession} from './concat-project.mjs';
import {toolCatalogue} from './concat-edit.mjs';

const contract=JSON.parse(readFileSync(new URL('./concat-contract.json',import.meta.url)));
function sample(schema,root=schema) {
  schema=resolveSchema(schema,root);
  if (Object.hasOwn(schema,'const')) return schema.const;
  if (schema.enum) return schema.enum[0];
  if (Object.hasOwn(schema,'default')) return schema.default;
  if (schema.oneOf??schema.anyOf) return sample((schema.oneOf??schema.anyOf)[0],root);
  const type=Array.isArray(schema.type)?schema.type[0]:schema.type;
  if (type==='object') return Object.fromEntries((schema.required??[]).map(key=>[key,sample(schema.properties[key],root)]));
  if (type==='array') return Array.from({length:schema.minItems??0},()=>sample(schema.items,root));
  if (type==='string') return 'example';
  if (type==='boolean') return false;
  if (type==='null') return null;
  if (type==='number'||type==='integer') return schema.minimum??0;
  throw new Error('No sample for '+JSON.stringify(schema));
}

test('every engine method and edit variant has a valid model tool with a matching request',()=>{
  const methods=resolveSchema(contract.request,contract);
  const requestVariants=methods.oneOf??methods.anyOf;
  const commands=contract.$defs.Command.oneOf??contract.$defs.Command.anyOf;
  const tools=concatTools(contract);
  assert.equal(tools.length,requestVariants.length+commands.length+1);
  assert.equal(new Set(tools.map(tool=>tool.function.name)).size,tools.length);
  for (const tool of tools) {
    assert.match(tool.function.name,/^[a-zA-Z0-9_-]{1,64}$/);
    const args=sample(tool.function.parameters);
    assert.doesNotThrow(()=>validateSchema(args,tool.function.parameters),tool.function.name);
    if (tool.method==='subtitles.import') continue;
    const request=requestForTool(tool,args);
    const variant=requestVariants.find(item=>item.properties.method.const===request.method);
    if (variant.properties.path && request.method!=='media.probe') request.path='/app/project';
    if (variant.properties.location) request.location='/app/projects';
    assert.doesNotThrow(()=>validateSchema(request,contract.request,contract),tool.function.name);
  }
  assert.ok(concatTools(contract).find(tool=>tool.op==='addFont').function.parameters.required.includes('path'));
});

test('tool validation rejects unknown fields, bad enums, nested commands and nonfinite numbers',()=>{
  const tool=concatTools(contract).find(tool=>tool.op==='trimClip');
  assert.throws(()=>validateSchema({clipId:'a',edge:'head',delta:1},tool.function.parameters));
  assert.throws(()=>validateSchema({clipId:'a',edge:'end',delta:Infinity},tool.function.parameters));
  assert.throws(()=>validateSchema({clipId:'a',edge:'end',delta:1,typo:true},tool.function.parameters));
  const batch=concatTools(contract).find(tool=>tool.op==='batch');
  assert.doesNotThrow(()=>validateSchema({commands:[{op:'trimClip',clipId:'a',edge:'end',delta:.5}]},batch.function.parameters));
  assert.throws(()=>validateSchema({commands:[{op:'trimClip',clipId:'a',edge:'end',delta:'fast'}]},batch.function.parameters));
});

test('selected clip restrictions cover recursive batches, ripple edits and multi-clip moves',()=>{
  const view={timelines:[{id:'timeline',clips:[{id:'a'},{id:'b'}]}]};
  const edit=command=>({method:'edit.apply',command});
  assert.doesNotThrow(()=>checkConcatScope(edit({op:'updateClip',clipId:'a',patch:{volume:.5}}),'a',view));
  for(const request of [edit({op:'batch',commands:[{op:'removeClips',clipIds:['b']}]}),
    edit({op:'trimClip',clipId:'a',edge:'end',delta:.5,ripple:true}),
    edit({op:'moveClips',moves:[{clipId:'a',start:0},{clipId:'b',start:1}]}),{method:'edit.undo'}]) {
    assert.throws(()=>checkConcatScope(request,'a',view),/范围|联动/);
  }
});

test('model cutout tools require explicit feather with source-width units including recursive batches',()=>{
  for (const selection of [{},{targetId:'a'}]) {
    const tools=toolCatalogue(contract,selection);
    const parameters=op=>tools.find(tool=>tool.op===op).function.parameters;
    const args={clipId:'a',cutout:{mode:'auto',subject:'person',feather:0}};
    assert.doesNotThrow(()=>validateSchema(args,parameters('setClipCutout')));
    assert.doesNotThrow(()=>validateSchema({...args,cutout:{...args.cutout,feather:1/1080}},parameters('setClipCutout')));
    assert.throws(()=>validateSchema({...args,cutout:{mode:'auto',subject:'person'}},parameters('setClipCutout')),/feather|anyOf|oneOf/);
    assert.throws(()=>validateSchema({...args,cutout:{...args.cutout,feather:-1}},parameters('setClipCutout')));
    assert.doesNotThrow(()=>validateSchema({clipId:'a',cutout:null},parameters('setClipCutout')));
    const batch=command=>({commands:[{op:'batch',commands:[command]}]});
    assert.doesNotThrow(()=>validateSchema(batch({op:'setClipCutout',...args}),parameters('batch')));
    assert.throws(()=>validateSchema(batch({op:'setClipCutout',clipId:'a',cutout:{mode:'auto'}}),parameters('batch')));
    const definition=parameters('setClipCutout').properties.cutout;
    assert.match(JSON.stringify(definition),/1080/);
  }
  assert.equal(contract.$defs.Cutout.properties.feather.default,.01,'Keep the stored engine contract intact');
});

test('selected scope allows saving without changing project settings',()=>{
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'a'}]}]};
  assert.doesNotThrow(()=>checkConcatScope({method:'project.save'},'a',view));
  assert.throws(()=>checkConcatScope({method:'project.save',name:'renamed'},'a',view));
  assert.throws(()=>checkConcatScope({method:'project.setVideo'},'a',view));
});

test('selected beats markers are limited to the selected source media',()=>{
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'a',mediaId:'m1'},{id:'b',mediaId:'m2'}]}]};
  const edit=command=>({method:'edit.apply',command});
  assert.doesNotThrow(()=>checkConcatScope(edit({op:'setMediaBeats',mediaId:'m1',marks:'every'}),'a',view));
  assert.doesNotThrow(()=>checkConcatScope(edit({op:'batch',commands:[{op:'setMediaBeats',mediaId:'m1',marks:'every'}]}),'a',view));
  assert.throws(()=>checkConcatScope(edit({op:'setMediaBeats',mediaId:'m2',marks:'every'}),'a',view));
  const tools=toolCatalogue(contract,{targetId:'a',targetMediaId:'m1'});
  const params=tools.find(tool=>tool.op==='setMediaBeats').function.parameters;
  assert.doesNotThrow(()=>validateSchema({mediaId:'m1',marks:'every'},params));
  assert.throws(()=>validateSchema({mediaId:'m2',marks:'every'},params));
  assert.ok(!toolCatalogue(contract,{targetId:'a'}).some(tool=>tool.op==='setMediaBeats'));
});

test('selected model tools expose existing-clip edits and constrain recursive batches to the selection',()=>{
  const all=toolCatalogue(contract);
  const tools=toolCatalogue(contract,{targetId:'a'});
  assert.ok(all.some(tool=>tool.op==='addClip'));
  assert.ok(tools.some(tool=>tool.op==='addClip'));
  assert.ok(!tools.some(tool=>['addTextClip','consolidateClips'].includes(tool.op)));
  const save=tools.find(tool=>tool.method==='project.save');
  assert.ok(save);
  assert.doesNotThrow(()=>validateSchema({},save.function.parameters));
  assert.throws(()=>validateSchema({name:'other'},save.function.parameters));
  assert.ok(!tools.some(tool=>tool.method==='project.setVideo'));
  const parameters=op=>tools.find(tool=>tool.op===op).function.parameters;
  assert.doesNotThrow(()=>validateSchema({clipId:'a',patch:{volume:.2}},parameters('updateClip')));
  assert.throws(()=>validateSchema({clipId:'b',patch:{volume:.2}},parameters('updateClip')));
  assert.throws(()=>validateSchema({clipId:'a',edge:'end',delta:.5,ripple:true},parameters('trimClip')));
  assert.throws(()=>validateSchema({moves:[{clipId:'b',start:0}]},parameters('moveClips')));
  const batch=commands=>({commands});
  assert.doesNotThrow(()=>validateSchema(batch([{op:'batch',commands:[{op:'updateClip',clipId:'a',patch:{volume:.2}}]}]),parameters('batch')));
  for (const command of [{op:'removeClips',clipIds:['b']},{op:'moveClips',moves:[{clipId:'b',start:0}]},
    {op:'addClip',mediaId:'media',trackId:'track',start:0}]) {
    assert.throws(()=>validateSchema(batch([{op:'batch',commands:[command]}]),parameters('batch')));
  }
  assert.ok(toolCatalogue(contract).some(tool=>tool.op==='addClip'),'Selection constraints do not mutate the global contract');
});

function selectedSourceFixture() {
  const clip={id:'a',kind:'video',mediaId:'source-a',trackId:'track',start:0,duration:1.5,speed:2,sourceStart:2,sourceIn:2,sourceEnd:5};
  const view={activeTimelineId:'timeline',media:[{id:'source-a',path:'/app/a.mp4',kind:'video',duration:10},
    {id:'source-b',path:'/app/b.mp4',kind:'video',duration:10}],timelines:[{id:'timeline',clips:[clip,{id:'b',mediaId:'source-b'}]}]};
  return {clip,view,mediaPaths:[{id:'asset-a',path:'/app/a.mp4'},{id:'asset-b',path:'/app/b.mp4'}]};
}

test('selected source services accept owned paths and asset references and retain full-source audio semantics',()=>{
  const {view,mediaPaths}=selectedSourceFixture();
  for (const method of ['audio.isolate','audio.separate','audio.beats']) {
    for (const file of ['/app/a.mp4','$asset:asset-a']) {
      const request={method,file,stream:1};
      assert.equal(checkConcatScope(request,'a',view,mediaPaths),request);
      assert.deepEqual(request,{method,file,stream:1});
    }
  }
  for (const method of ['audio.isolate','audio.separate','audio.beats','video.enhance','video.enhancePreview']) {
    for (const file of ['/app/b.mp4','$asset:asset-b','$asset:source-a','/app/folder/../a.mp4']) {
      assert.throws(()=>checkConcatScope({method,file},'a',view,mediaPaths),/范围/);
    }
  }
});

test('selected enhancement and preview are normalized to the visible source interval',()=>{
  const {clip,view,mediaPaths}=selectedSourceFixture();
  const request={method:'video.enhance',file:'$asset:asset-a',scale:2};
  const enhanced=checkConcatScope(request,'a',view,mediaPaths);
  assert.deepEqual(enhanced,{...request,still:false,start:2,duration:3});
  assert.deepEqual(request,{method:'video.enhance',file:'$asset:asset-a',scale:2});
  assert.equal(checkConcatScope({method:'video.enhancePreview',file:'/app/a.mp4'},'a',view,mediaPaths).time,3.5);
  assert.equal(checkConcatScope({method:'video.enhancePreview',file:'/app/a.mp4',time:2},'a',view,mediaPaths).time,2);
  assert.deepEqual(checkConcatScope({...request,start:3,duration:1},'a',view,mediaPaths),{...request,start:3,duration:1,still:false});
  for (const args of [{start:1,duration:3},{start:4,duration:2},{start:2},{duration:1},{start:2,duration:0}]) {
    assert.throws(()=>checkConcatScope({...request,...args},'a',view,mediaPaths),/范围|同时/);
  }
  for (const time of [1,5,6,Infinity]) {
    assert.throws(()=>checkConcatScope({method:'video.enhancePreview',file:'/app/a.mp4',time},'a',view,mediaPaths),/范围/);
  }
  clip.sourceIn=5;clip.sourceEnd=2;clip.reversed=true;
  assert.deepEqual(checkConcatScope(request,'a',view,mediaPaths),enhanced);
  clip.timeMap={kind:'keyed',points:[{at:0,source:5},{at:1,source:2}]};
  assert.deepEqual(checkConcatScope(request,'a',view,mediaPaths),enhanced);
  clip.enhanced={on:true,mediaId:'enhanced-a',sourceStart:2};
  view.media.push({id:'enhanced-a',path:'/app/enhanced.mp4',kind:'video',duration:3});
  assert.deepEqual(checkConcatScope({method:'video.enhance',file:'/app/enhanced.mp4'},'a',view,mediaPaths),
    {method:'video.enhance',file:'/app/enhanced.mp4',still:false,start:0,duration:3});
  clip.enhanced.on=false;
  assert.throws(()=>checkConcatScope({method:'video.enhance',file:'/app/enhanced.mp4'},'a',view,mediaPaths),/范围/);
});

test('selected image enhancement uses the still contract and session dispatch sends normalized ranges',async()=>{
  const {clip,view,mediaPaths}=selectedSourceFixture();
  clip.kind='image';view.media[0].kind='image';delete view.media[0].duration;
  assert.deepEqual(checkConcatScope({method:'video.enhance',file:'/app/a.mp4'},'a',view,mediaPaths),
    {method:'video.enhance',file:'/app/a.mp4',still:true});
  assert.equal(checkConcatScope({method:'video.enhancePreview',file:'/app/a.mp4'},'a',view,mediaPaths).time,0);
  assert.throws(()=>checkConcatScope({method:'video.enhance',file:'/app/a.mp4',start:0,duration:1},'a',view,mediaPaths),/无需/);
  assert.throws(()=>checkConcatScope({method:'video.enhancePreview',file:'/app/a.mp4',time:1},'a',view,mediaPaths),/范围/);
  clip.kind='video';view.media[0].kind='video';view.media[0].duration=10;
  const dispatched=[];
  const native=async message=>{
    if (message.operation==='concat.open') return {session:'session',mediaPaths,view:{document:{saved:true},project:view}};
    if (message.operation==='concat.call') { dispatched.push(message.request);return {}; }
    return {};
  };
  const api=await openConcatSession(native,'draft',{concat:{document:{saved:true}},shots:[]},new Map());
  try {
    await assert.rejects(api.call({method:'speech.clone',text:'中文配音'}),/仅支持英文/);
    await api.call({method:'speech.clone',text:'Hello world'});
    assert.equal(dispatched.pop().method,'speech.clone');
    await api.call({method:'video.enhance',file:'$asset:asset-a'},'a');
    assert.deepEqual(dispatched[0],{method:'video.enhance',file:'$asset:asset-a',still:false,start:2,duration:3});
    await api.call({method:'audio.beats',file:'$asset:asset-a'},'a');
    assert.deepEqual(dispatched[1],{method:'audio.beats',file:'$asset:asset-a'});
    await assert.rejects(api.call({method:'video.enhance',file:'$asset:asset-b'},'a'),/范围/);
    assert.equal(dispatched.length,2);
    await api.call({method:'video.enhance',file:'$asset:asset-b'});
    assert.deepEqual(dispatched[2],{method:'video.enhance',file:'$asset:asset-b'});
  } finally { await api.close(); }
});

test('multi-track snapshots preserve the full document and timeline time',()=>{
  const base={canvas:{width:720,height:1280},shots:[]};
  const document={full:'document',unknownExtension:{value:1}};
  const project=projectFromConcat(base,{view:{document,project:{activeTimelineId:'t',media:[],timelines:[{id:'t',video:{width:1920,height:1080},
    clips:[{id:'a',kind:'text',start:5,duration:2,text:{content:'$100'},trackId:'above'},
      {id:'b',kind:'shape',start:0,duration:9,trackId:'below'},{id:'c',kind:'audio',start:1,duration:10,trackId:'sound'}]}]}}});
  assert.equal(project.sourceDuration,11);
  assert.equal(project.shots.find(clip=>clip.id==='a').caption,'$100');
  assert.equal(project.shots.find(clip=>clip.id==='a').asset,null);
  assert.deepEqual(project.concat.document,document);
  const trial={base:{...base},project,operations:['text'],baseVersion:0};
  assert.equal(trialSummary(trial).start,0);
  const current={...project,concat:{...project.concat,document:{...document,otherEdit:true}}};
  assert.throws(()=>mergeTrial(trial,current),/重新试剪/);
  assert.deepEqual(mergeTrial(trial,trial.base),project);
});

test('OpenCut SRT and ASS parsers place real Concat text with styles and timestamps',async()=>{
  const commands=[];
  const api={edit:async command=>{commands.push(command);return {createdId:'id'+commands.length};}};
  const srt=await importSubtitles(api,{fileName:'captions.srt',input:'1\n00:00:01,200 --> 00:00:03,200\n你好\n世界'});
  assert.equal(srt.imported,1);
  assert.equal(commands[1].start,1.2);
  assert.equal(commands[1].duration,2);
  assert.equal(commands[1].style.content,'你好\n世界');
  const ass=await importSubtitles(api,{fileName:'captions.ass',input:'[Script Info]\nPlayResY: 1000\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, Bold, Alignment\nStyle: Default,PingFang SC,40,&H000000FF,-1,8\n[Events]\nFormat: Start, End, Style, Text\nDialogue: 0:00:01.00,0:00:02.00,Default,字幕'});
  assert.equal(ass.imported,1);
  assert.equal(commands.at(-1).style.color,'#ff0000');
  assert.equal(commands.at(-1).style.fontSize,.04);
  assert.ok(commands.at(-1).offsetY<0);
});

test('muted exports keep identical native job IDs in separate sessions',async()=>{
  const {view,mediaPaths}=selectedSourceFixture();
  const calls=[];
  let sessions=0;
  const native=async message=>{
    calls.push(message);
    if (message.operation==='concat.open') return {session:'session-'+(++sessions),mediaPaths,storageRoot:'/app',view:{document:{saved:true},project:view}};
    if (message.operation==='concat.call') {
      const method=message.request.method;
      if (method==='project.get') return {document:{saved:true},project:view};
      if (method==='export.run') return {job:'j1',output:'/app/'+message.session+'.mp4'};
      if (method==='export.status') return {job:'j1',state:'running'};
      if (method==='export.cancel') return {job:'j1',state:'cancelled'};
      return {};
    }
    if (message.operation==='concat.job') return {job:'j1',state:'done',output:'/app/'+message.session+'.mp4'};
    if (message.operation==='concat.adoptOutput') return {url:'saved',filename:'export.mp4'};
    return {};
  };
  const project={originalAudioMuted:true,concat:{document:{saved:true}},shots:[],canvas:{width:720,height:1280}};
  const api=await openConcatSession(native,'draft',project,new Map());
  try {
    const first=await api.call({method:'export.run'});
    const second=await api.call({method:'export.run'});
    assert.notEqual(first.job,second.job);
    await assert.rejects(api.call({method:'export.status',job:'other-session'}),/其他剪辑会话/);
    await assert.rejects(api.call({method:'export.cancel',job:'other-session'}),/其他剪辑会话/);
    assert.equal((await api.call({method:'export.status',job:first.job})).job,first.job);
    assert.equal((await api.call({method:'export.cancel',job:second.job})).job,second.job);
    const finished=await api.wait(first,'export.run');
    assert.equal(finished.job,first.job);
    await api.adoptOutput(finished.output);
    assert.deepEqual(calls.filter(item=>item.operation==='concat.call' && ['export.status','export.cancel'].includes(item.request.method)).map(item=>[item.session,item.request.job]),[['session-2','j1'],['session-3','j1']]);
    assert.equal(calls.find(item=>item.operation==='concat.adoptOutput').session,'session-2');
  } finally { await api.close(); }
  assert.deepEqual(calls.filter(item=>item.operation==='concat.close').map(item=>item.session).sort(),['session-1','session-2','session-3']);
});

test('visual results check their source and erase interval before replacing a clip',async()=>{
  const {view,mediaPaths}=selectedSourceFixture();
  const calls=[];
  let result={source:'/private/tmp/a.mp4',clipId:'a',file:'/app/result.mp4',sourceStart:2,duration:3};
  view.media[0].path='/tmp/a.mp4';
  const native=async message=>{
    if (message.operation==='concat.open') return {session:'session',mediaPaths,view:{document:{saved:true},project:view}};
    if (message.operation==='concat.job') return {state:'done',result};
    if (message.operation==='concat.call') { calls.push(message.request);return {}; }
    return {};
  };
  const api=await openConcatSession(native,'draft',{concat:{document:{saved:true}},shots:[]},new Map());
  try {
    await api.wait({job:'j'},'media.erase');
    assert.equal(calls.at(-1).method,'clips.replace');
    const count=calls.length;
    result={...result,sourceStart:3};
    await assert.rejects(api.wait({job:'j'},'media.erase'),/消除区间/);
    result={...result,sourceStart:undefined};
    await assert.rejects(api.wait({job:'j'},'media.erase'),/消除区间/);
    result={...result,sourceStart:2,source:'/tmp/other.mp4'};
    await assert.rejects(api.wait({job:'j'},'media.erase'),/素材已改变/);
    assert.equal(calls.length,count);
  } finally { await api.close(); }
});
