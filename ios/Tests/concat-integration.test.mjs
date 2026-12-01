import assert from 'node:assert/strict';
import {test} from 'node:test';
import {spawn,execFileSync} from 'node:child_process';
import {mkdtemp,mkdir,writeFile,readFile,rm,copyFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {existsSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {createInterface} from 'node:readline';

const binary=process.env.NOUS_ENGINE_BRIDGE??resolve('engine/target/debug/bridge');
const enabled=existsSync(binary);
const whisperModel=process.env.NOUS_WHISPER_BASE??resolve('ios/build/simulator/NousCut.app/Models/whisper-models/ggml-base.bin');

async function fixture(t,{colorSequence=false,nativeRenderURL=false,vision=false,speech=false}={}) {
  const root=await mkdtemp(join(tmpdir(),'nous-concat-js-'));
  const process=spawn(binary,[],{stdio:['pipe','pipe','pipe']});
  let diagnostics='';
  process.stderr.on('data',chunk=>{diagnostics=(diagnostics+chunk).slice(-5000);});
  const waiting=[];
  createInterface({input:process.stdout}).on('line',line=>{
    try { waiting.shift()?.resolve(JSON.parse(line)); }
    catch(error) { waiting.shift()?.reject(error); }
  });
  process.on('exit',code=>{for(const item of waiting.splice(0)) item.reject(new Error('Engine exited '+code+' '+diagnostics));});
  const transport=payload=>new Promise((resolve,reject)=>{waiting.push({resolve,reject});process.stdin.write(JSON.stringify(payload)+'\n');});
  const handle=(await transport({operation:'open',root})).handle;
  const call=async request=>{
    const reply=await transport({operation:'call',handle,request});
    if(reply.error) throw new Error(reply.error.message);
    return reply.result;
  };
  t.after(async()=>{await transport({operation:'close',handle});process.stdin.end();await rm(root,{recursive:true,force:true});});
  const schema=(await transport({operation:'schema'})).result;
  const catalogue=await call({method:'catalogue.list'});
  const draftId='a'.repeat(32);
  const folder=join(root,draftId);
  await mkdir(folder);
  const file='b'.repeat(32)+'.mp4';
  const spoken=join(root,'speech.aiff');
  if (speech) execFileSync('/usr/bin/say',['-v','Samantha','-r','130','-o',spoken,
    'A good video tells one story at a time. Choose a clear opening. Keep the important details, and give the viewer a reason to keep watching.']);
  if (speech) {
    const models=join(root,'Models','whisper-models');
    await mkdir(models,{recursive:true});
    await copyFile(whisperModel,join(models,'ggml-base.bin'));
  }
  const videoInput=speech ? ['-f','lavfi','-i','color=c=red:s=96x96:r=24:d=18','-i',spoken] : colorSequence ? ['-f','lavfi','-i','color=c=red:s=96x96:r=24:d=1','-f','lavfi','-i','color=c=green:s=96x96:r=24:d=1',
    '-f','lavfi','-i','color=c=blue:s=96x96:r=24:d=1','-f','lavfi','-i','sine=frequency=440:duration=3',
    '-filter_complex','[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]','-map','[v]','-map','3:a'] :
    ['-f','lavfi','-i','color=c=red:s=96x96:r=24:d=1','-f','lavfi','-i','sine=frequency=440:duration=1'];
  execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error',...videoInput,
    '-shortest','-c:v','libx264','-pix_fmt','yuv420p','-c:a','aac',join(folder,file)]);
  const asset={id:'b'.repeat(32),file,name:'clip.mp4',kind:'video',duration:speech ? (await call({method:'media.probe',path:join(folder,file)})).duration : colorSequence?3:1,audio:true,width:96,height:96,cover:'test-cover'};
  let library={format:1,active:draftId,drafts:[{id:draftId,name:'集成测试',updatedAt:new Date().toISOString(),
    project:{canvas:{width:96,height:96},shots:[],music:null},assets:[asset],history:[],jobs:[],undo:[],version:0}]};
  const sessions=new Map();
  const terminal=new Map();
  let serial=0;
  let answer=()=>({content:'请补充你的剪辑要求。'});
  const resolveValue=(value,key='')=>{
    if(typeof value==='string'&&value==='$asset:'+asset.id) return join(folder,file);
    if(Array.isArray(value)) return value.map(item=>resolveValue(item,key));
    if(value&&typeof value==='object') return Object.fromEntries(Object.entries(value).map(([name,item])=>[name,resolveValue(item,name)]));
    return value;
  };
  const open=async input=>{
    const draftFolder=join(root,input.draftId);
    const name='session'+(++serial),path=join(draftFolder,name);
    await call({method:'project.create',location:draftFolder,name,video:{width:96,height:96,rateNum:24,rateDen:1}});
    if(input.project.concat) {
      await call({method:'project.close',path,save:false});
      await writeFile(join(path,'project.concat'),JSON.stringify(input.project.concat.document));
      await call({method:'project.open',path});
    }
    const mediaPaths=input.assets.map(item=>({id:item.id,path:join(draftFolder,item.file)}));
    for(const item of mediaPaths) await call({method:'media.import',path,file:item.path});
    const session=String(serial);sessions.set(session,{path,jobs:new Set()});
    return {session,view:await call({method:'project.get',path}),storageRoot:root,mediaPaths};
  };
  const invoke=async input=>{
    const session=sessions.get(input.session);
    assert.ok(session,'live native session');
    const request=resolveValue(input.request);
    const variant=(schema.request.oneOf??schema.request.anyOf??schema.$defs.Request.oneOf).find(item=>item.properties.method.const===request.method);
    if(variant?.properties.path&&request.method!=='media.probe') request.path=session.path;
    return call(request);
  };
  const status=async input=>{
    const state=await call({method:'export.status',job:input.job});
    const events=(await transport({operation:'events',handle})).result;
    for(const event of events) if(event.event.endsWith('.done')||event.event.endsWith('.failed')) terminal.set(event.job,event);
    return {...state,event:terminal.get(input.job)};
  };
  globalThis.window=globalThis;
  globalThis.nousCutNative={postMessage:async input=>{
    switch(input.operation) {
      case 'load': return {library:structuredClone(library),config:{url:'https://provider.test/chat/completions',edit:'test-model',...(vision?{vision:'test-vision'}:{})},capabilities:{concat:{schema,catalogue}}};
      case 'save': library=structuredClone(input.library);return null;
      case 'concat.open': return open(input);
      case 'concat.call': return invoke(input);
      case 'concat.job': return status(input);
      case 'concat.assets': {
        const result=[];
        const destination=join(root,input.draftId);
        await mkdir(destination,{recursive:true});
        for(const media of input.media) {
          const id=createHash('sha256').update(media.id+'/'+media.path.slice(root.length+1)).digest('hex').slice(0,32);
          const file=id+'.'+media.path.split('.').at(-1),path=join(destination,file);
          await copyFile(media.path,path);
          const probe=await call({method:'media.probe',path});
          result.push({id,file,path,mediaId:media.id,name:media.name,kind:media.kind,duration:probe.duration,cover:'processed-cover'});
        }
        return result;
      }
      case 'concat.close': {
        const session=sessions.get(input.session);
        if(session) await call({method:'project.close',path:session.path,save:false});
        sessions.delete(input.session);return null;
      }
      case 'provider': return {status:200,body:JSON.stringify({choices:[{message:await answer(JSON.parse(input.body))}]})};
      case 'trialRenderProgress': return {};
      case 'render': {
        const opened=await open(input);
        try {
          const output=join(folder,'render'+serial+'.mp4');
          const started=await invoke({...opened,request:{method:'export.run',output,width:96,height:96,rateNum:24,rateDen:1}});
          while(true) {
            const state=await status({...opened,job:started.job});
            if(state.state==='done') return {url:nativeRenderURL?'nouscut-file://'+draftId+'/'+output.split('/').at(-1):output,size:1};
            if(state.state!=='running') throw new Error(JSON.stringify(state.error));
            await new Promise(resolve=>setTimeout(resolve,30));
          }
        } finally {
          await call({method:'project.close',path:sessions.get(opened.session).path,save:false});
          sessions.delete(opened.session);
        }
      }
      case 'interchange.write': {
        assert.equal(input.draftId,draftId);
        assert.equal(input.files.length,1);
        const output=join(folder,input.files[0].path);
        await writeFile(output,input.files[0].text,'utf8');
        return {url:output,filename:input.files[0].path};
      }
      case 'deleteFiles': await rm(join(root,input.draftId),{recursive:true,force:true});return null;
      case 'cancelRequest': return null;
      default: throw new Error('Unexpected native operation '+input.operation);
    }
  }};
  await import('../Standalone/local.mjs?concat='+Math.random());
  const api=globalThis.nousCutLocal.api;
  await api('state');
  return {api,draftId,asset,setAnswer:value=>{answer=value;},sessions,library:()=>library};
}

const tool=(name,args)=>({id:Math.random().toString(36),type:'function',function:{name,arguments:JSON.stringify(args)}});
async function waitFor(api,condition) {
  for(let i=0;i<600;i++) {
    const state=await api('state');
    if(condition(state)) return state;
    await new Promise(resolve=>setTimeout(resolve,25));
  }
  throw new Error('Editing did not reach the expected state');
}

test('normal iOS routes use real Concat for multiselect, manual edits, subtitles, AI trial, preview, apply and undo', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id,f.asset.id]})).state;
  assert.equal(state.project.shots.length,2);
  assert.ok(state.project.concat.document);
  assert.notEqual(state.project.shots[0].id,state.project.shots[1].id);
  const first=state.project.shots[0].id;
  const beforeTrackMove=structuredClone(state.project);
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_moveClipsToNewTrack',
    args:{moves:[{clipId:first,start:0}],bottom:false}})).state;
  const moved=state.project.shots.find(clip=>clip.id===first);
  assert.notEqual(moved.trackId,beforeTrackMove.shots.find(clip=>clip.id===first).trackId);
  const movedTimeline=state.project.concat.view.timelines.find(timeline=>timeline.id===state.project.concat.view.activeTimelineId);
  assert.equal(movedTimeline.tracks.at(-1).id,moved.trackId,'native new-track drop appears below existing tracks');
  assert.equal(moved.start,0);
  assert.deepEqual(state.project.shots.map(clip=>clip.id).sort(),beforeTrackMove.shots.map(clip=>clip.id).sort());
  assert.deepEqual(state.project.shots.filter(clip=>clip.id!==first),beforeTrackMove.shots.filter(clip=>clip.id!==first));
  state=(await f.api('undo',{})).state;
  assert.deepEqual(state.project,beforeTrackMove);
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:first,volume:60,duration:.5}})).state;
  assert.equal(state.project.shots[0].duration,500);
  assert.equal(state.project.shots[0].volume,60);
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_updateClip',args:{clipId:first,patch:{muted:true}}})).state;
  assert.equal(state.project.shots[0].volume,0,'AI mute is reflected by the native volume control');
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:first,volume:60}})).state;
  assert.equal(state.project.shots[0].volume,60,'Moving the manual volume control restores audible output');
  const unmuted=state.project.concat.view.timelines.flatMap(timeline=>timeline.clips).find(clip=>clip.id===first);
  assert.equal(unmuted.muted,false);
  state=(await f.api('subtitle/import',{draftId:f.draftId,version:state.version,fileName:'words.srt',input:'1\n00:00:00,100 --> 00:00:00,400\n$100'})).state;
  assert.ok(state.project.shots.some(clip=>clip.kind==='text'&&clip.caption==='$100'));
  let round=0;
  f.setAnswer(async()=>{
    round++;
    if(round===1) return {tool_calls:[tool('set_edit_plan',{steps:['调整音量']})]};
    if(round===2 || round===4) return {tool_calls:[tool('update_edit_step',{index:1,action:'start'})]};
    if(round===3) return {tool_calls:[tool('ask_user',{question:'音量调到多少？',options:[{label:'40%',shot_id:first}]})]};
    if(round===5) return {tool_calls:[tool('concat_edit_updateClip',{clipId:first,patch:{volume:.4}})]};
    if(round===6) return {tool_calls:[tool('update_edit_step',{index:1,action:'complete'})]};
    return {content:'已完成音量调整。'};
  });
  await f.api('chat',{draftId:f.draftId,id:'audio-job',targetId:first,text:'降低这段音量'});
  let ready=await waitFor(f.api,state=>state.jobs[0]?.status==='question');
  assert.equal(ready.jobs[0].steps[0].status,'paused');
  assert.equal(ready.project.shots.find(clip=>clip.id===first).volume,60);
  await f.api('chat/queue',{draftId:f.draftId,id:'audio-job',revision:ready.jobs[0].revision,action:'answer',optionId:'1'});
  ready=await waitFor(f.api,state=>['ready','failed'].includes(state.jobs[0]?.status));
  assert.equal(ready.jobs[0].status,'ready',ready.jobs[0].error);
  assert.equal(ready.jobs[0].steps[0].status,'completed');
  assert.ok(ready.trial.changes.includes('调整音量'));
  assert.ok(ready.trial.url);
  const streams=JSON.parse(execFileSync('/opt/homebrew/bin/ffprobe',['-v','error','-show_streams','-of','json',ready.trial.url],{encoding:'utf8'})).streams;
  assert.ok(streams.some(stream=>stream.codec_type==='audio'));
  assert.ok(streams.some(stream=>stream.codec_type==='video'));
  const applied=(await f.api('trial',{draftId:f.draftId,id:ready.trial.id,decision:'apply'})).state;
  assert.equal(applied.project.shots.find(clip=>clip.id===first).volume,40);
  const undone=(await f.api('undo',{})).state;
  assert.equal(undone.project.shots.find(clip=>clip.id===first).volume,60);
  assert.equal(f.sessions.size,0);
  await f.api('draft/leave',{});
  const reopened=(await f.api('draft/open',{id:f.draftId})).state;
  assert.deepEqual(reopened.project.concat.document,undone.project.concat.document);

  const reversed=await f.api('concat/manual',{draftId:f.draftId,version:reopened.version,name:'concat_clips_reverse',args:{clipId:first}});
  const result=reversed.result;
  state=(await f.api('concat/manual',{draftId:f.draftId,version:reversed.state.version,name:'concat_clips_useReversed',
    args:{clipId:first,file:result.file,sourceStart:result.sourceStart,covered:result.covered}})).state;
  const processed=state.project.shots.find(clip=>clip.id===first);
  assert.ok(state.assets.some(asset=>asset.id===processed.asset&&asset.cover==='processed-cover'));

  const before=structuredClone(state.project);
  const second=state.project.shots.find(clip=>clip.kind==='video'&&clip.id!==first).id;
  f.setAnswer(async()=>({tool_calls:[tool('concat_edit_removeClips',{clipIds:[second]})]}));
  await f.api('chat',{draftId:f.draftId,id:'scope-job',targetId:first,text:'只调整这段素材'});
  const rejected=await waitFor(f.api,state=>state.jobs.find(job=>job.id==='scope-job')?.status==='failed');
  assert.deepEqual(rejected.project,before);
  await f.api('chat/queue',{draftId:f.draftId,id:'scope-job',revision:rejected.jobs.find(job=>job.id==='scope-job').revision,action:'cancel'});

  let failedRound=0;
  f.setAnswer(async()=>{
    failedRound++;
    if(failedRound===1) return {tool_calls:[tool('concat_edit_updateClip',{clipId:first,patch:{volume:.3}})]};
    if(failedRound===2) return {tool_calls:[tool('concat_edit_updateClip',{clipId:first,patch:{volume:'无效参数'}})]};
    return {content:'剪辑完成。'};
  });
  await f.api('chat',{draftId:f.draftId,id:'partial-job',targetId:first,text:'调整音量和画面'});
  const partial=await waitFor(f.api,state=>state.jobs.find(job=>job.id==='partial-job')?.status==='failed');
  assert.deepEqual(partial.project,before);
  assert.match(partial.jobs.find(job=>job.id==='partial-job').error,/部分操作执行失败/);
  await f.api('chat/queue',{draftId:f.draftId,id:'partial-job',revision:partial.jobs.find(job=>job.id==='partial-job').revision,action:'cancel'});

  let discovery=0;
  f.setAnswer(async()=>{
    discovery++;
    if(discovery===1||discovery===3) return {tool_calls:[tool('concat_edit_setClipKey',{clipId:first,property:'scale',at:.5,value:1.2})]};
    if(discovery===2) return {tool_calls:[tool('concat_tools',{names:['concat_edit_setClipKey']})]};
    return {content:'已添加关键帧。'};
  });
  await f.api('chat',{draftId:f.draftId,id:'keys-job',targetId:first,text:'让这段慢慢推近'});
  const keys=await waitFor(f.api,state=>['ready','failed'].includes(state.jobs.find(job=>job.id==='keys-job')?.status));
  assert.equal(keys.jobs.find(job=>job.id==='keys-job').status,'ready',keys.jobs.find(job=>job.id==='keys-job').error);
  await f.api('manual',{draftId:f.draftId,version:keys.version,name:'edit_shot',args:{shot_id:first,volume:80}});
  await assert.rejects(f.api('trial',{draftId:f.draftId,id:keys.trial.id,decision:'apply'}),/重新试剪/);
  await f.api('trial',{draftId:f.draftId,id:keys.trial.id,decision:'discard'});

  let release;
  f.setAnswer(()=>new Promise(resolve=>{release=resolve;}));
  await f.api('chat',{draftId:f.draftId,id:'cancel-job',targetId:first,text:'把音量变成20%'});
  await waitFor(f.api,state=>state.jobs.find(job=>job.id==='cancel-job')?.status==='running'&&release);
  const pending=await f.api('state');
  await f.api('chat/queue',{draftId:f.draftId,id:'cancel-job',revision:pending.jobs.find(job=>job.id==='cancel-job').revision,action:'cancel'});
  release({tool_calls:[tool('concat_edit_updateClip',{clipId:first,patch:{volume:.2}})]});
  await new Promise(resolve=>setTimeout(resolve,100));
  assert.equal((await f.api('state')).project.shots.find(clip=>clip.id===first).volume,80);
  assert.equal(f.sessions.size,0);
});

test('AI preview results keep image bytes out of the text model conversation', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  const state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  let round=0;
  let inspected=false;
  f.setAnswer(async body=>{
    round++;
    if(round===1) return {tool_calls:[tool('concat_tools',{names:['concat_preview_frame']})]};
    if(round===2) return {tool_calls:[tool('concat_preview_frame',{time:0,width:96,height:96})]};
    const result=JSON.parse(body.messages.at(-1).content);
    assert.equal(result.width,96);
    assert.equal(result.height,96);
    assert.equal(result.png,undefined,'base64 must not become text tokens');
    assert.equal(result.imageDelivered,false,'a text model must not claim it saw the frame');
    inspected=true;
    return {tool_calls:[tool('ask_user',{question:'请标出需要消除的区域。',options:[]})]};
  });
  await f.api('chat',{draftId:f.draftId,id:'preview-job',targetId:state.project.shots[0].id,text:'消除画面里的路人'});
  const ready=await waitFor(f.api,state=>['question','failed'].includes(state.jobs[0]?.status));
  assert.equal(ready.jobs[0].status,'question',ready.jobs[0].error);
  assert.equal(inspected,true);
  assert.deepEqual(ready.project,state.project);
});

test('legacy timing, reverse toggles and freeze retain their source range in real Concat', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id,f.asset.id]})).state;
  const [first,second]=state.project.shots.map(clip=>clip.id);
  const manual=async args=>{
    state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:first,...args}})).state;
    return state.project.shots.find(clip=>clip.id===first);
  };
  await manual({duration:.3,offset:.2});
  assert.equal((await manual({offset:0})).offset,0);
  await manual({brightness:.1,contrast:1.2,filter:'warm',mask:{shape:'circle',size:80},keyframes:[{at:0,zoom:1},{at:.3,zoom:1.2}]});
  const styled=state.project.shots.find(clip=>clip.id===first);
  assert.equal(styled.brightness,.1);
  assert.equal(styled.filter,'warm');
  assert.equal(styled.mask.shape,'circle');
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_moveClips',args:{moves:[{clipId:second,start:.3}]}})).state;
  await manual({duration:.5,offset:.1});
  assert.equal(state.project.shots.find(clip=>clip.id===second).start,500);
  const valid=structuredClone(state.project);
  await assert.rejects(manual({duration:2}),/超出/);
  assert.deepEqual((await f.api('state')).project,valid);
  await manual({reverse:true});
  await manual({offset:.1,duration:.3});
  const restored=await manual({reverse:false});
  assert.equal(restored.asset,f.asset.id);
  assert.equal(restored.offset,200);
  assert.equal(restored.duration,300);
  assert.equal(restored.reverse,false);
  const original=structuredClone(state.project);
  const preview=await f.api('concat/cutout-preview',{draftId:f.draftId,version:state.version,shotId:first,
    settings:{mode:'chroma',key_color:'#ff0000',tolerance:.2,softness:.08,spill:.5}});
  assert.equal(preview.width,96);
  assert.ok(Buffer.from(preview.png,'base64').subarray(0,8).equals(Buffer.from([137,80,78,71,13,10,26,10])));
  assert.deepEqual((await f.api('state')).project,original);
  const beforeDuration=state.project.sourceDuration;
  await manual({freeze_at:.25,duration:.4});
  assert.ok(state.project.shots.some(clip=>clip.kind==='image'));
  assert.ok(Math.abs(state.project.sourceDuration-beforeDuration-.4)<.001);
  assert.equal(f.sessions.size,0);
});

test('new chroma keys remove the sampled color and retain an explicit legacy tolerance', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const first=state.project.shots[0].id;
  const settings={mode:'chroma',key_color:'#ff0000'};
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'set_cutout',args:{shot_id:first,...settings}})).state;
  assert.ok(Math.abs(state.project.shots[0].cutout.tolerance-.3)<.0001);
  const preview=await f.api('concat/cutout-preview',{draftId:f.draftId,version:state.version,shotId:first,settings});
  const pixels=execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-i','pipe:0','-frames:v','1','-f','rawvideo','-pix_fmt','rgba','pipe:1'],
    {input:Buffer.from(preview.png,'base64')});
  assert.equal(pixels[(48*96+48)*4+3],0);
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'set_cutout',args:{shot_id:first,...settings,tolerance:.16}})).state;
  assert.ok(Math.abs(state.project.shots[0].cutout.tolerance-.16)<.0001);
  await f.api('draft/leave',{});
  const reopened=(await f.api('draft/open',{id:f.draftId})).state;
  assert.ok(Math.abs(reopened.project.shots[0].cutout.tolerance-.16)<.0001);
  assert.equal(f.sessions.size,0);
});

test('real Concat preserves newly imported media while undoing earlier edits', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  assert.equal(state.undo,false);
  const first=state.project.shots[0].id;
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:first,volume:60}})).state;
  assert.equal(state.project.shots.find(shot=>shot.id===first).volume,60);
  state=(await f.api('fill/compose',{draftId:f.draftId,version:state.version,assetIds:[f.asset.id]})).state;
  assert.equal(state.project.shots.length,2);
  state=(await f.api('undo',{})).state;
  assert.equal(state.project.shots.length,2);
  assert.equal(state.project.shots.find(shot=>shot.id===first).volume,100);
  assert.ok(state.project.shots.every(shot=>shot.asset===f.asset.id));
  await f.api('draft/leave',{});
  state=(await f.api('draft/open',{id:f.draftId})).state;
  assert.equal(state.project.shots.length,2);
  assert.equal(f.sessions.size,0);
});


test('WebVTT import and SRT export retain cue times through the real engine and file bridge', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const imported=await f.api('subtitle/import',{draftId:f.draftId,version:state.version,fileName:'words.vtt',
    input:'WEBVTT\n\n00:00:00.100 --> 00:00:00.400\n你好\n'});
  state=imported.state;
  const caption=state.project.concat.view.timelines.flatMap(item=>item.clips??[]).find(item=>item.text?.content==='你好');
  assert.ok(caption);
  const output=await f.api('subtitle/export',{draftId:f.draftId,version:state.version,format:'srt',trackId:caption.trackId});
  assert.equal(await readFile(output.url,'utf8'),'1\n00:00:00,100 --> 00:00:00,400\n你好\n');
  assert.match(output.warnings.join(' '),/样式/);
  assert.equal(f.sessions.size,0);
});

test('detached audio accepts manual timing, volume, fades, speed and voice edits', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const video=state.project.shots[0].id;
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'detach_audio',args:{shot_id:video}})).state;
  const audio=state.project.audioClips[0];
  assert.ok(audio);
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:audio.id,
    volume:60,duration:.7,speed:1.1,fade_in:.1,fade_out:.1,denoise:.2}})).state;
  const clip=state.project.concat.view.timelines.flatMap(item=>item.clips??[]).find(item=>item.id===audio.id);
  assert.ok(Math.abs(clip.volume-.6)<.0001);
  assert.ok(Math.abs(clip.duration-.7)<.001);
  assert.ok(Math.abs(clip.speed-1.1)<.001);
  assert.ok(Math.abs(clip.fadeIn-.1)<.001);
  assert.ok(Math.abs(clip.fadeOut-.1)<.001);
  assert.ok(clip.voice);
  await f.api('draft/leave',{});
  const reopened=(await f.api('draft/open',{id:f.draftId})).state;
  assert.deepEqual(reopened.project.concat.document,state.project.concat.document);
});

test('real speed curve permits freeze and preserves timing map on rejected source offset', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const id=state.project.shots[0].id;
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_setClipSpeedCurve',
    args:{clipId:id,curve:[{at:0,speed:.8,slope:0},{at:1,speed:1.2,slope:0}]}})).state;
  const clip=state.project.concat.view.timelines.flatMap(item=>item.clips??[]).find(item=>item.id===id);
  assert.equal(clip.timeMap.kind,'keyed');
  const before=structuredClone(state.project);
  await assert.rejects(f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:id,offset:.1}}),/时间线上裁剪/);
  assert.deepEqual((await f.api('state')).project,before);
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:id,freeze_at:.5,duration:.2}})).state;
  assert.ok(state.project.shots.some(item=>item.kind==='image'));
});


test('speed curve and reversed media freeze the requested source frame', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t,{colorSequence:true});
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const id=state.project.shots[0].id;
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_setClipSpeedCurve',
    args:{clipId:id,curve:[{at:0,speed:.8,slope:0},{at:1,speed:1.2,slope:0}]}})).state;
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:id,freeze_at:1.5,duration:.2}})).state;
  const image=state.project.shots.find(item=>item.kind==='image');
  const asset=state.assets.find(item=>item.id===image.asset);
  const pixels=execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-i',join(f.library().drafts[0].project.concat.storageRoot,f.draftId,asset.file),
    '-frames:v','1','-vf','scale=1:1','-f','rawvideo','-pix_fmt','rgb24','pipe:1']);
  assert.ok(pixels[1]>pixels[0]+40 && pixels[1]>pixels[2]+40,'source time 1.5s is green');
  state=(await f.api('undo',{})).state;
  state=(await f.api('undo',{})).state;
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:id,reverse:true}})).state;
  state=(await f.api('manual',{draftId:f.draftId,version:state.version,name:'edit_shot',args:{shot_id:id,freeze_at:.5,duration:.2}})).state;
  const reverseImage=state.project.shots.find(item=>item.kind==='image');
  const reverseAsset=state.assets.find(item=>item.id===reverseImage.asset);
  const reversePixels=execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-i',join(f.library().drafts[0].project.concat.storageRoot,f.draftId,reverseAsset.file),
    '-frames:v','1','-vf','scale=1:1','-f','rawvideo','-pix_fmt','rgb24','pipe:1']);
  assert.ok(reversePixels[2]>reversePixels[0]+40 && reversePixels[2]>reversePixels[1]+40,'reversed source time 0.5s is blue');
});


test('video export runs real quality inspection and returns Chinese warnings', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t,{nativeRenderURL:true});
  await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]});
  const output=await f.api('export',{settings:{type:'video',gifQuality:'hd',resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false}});
  assert.ok(Array.isArray(output.qualityWarnings));
  assert.ok(!output.qualityWarnings.some(item=>item.code==='quality_check_failed'),JSON.stringify(output.qualityWarnings));
});

test('AI subtitle export creates a shareable file attachment scoped to the selected clip', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const video=state.project.shots[0].id;
  state=(await f.api('subtitle/import',{draftId:f.draftId,version:state.version,fileName:'words.srt',
    input:'1\n00:00:00,100 --> 00:00:00,400\nAI 字幕'})).state;
  const caption=state.project.shots.find(item=>item.kind==='text');
  f.setAnswer(async()=>({tool_calls:[tool('concat_subtitles_export',{trackId:caption.trackId,format:'vtt'})]}));
  await f.api('chat',{draftId:f.draftId,id:'subtitle-export-job',targetId:video,text:'导出这段的字幕为 VTT'});
  const done=await waitFor(f.api,current=>current.history?.some(item=>item.attachment) || current.jobs.find(job=>job.id==='subtitle-export-job')?.status==='failed');
  const job=done.jobs.find(item=>item.id==='subtitle-export-job');
  assert.notEqual(job?.status,'failed',job?.error);
  const attachment=done.history.at(-1).attachment;
  assert.equal(attachment.filename,'captions.vtt');
  assert.match(await readFile(attachment.url,'utf8'),/WEBVTT\n\n00:00:00\.100 --> 00:00:00\.400\nAI 字幕/);
  assert.ok(attachment.warnings.length);
});

test('effect panel batch preserves the effect chain and renders animation', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  let state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const clipId=state.project.shots[0].id;
  const effects=[{id:'concat.exposure',params:{stops:0},enabled:true},
    {id:'concat.duotone',params:{shadows:65535,highlights:65535,amount:100},enabled:false}];
  const failedBatch={draftId:f.draftId,version:state.version,name:'concat_edit_batch',args:{commands:[
    {op:'updateClip',clipId,patch:{videoEffects:effects}},
    {op:'setEffectKey',clipId,entry:0,key:'stops',at:0,value:0,ease:[0,0,1,1]}
  ]}};
  const before=structuredClone(state.project.concat.document);
  await assert.rejects(f.api('concat/manual',failedBatch),/no effect/);
  assert.deepEqual((await f.api('state')).project.concat.document,before);
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_updateClip',
    args:{clipId,patch:{videoEffects:effects}}})).state;
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_batch',args:{commands:[
    {op:'updateClip',clipId,patch:{videoEffects:effects}},
    {op:'setEffectKey',clipId,entry:0,key:'stops',at:0,value:0,ease:[0,0,1,1]},
    {op:'setEffectKey',clipId,entry:0,key:'stops',at:1,value:-2,ease:[0,0,1,1]}
  ]}})).state;
  const clip=state.project.concat.view.timelines.flatMap(item=>item.clips??[]).find(item=>item.id===clipId);
  assert.equal(clip.videoEffects.length,2);
  assert.equal(clip.videoEffects[1].params.shadows,65535);
  assert.equal(clip.videoEffects[1].enabled,false);
  const output=await f.api('export',{settings:{type:'video',gifQuality:'hd',resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false}});
  const pixels=(url,time)=>execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-ss',String(time),'-i',url,'-frames:v','1','-vf','scale=1:1','-f','rawvideo','-pix_fmt','rgb24','pipe:1']);
  assert.ok(pixels(output.url,.05)[0]>pixels(output.url,.85)[0]+30,'exposure keyframes darken the red clip');
  effects[1].enabled=true;
  state=(await f.api('concat/manual',{draftId:f.draftId,version:state.version,name:'concat_edit_updateClip',
    args:{clipId,patch:{videoEffects:effects}}})).state;
  const blueOutput=await f.api('export',{settings:{type:'video',gifQuality:'hd',resolution:1080,fps:30,bitrate:'recommended',hdr:false,enhance:false}});
  const blue=pixels(blueOutput.url,.05);
  assert.ok(blue[2]>blue[0]+40 && blue[2]>blue[1]+40,'packed RGBA blue renders blue');
});

test('AI inspection samples the current clip through the real preview bridge', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t,{vision:true});
  const state=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const clipId=state.project.shots[0].id;
  let sampled=0,round=0;
  f.setAnswer(async body=>{
    if (body.model==='test-vision') {
      sampled=body.messages[0].content.filter(item=>item.type==='image_url').length;
      return {content:JSON.stringify({description:'红色画面',uncertain:false})};
    }
    if (round++===0) return {tool_calls:[tool('inspect_clip',{clipId,question:'画面是什么颜色'})]};
    return {content:'画面呈红色。'};
  });
  await f.api('chat',{draftId:f.draftId,id:'inspect-job',targetId:clipId,text:'看看这段画面'});
  const done=await waitFor(f.api,current=>current.history.some(item=>item.content==='画面呈红色。') ||
    current.jobs.find(job=>job.id==='inspect-job')?.status==='failed');
  assert.ok(done.history.some(item=>item.content==='画面呈红色。'));
  assert.equal(sampled,3);
});

test('AI corrects picture effects placed on the audio chain', {skip:!enabled,timeout:120000},async t=>{
  const f=await fixture(t);
  const initial=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
  const clipId=initial.project.shots[0].id;
  const exposure={id:'concat.exposure',params:{stops:-2},enabled:true};
  let round=0,reported=false;
  f.setAnswer(async body=>{
    round++;
    if(round===1) return {tool_calls:[tool('concat_edit_updateClip',{clipId,patch:{filters:[exposure]}})]};
    if(round===2) {
      reported=body.messages.some(message=>message.role==='tool' && message.content.includes('画面效果应放在 videoEffects'));
      return {tool_calls:[tool('concat_edit_updateClip',{clipId,patch:{videoEffects:[exposure]}})]};
    }
    return {content:'已调整画面。'};
  });
  await f.api('chat',{draftId:f.draftId,id:'effect-chain',targetId:clipId,text:'把画面调暗'});
  const state=await waitFor(f.api,current=>['ready','failed'].includes(current.jobs.find(job=>job.id==='effect-chain')?.status));
  assert.equal(state.jobs.find(job=>job.id==='effect-chain').status,'ready');
  assert.equal(reported,true);
  const pixel=url=>execFileSync('/opt/homebrew/bin/ffmpeg',['-v','error','-ss','0.2','-i',url,'-frames:v','1','-vf','scale=1:1','-f','rawvideo','-pix_fmt','rgb24','pipe:1'])[0];
  assert.ok(pixel(state.trial.originalUrl)>pixel(state.trial.url)+30);
});

test('spoken highlights use real transcription and create editable drafts with rebased subtitles',
  {skip:!enabled || !existsSync(whisperModel),timeout:120000},async t=>{
    const f=await fixture(t,{speech:true});
    const imported=(await f.api('fill/compose',{draftId:f.draftId,version:0,assetIds:[f.asset.id]})).state;
    const clipId=imported.project.shots[0].id;
    const before=(await f.api('manual',{draftId:f.draftId,version:imported.version,name:'edit_shot',
      args:{shot_id:clipId,duration:imported.project.sourceDuration-1,offset:.5}})).state;
    let chosen;
    f.setAnswer(({messages})=>{
      const replies=messages.filter(message=>message.role==='tool');
      if (!replies.length) return {tool_calls:[tool('concat_read_highlight_transcript',{clipId})]};
      const result=JSON.parse(replies.at(-1).content);
      assert.ok(result.entries?.length,JSON.stringify(result));
      const first=result.entries[0], last=result.entries.at(-1);
      chosen={first,last};
      return {tool_calls:[tool('concat_create_highlight_drafts',{clipId,
        ranges:[{first:first.index,last:last.index,title:'Editable highlight'}]})]};
    });
    await f.api('chat',{draftId:f.draftId,targetId:clipId,id:'highlights-job',text:'从口播挑一段精华，加字幕并保存草稿。'});
    const after=await waitFor(f.api,state=>state.history.some(entry=>entry.role==='assistant') || state.jobs.find(job=>job.id==='highlights-job')?.status==='failed');
    assert.match(after.history.at(-1).content,/已保存 1 条精华/,after.jobs.find(job=>job.id==='highlights-job')?.error);
    assert.deepEqual(after.project.concat.document,before.project.concat.document);
    const draft=(await f.api('drafts')).drafts.find(item=>item.name==='Editable highlight');
    assert.ok(draft);
    const result=(await f.api('draft/open',{id:draft.id})).state;
    const video=result.project.shots.find(shot=>shot.kind==='video');
    const captions=result.project.shots.filter(shot=>shot.kind==='text');
    assert.equal(video.start,0);
    assert.ok(Math.abs(video.offset-(500+chosen.first.start*1000))<=2);
    assert.ok(Math.abs(video.duration-((chosen.last.end-chosen.first.start)*1000))<=2);
    assert.equal(captions[0].start,0);
    assert.equal(captions[0].caption,chosen.first.text);
    assert.ok(captions.every(caption=>caption.start+caption.duration<=video.duration+1));
    assert.equal(f.sessions.size,0);
  });
