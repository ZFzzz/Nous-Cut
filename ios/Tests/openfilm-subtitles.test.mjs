import assert from 'node:assert/strict';
import {test} from 'node:test';
import {importSubtitles,exportSubtitles} from '../../ai/concat-subtitles.mjs';
import {openConcatSession} from '../../ai/concat-project.mjs';

test('WebVTT import retains cue text and timing and reports unsupported presentation',async()=>{
  const edits=[];
  const api={edit:async command=>{ edits.push(command); return {createdId:'id'+edits.length}; }};
  const result=await importSubtitles(api,{fileName:'captions.VTT',input:'WEBVTT\n\nSTYLE\n::cue {color:red}\n\n1\n00:00:01.000 --> 00:00:02.500 align:start\n<v Speaker>你好 &amp; 再见</v>\n'});
  assert.equal(result.imported,1);
  assert.equal(result.warnings.length,1);
  assert.equal(edits[1].start,1);
  assert.equal(edits[1].duration,1.5);
  assert.equal(edits[1].style.content,'你好 & 再见');
  await assert.rejects(()=>importSubtitles(api,{fileName:'bad.vtt',input:'WEBVTT\n\n00:00:02.000 --> 00:00:01.000\n坏时间\n'}),/时间无效/);
});

test('detach reports an existing muted track and missing source audio as failure',async()=>{
  const clip={id:'clip',kind:'video',mediaId:'media',muted:true};
  const view={document:{},project:{media:[{id:'media',path:'/a.mp4'}],timelines:[{clips:[clip]}]}};
  const native=async request=>request.operation==='concat.open'?{session:'s',view,mediaPaths:[{id:'asset',path:'/a.mp4'}]}:
    request.operation==='concat.call'?view:null;
  const project={concat:{document:{}}};
  let api=await openConcatSession(native,'draft',project,new Map([['asset',{hasAudio:true}]]));
  await assert.rejects(()=>api.edit({op:'detachAudio',clipId:'clip'}),/静音|已经分离/);
  api=await openConcatSession(native,'draft',project,new Map([['asset',{hasAudio:false}]]));
  await assert.rejects(()=>api.call({method:'edit.apply',command:{op:'detachAudio',clipId:'clip'}}),/没有可分离/);
});

test('beat detection persists source-time beats and marks without remapping the source',async()=>{
  const {manualConcat}=await import('../../ai/concat-project.mjs');
  const commands=[];
  const clip={id:'c',kind:'video',mediaId:'m',start:10,sourceStart:3,duration:4,speed:2};
  const api={view:{media:[{id:'m',path:'/sound.mp4'}]},clip:()=>clip,
    call:async request=>({job:'j'}),wait:async()=>({beats:[{time:4,downbeat:true,confidence:.9}],tempo:120}),
    edit:async command=>{commands.push(command);return {};},
    project:async previous=>({concat:{...previous.concat}})};
  const next=await manualConcat(api,{concat:{links:{}}},new Map(),'edit_shot',{shot_id:'c',detect_beats:true});
  assert.deepEqual(commands,[{op:'setMediaBeats',mediaId:'m',marks:'every'}]);
  assert.equal(next.concat.beatAnalyses.m.beats[0].time,4);
  assert.equal(next.concat.beatAnalyses.m.beats[0].downbeat,true);
});

test('media quality inspection is limited to the selected source',async()=>{
  const {checkConcatScope}=await import('../../ai/concat-api.mjs');
  const view={media:[{id:'m',path:'/a.mp4',kind:'video'},{id:'other',path:'/b.mp4',kind:'video'}],timelines:[{clips:[{id:'c',mediaId:'m'}]}]};
  assert.doesNotThrow(()=>checkConcatScope({method:'media.quality',file:'$asset:a'},'c',view,[{id:'a',path:'/a.mp4'}]));
  assert.throws(()=>checkConcatScope({method:'media.quality',file:'/b.mp4'},'c',view),/范围/);
});


test('subtitle export uses the chosen track and preserves complete cues within the selection',()=>{
  const view={activeTimelineId:'t',timelines:[{id:'t',tracks:[{id:'captions'},{id:'titles'}],clips:[
    {id:'v',kind:'video',trackId:'main',start:1,duration:3},
    {id:'a',kind:'text',trackId:'captions',start:1.25,duration:1,text:{content:'你好\n世界'}},
    {id:'b',kind:'text',trackId:'captions',start:3.5,duration:1,text:{content:'跨界'}},
    {id:'c',kind:'text',trackId:'titles',start:2,duration:1,text:{content:'标题'}}]}]};
  const srt=exportSubtitles(view,{trackId:'captions',format:'srt',targetId:'v'});
  assert.match(srt.text,/00:00:01,250 --> 00:00:02,250\n你好\n世界/);
  assert.doesNotMatch(srt.text,/跨界|标题/);
  assert.match(srt.warnings.join(' '),/1 条字幕未导出/);
  assert.match(exportSubtitles(view,{trackId:'captions',format:'vtt'}).text,/^WEBVTT\n\n00:00:01\.250/);
  assert.throws(()=>exportSubtitles(view,{trackId:'missing',format:'srt'}),/轨道/);
});

test('freeze maps reversed and smooth speed curves to their actual timeline positions',async()=>{
  const {manualConcat}=await import('../../ai/concat-project.mjs');
  const calls=[];
  let clip={id:'c',kind:'video',mediaId:'m',start:10,duration:4,sourceStart:2,speed:1,reversed:true,
    timeMap:{kind:'linear',sourceIn:6,speed:-1,offset:0}};
  const api={view:{media:[]},clip:()=>clip,edit:async()=>({}),call:async request=>{calls.push(request);return {};},
    project:async previous=>({concat:{...previous.concat}})};
  const project={concat:{links:{}}};
  await manualConcat(api,project,new Map(),'edit_shot',{shot_id:'c',freeze_at:5});
  assert.equal(calls.at(-1).time,11);
  clip={...clip,reversed:false,timeMap:{kind:'keyed',points:[{at:0,source:0},{at:1,source:4}],
    curves:[{kind:'smooth',leave:0,arrive:2}]}};
  await manualConcat(api,project,new Map(),'edit_shot',{shot_id:'c',freeze_at:1});
  assert.ok(Math.abs(calls.at(-1).time-12)<.0001);
  await assert.rejects(()=>manualConcat(api,project,new Map(),'edit_shot',{shot_id:'c',offset:1}),/时间线上裁剪/);
});


test('WebVTT export escapes literal markup so import retains the original text',async()=>{
  const text='A & B <tag> 3 > 2';
  const view={timelines:[{tracks:[{id:'t'}],clips:[{id:'c',trackId:'t',kind:'text',start:0,duration:1,text:{content:text}}]}]};
  const output=exportSubtitles(view,{trackId:'t',format:'vtt'});
  const edits=[];
  await importSubtitles({edit:async command=>{edits.push(command);return {createdId:'id'};}},{fileName:'test.vtt',input:output.text});
  assert.equal(edits[1].style.content,text);
});
