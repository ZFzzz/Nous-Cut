import assert from 'node:assert/strict';
import {test} from 'node:test';
import {readFile} from 'node:fs/promises';
import {activeTimeline,validateSchema} from './concat-api.mjs';
import {applyWorkflowPlan,planWorkflow,workflowTools} from './concat-workflows.mjs';

const contract=JSON.parse(await readFile(new URL('./concat-contract.json',import.meta.url),'utf8'));
const video={width:1920,height:1080,rateNum:30,rateDen:1};
const shot=(id,kind,start,duration,extra={})=>({id,mediaId:id,kind,start,duration,sourceStart:0,sourceIn:0,
  sourceEnd:duration,speed:1,trackId:kind==='audio'?'audio':'main',...extra});
const media=(id,kind,duration)=>({id,kind,path:'/assets/'+id,duration,width:1920,height:1080,hasAudio:kind!=='image'});
const view=(clips,assets)=>({activeTimelineId:'t',timelines:[{id:'t',video,clips}],media:assets});
const checkCommands=commands=>commands.forEach(command=>validateSchema(command,contract.$defs.Command,contract));

test('oral pause removal verifies gaps in the original, cut audio source and preserves unrelated clip positions',async()=>{
  const original=shot('oral','video',1,6,{sourceIn:3,sourceStart:3,sourceEnd:9});
  const following=shot('following','video',7,2);
  const state=view([original,following],[media('oral','video',10),media('following','video',2)]);
  const minimum=Array(500).fill(0);
  const maximum=Array(500).fill(0);
  maximum.fill(.3,350,400); // A second transcript gap actually contains sound.
  const requests=[];
  const removed=[];
  let tailId=0;
  const api={view:state,
    async call(request,target) {
      requests.push({request,target});
      if (request.method==='captions.transcribe') return {job:'whisper'};
      if (request.method==='media.peaks') return {min:minimum,max:maximum,perSecond:50};
      const {clipIds,time}=request.command;
      const clip=activeTimeline(state).clips.find(item=>item.id===clipIds[0]);
      const tail={...clip,id:'tail-'+(++tailId),start:time,duration:clip.start+clip.duration-time};
      activeTimeline(state).clips.push(tail);
      clip.duration=time-clip.start;
      return {createdId:tail.id};
    },
    async wait() {return {segments:[{start:0,end:1,text:'第一句'},{start:2,end:3,text:'第二句'},
      {start:5,end:6,text:'第三句'}]};},
    async edit(batch) {
      const [deletion,movement]=batch.commands;
      removed.push(...deletion.clipIds);
      const timeline=activeTimeline(state);
      timeline.clips=timeline.clips.filter(item=>!deletion.clipIds.includes(item.id));
      movement.moves.forEach(move=>{timeline.clips.find(item=>item.id===move.clipId).start=move.start;});
    }
  };
  const plan=await planWorkflow('concat_remove_speech_pauses',{}, {api,targetId:'oral'});
  assert.deepEqual(plan.evidence.pauseRanges,[[2.133,2.867]]);
  const applied=await applyWorkflowPlan(plan,{api,targetId:'oral'});
  checkCommands(applied);
  assert.equal(applied.length,4);
  assert.deepEqual(removed,['tail-2']);
  assert.equal(following.start,7);
  assert.ok(requests.every(({target})=>target==='oral'));
});

test('beat alignment uses source-to-timeline time and fits the shots without changing total duration',async()=>{
  const a=shot('a','video',0,2);
  const b=shot('b','video',2,2);
  const music=shot('music','audio',0,4,{sourceIn:5,sourceStart:5,sourceEnd:9});
  const api={view:view([a,b,music],[media('a','video',3),media('b','video',2),media('music','audio',9)]),
    async call(request) {
      assert.equal(request.method,'audio.beats');
      assert.equal(request.file,'/assets/music');
      return {beats:[{time:7.2},{time:7.8}]};
    }};
  const plan=await planWorkflow('concat_align_shots_to_beats',{}, {api});
  assert.deepEqual(plan.evidence.alignedCuts,[2.2]);
  assert.deepEqual(plan.commands.map(command=>command.op),['trimClip','moveClips','trimClip']);
  assert.equal(plan.expected[1].start+plan.expected[1].duration,4);
  checkCommands(plan.commands);
});

test('ducking uses spoken times calculated from a trimmed constant-speed voice clip',async()=>{
  const voice=shot('voice','audio',1,4,{sourceStart:2,sourceIn:2,sourceEnd:10,speed:2});
  const music=shot('music','audio',0,6,{volume:.8});
  const api={view:view([voice,music],[media('voice','audio',10),media('music','audio',6)]),
    async call(request) {
      assert.equal(request.clipId,'voice');
      return {segments:[{start:2,end:4,text:'听到的内容'}]};
    }};
  const args={musicClipId:'music',speechClipIds:['voice']};
  const plan=await planWorkflow('concat_duck_background_music',args,{api});
  checkCommands(plan.commands);
  assert.deepEqual(plan.commands.filter(key=>key.value===.24).map(key=>key.at),[2/6,3/6]);
  assert.ok(plan.commands.every(command=>command.clipId==='music'));
  await assert.rejects(planWorkflow('concat_duck_background_music',args,{api,targetId:'music'}),/整片编辑/);
  music.keys=[{property:'volume'}];
  await assert.rejects(planWorkflow('concat_duck_background_music',args,{api}),/已有音量动画/);
});

test('vertical reframe requests actual frames, validates the subject and writes editable keys',async()=>{
  const clip=shot('picture','video',0,5);
  const mediaFrames=[];
  const api={view:view([clip],[media('picture','video',5)]),async call(request) {
    assert.equal(request.method,'preview.frame');
    mediaFrames.push(request.time);
    return {png:'aGVsbG8='};
  }};
  let response={ambiguous:false,boxes:[[.2,.2,.3,.8],[.4,.2,.5,.8],[.6,.2,.7,.8]]};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{content:JSON.stringify(response)}}]})});
  try {
    const context={api,config:{url:'https://example.test',vision:'vision'}};
    const result=await planWorkflow('concat_follow_subject_vertical',{},context);
    checkCommands(result.commands);
    assert.deepEqual(mediaFrames,[.4,2.5,4.6000000000000005]);
    assert.deepEqual(result.expectedCanvas,{width:1080,height:1920});
    assert.ok(result.commands.find(key=>key.property==='offsetX'&&key.at===0).value>0);
    assert.ok(result.commands.find(key=>key.property==='offsetX'&&key.at===1).value<0);
    response={ambiguous:true,boxes:[],candidates:['左侧蓝衣人物','中间白衣人物','左侧蓝衣人物']};
    const clarification=await planWorkflow('concat_follow_subject_vertical',{},context);
    assert.equal(clarification.question.visualLocation,true);
    assert.deepEqual(clarification.question.options.map(option=>option.label),['左侧蓝衣人物','中间白衣人物']);
    response={ambiguous:false,boxes:Array(3).fill([.24,.05,.76,.95])};
    const tooWide=await planWorkflow('concat_follow_subject_vertical',{subject:'左侧蓝衣人物'},context);
    assert.deepEqual(tooWide.question.options.map(option=>option.id),['contain','fill']);
    const fit=await planWorkflow('concat_follow_subject_vertical',{framing:'contain'},context);
    checkCommands(fit.commands);
    assert.equal(fit.evidence.retainedClips,1);
    assert.equal(fit.commands.find(command=>command.op==='frameClip').framing,'fit');
    const fill=await planWorkflow('concat_follow_subject_vertical',{framing:'fill'},context);
    assert.equal(fill.commands.find(command=>command.op==='frameClip').framing,'fill');
  } finally {
    delete globalThis.nousCutProviderFetch;
  }
});

test('all automatic workflow names are unique',()=>{
  assert.equal(new Set(workflowTools.map(item=>item.function.name)).size,4);
});
