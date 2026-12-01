import assert from 'node:assert/strict';
import {test} from 'node:test';
import {inspectClip} from './concat-inspect.mjs';
import {answerJob,trialSummary,updateJob} from './edit-session.mjs';

const clip={id:'clip',kind:'video',mediaId:'media',start:2,duration:4,timeMap:{kind:'keyed'}};
const view={activeTimelineId:'t',timelines:[{id:'t',clips:[clip]}],media:[{id:'media',width:1920,height:1080,hasAudio:true}]};

test('inspection without a vision model exposes facts without claiming visual knowledge',async()=>{
  const result=await inspectClip({}, {view},'clip','clip','人物在哪里');
  assert.equal(result.visual,null);
  assert.equal(result.facts.width,1920);
  assert.equal(result.facts.hasAudio,true);
  assert.match(result.message,/无法判断/);
  await assert.rejects(inspectClip({}, {view},'clip','other','查看'),/范围/);
});

test('inspection samples timeline frames and marks overlapping composites uncertain',async()=>{
  const times=[];
  const composite={...view,timelines:[{id:'t',clips:[clip,{id:'overlay',kind:'image',start:2.5,duration:1}]}]};
  const api={view:composite,call:async request=>{times.push(request.time);return {png:'aGVsbG8='};}};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{content:JSON.stringify({description:'可见人物',uncertain:false})}}]})});
  try {
    const result=await inspectClip({url:'https://example.test',vision:'vision'},api,'clip','clip','看构图');
    assert.deepEqual(times,[2.6,4,5.4]);
    assert.equal(result.visual.coordinateSpace,'composite');
    assert.equal(result.visual.uncertain,true);
    assert.equal(result.visual.overlappingVisuals,true);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('question revisions and trial quality state remain explicit',()=>{
  const job={status:'question',revision:1,text:'人物居中',question:{visualLocation:true,title:'请选择位置',options:[]}};
  assert.throws(()=>answerJob(job,{revision:0,text:'左侧'}, {shots:[]}),/更新/);
  answerJob(job,{revision:1,text:'人物在左侧'}, {shots:[]});
  assert.equal(job.userLocatedVisual,true);
  const unknown={status:'question',revision:1,text:'人物居中',question:{visualLocation:true,title:'请选择位置',options:[]}};
  answerJob(unknown,{revision:1,text:'我不知道'}, {shots:[]});
  assert.equal(unknown.userLocatedVisual,false);
  const trial={id:'trial',jobId:'job',operations:['trimClip'],base:{shots:[]},project:{shots:[]}};
  assert.equal(trialSummary(trial).qualityStatus,'unchecked');
  assert.equal(trialSummary({...trial,rendered:{qualityStatus:'checked',qualityWarnings:[]}}).qualityStatus,'checked');
  const changed={...trial,operations:['updateClip'],base:{shots:[{id:'clip',volume:100,brightness:0}]},
    project:{shots:[{id:'clip',volume:50,brightness:0.2,duration:1000}]}};
  assert.deepEqual(trialSummary(changed).changes,['调整音量','调整亮度']);
  const failed={id:'job',status:'failed',revision:2,steps:[{id:'1',title:'裁剪',status:'failed'}]};
  updateJob({jobs:[failed]},failed,{revision:2,action:'retry'});
  assert.deepEqual(failed.steps,[]);
});
