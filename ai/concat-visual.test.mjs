import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {test} from 'node:test';
import {converseConcat,preflightPhotoCutout,toolCatalogue} from './concat-edit.mjs';
import {editLocale,editMessage} from './edit-language.mjs';

const contract=JSON.parse(await readFile(new URL('./concat-contract.json',import.meta.url),'utf8'));
const call=(name,args)=>({id:'call',type:'function',function:{name,arguments:JSON.stringify(args)}});

test('editing model keeps the conversation language and receives a validated app locale fallback',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project};
  const question='¿Qué parte quieres recortar?';
  globalThis.nousCutProviderFetch=async(_url,options)=>{
    const {messages}=JSON.parse(options.body);
    assert.match(messages[0].content,/language of the user’s latest editing request/);
    assert.match(messages[0].content,/use es\./);
    assert.equal(messages.at(-1).content,'Corta el vídeo');
    return {ok:true,json:async()=>({choices:[{message:{tool_calls:[call('ask_user',{question,options:[]})]}}]})};
  };
  try {
    const response=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {locale:'es-MX',text:'Corta el vídeo'},[],undefined,api,contract);
    assert.equal(response.question.title,question);
    assert.equal(editLocale('zh-HK'),'zh-Hant');
    assert.equal(editLocale('pt-PT'),'pt-BR');
    assert.equal(editLocale('unsupported'),undefined);
    assert.equal(editMessage('es-MX','trialReady'),'La prueba está lista. Reprodúcela para revisarla.');
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('visual framing asks for location without vision and refuses unverified edits',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}],media:[]};
  const api={links:{shot:'clip'},view,project:async()=>project,call:async request=>{
    assert.equal(request.method,'preview.frame');return {png:'aGVsbG8='};
  }};
  const job={targetId:'shot',text:'人物居中'};
  const missing=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),job,[],undefined,api,contract);
  assert.equal(missing.question.visualLocation,true);
  const calls=[call('inspect_clip',{clipId:'clip',question:'人物在哪里'}),
    call('concat_edit_setClipTransform',{clipId:'clip',offsetX:0.5}),call('ask_user',{question:'请说明人物位置',options:[]})];
  globalThis.nousCutProviderFetch=async(_url,options)=>{
    const body=JSON.parse(options.body);
    return {ok:true,json:async()=>({choices:[{message:body.model==='vision'?{content:'{"description":"看不清","uncertain":true}'}:{tool_calls:[calls.shift()]}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit',vision:'vision'},project,new Map(),job,[],undefined,api,contract);
    assert.equal(result.question.title,'请说明人物位置');
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('selected clip allows styling only captions created for it during this task',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:2},
    {id:'existing',kind:'text',trackId:'old',start:0,duration:1}]}]};
  const scopes=[];
  const api={links:{shot:'clip'},view,project:async()=>({...project,concat:{...project.concat,document:{count:view.timelines[0].clips.length}}}),
    call:async(request,scope)=>{
      scopes.push(scope);
      if (request.method==='captions.place') {
        view.timelines[0].clips.push({id:'new-caption',kind:'text',trackId:'captions',start:0,duration:1});
        return {createdId:'captions',project:structuredClone(view)};
      }
      assert.equal(request.command.clipId,'new-caption');
      assert.equal(scope,'new-caption');
      return {};
    }};
  const replies=[call('concat_captions_place',{clipId:'clip',segments:[{start:0,end:1,text:'你好'}]}),
    call('concat_edit_updateClip',{clipId:'new-caption',patch:{opacity:0.8}}),
    call('concat_edit_updateClip',{clipId:'existing',patch:{opacity:0.8}}),
    call('ask_user',{question:'请选择下一步',options:[]})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {targetId:'shot',text:'为当前片段添加字幕'},[],undefined,api,contract);
    assert.equal(result.question.title,'请选择下一步');
    assert.deepEqual(scopes,['clip','new-caption']);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('read-only tool calls cannot claim that an edit was completed',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>[{id:'concat.adjust'}]};
  const replies=[call('concat_catalogue_list',{}),null,null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'已经调亮画面。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'调亮一点'},[],undefined,api,contract);
    assert.equal(result.answer,'本次未修改作品。');
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('selected voice output can only enter a newly created track',async()=>{
  for (const trackId of ['new-track','existing-track']) {
    let changed=false,speechCalls=0;
    const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
    const assets=new Map([['source',{id:'source',file:'source.wav',kind:'audio'}]]);
    const view={activeTimelineId:'t',media:[{id:'source-media',path:'/draft/source.wav',kind:'audio'}],
      timelines:[{id:'t',clips:[{id:'clip',mediaId:'source-media',kind:'audio',start:2,duration:5}]}]};
    const api={links:{shot:'clip'},view,project:async()=>({...project,concat:{...project.concat,document:{changed}}}),
      call:async request=>{
        if (request.method==='speech.clone') {speechCalls++;return {file:'/voice.wav'};}
        if (request.method==='media.import') {view.media.push({id:'voice',path:'/voice.wav',kind:'audio',duration:2});return {createdId:'voice'};}
        if (request.command.op==='addTrack') return {createdId:'new-track'};
        changed=true;return {};
      }};
    const replies=[call('concat_speech_clone',{file:'$asset:source',model:'m',text:'Hello'}),
      call('concat_media_import',{file:'/voice.wav'}),call('concat_edit_addTrack',{}),
      call('concat_edit_addClip',{mediaId:'voice',trackId,start:2}),
      call('concat_speech_clone',{text:'Hello',model:'m',file:'$asset:source'}),null];
    globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:replies[0]?{tool_calls:[replies.shift()]}:(replies.shift(),{content:'完成'})}]})});
    try {
      const result=converseConcat({url:'https://example.test',edit:'edit'},project,assets,{targetId:'shot',text:'克隆声音配音'},[],undefined,api,contract);
      if (trackId==='new-track') {assert.ok((await result).project);assert.equal(speechCalls,1);}
      else await assert.rejects(result,/新音轨/);
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});

test('plan only completes after a real successful operation and pauses for a question',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image',start:0,duration:1}]}]};
  const api={links:{shot:'clip'},view,project:async()=>project};
  const replies=[call('set_edit_plan',{steps:['查看画面','调整画面']}),call('update_edit_step',{index:1,action:'start'}),
    call('update_edit_step',{index:1,action:'complete'}),call('ask_user',{question:'请选择位置',options:[]})];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {targetId:'shot',text:'调整画面'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(result.question.title,'请选择位置');
    assert.equal(progress.at(-1).steps[0].status,'running');
    assert.equal(progress.at(-1).steps[1].status,'planned');
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('repeating a plan start or completion preserves its evidence',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>[{id:'concat.adjust'}]};
  const replies=[call('set_edit_plan',{steps:['查询效果'],kinds:['inspect']}),call('update_edit_step',{index:1,action:'start'}),
    call('concat_catalogue_list',{}),call('update_edit_step',{index:1,action:'start'}),
    call('update_edit_step',{index:1,action:'complete'}),call('update_edit_step',{index:1,action:'complete'}),
    call('ask_user',{question:'下一步',options:[]})];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'查询效果'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(progress.at(-1).steps[0].status,'completed');
    assert.ok(progress.at(-1).steps[0].evidence.includes('inspect'));
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('completed speech transcription counts as inspection in a plan',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]};
  const api={view,links:{shot:'clip'},project:async()=>project,call:async()=>({segments:[{start:0,end:1,text:'你好'}]})};
  const replies=[call('set_edit_plan',{steps:['识别讲话','添加字幕'],kinds:['inspect','edit']}),
    call('update_edit_step',{index:1,action:'start'}),call('concat_captions_transcribe',{clipId:'clip',model:'m'}),
    call('update_edit_step',{index:1,action:'complete'}),call('update_edit_step',{index:2,action:'start'}),
    call('ask_user',{question:'下一步',options:[]})];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{targetId:'shot',text:'识别并添加字幕'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(progress.at(-1).steps[0].status,'completed');
    assert.equal(progress.at(-1).steps[1].status,'running');
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('an inspection step accepts a real catalogue read after it starts',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>[{id:'concat.adjust'}]};
  const replies=[call('set_edit_plan',{steps:['查询可用的亮度调节效果参数'],kinds:['inspect']}),
    call('update_edit_step',{index:1,action:'start'}),call('concat_catalogue_list',{}),
    call('update_edit_step',{index:1,action:'complete'}),null];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'查询完成。'}}]})};
  };
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'查询亮度调节参数'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(progress.at(-1).steps[0].status,'completed');
    assert.ok(progress.at(-1).steps[0].evidence.includes('inspect'));
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a catalogue read after planning can complete an inspection before its start marker',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>[{id:'concat.adjust'}]};
  const replies=[call('set_edit_plan',{steps:['查询可用的亮度调整效果参数'],kinds:['inspect']}),
    call('concat_catalogue_list',{}),call('update_edit_step',{index:1,action:'complete'}),null];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'查询完成。'}}]})};
  };
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'查询亮度调节参数'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(progress.at(-1).steps[0].status,'completed');
    assert.ok(progress.at(-1).steps[0].evidence.includes('inspect'));
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('an unfinished second edit is reported after the model stops',async()=>{
  const project={shots:[],canvas:{width:96,height:96},concat:{document:{volume:1}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1,volume:1}]}]};
  const api={view,project:async()=>({canvas:project.canvas,concat:{document:{volume:view.timelines[0].clips[0].volume}}}),
    call:async()=>{view.timelines[0].clips[0].volume=0.5;return {};}};
  const replies=[call('set_edit_plan',{steps:['降低音量','提高亮度']}),call('update_edit_step',{index:1,action:'start'}),
    call('concat_edit_updateClip',{clipId:'clip',patch:{volume:0.5}}),call('update_edit_step',{index:1,action:'complete'}),null,null,null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'降低音量并提高亮度'},[],undefined,api,contract);
    assert.match(result.warning,/未完成：提高亮度/);
    assert.equal(result.project.concat.document.volume,0.5);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('viewing a frame or saving cannot complete a brightness edit step',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},
    project:async()=>project,call:async request=>request.method==='preview.frame'?{png:'aGVsbG8='}:{}};
  for (const evidence of [call('inspect_clip',{clipId:'clip',question:'查看画面'}),call('concat_project_save',{})]) {
    const replies=[call('set_edit_plan',{steps:['提亮画面']}),call('update_edit_step',{index:1,action:'start'}),evidence,
      call('update_edit_step',{index:1,action:'complete'}),call('ask_user',{question:'请继续',options:[]})];
    const requests=[];
    globalThis.nousCutProviderFetch=async(_url,options)=>{
      const body=JSON.parse(options.body);
      if (body.model==='vision') return {ok:true,json:async()=>({choices:[{message:{content:'{"description":"画面较暗","uncertain":false}'}}]})};
      requests.push(body);
      return {ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})};
    };
    try {
      await converseConcat({url:'https://example.test',edit:'edit',vision:'vision'},project,new Map(),{text:'提亮画面'},[],undefined,api,contract);
      const responses=requests.at(-1).messages.filter(message=>message.role==='tool').map(message=>JSON.parse(message.content));
      assert.match(responses[3].error,/成功执行/);
    } finally { delete globalThis.nousCutProviderFetch; }
  }
});

test('a resumed plan preserves completed steps and rejects changing the plan',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},project:async()=>project};
  const replies=[call('set_edit_plan',{steps:['查看画面','调整画面']}),
    call('set_edit_plan',{steps:['删除画面']}),call('update_edit_step',{index:2,action:'start'}),
    call('update_edit_step',{index:2,action:'complete'}),call('ask_user',{question:'请选择位置',options:[]})];
  const requests=[],progress=[];
  globalThis.nousCutProviderFetch=async(_url,options)=>{
    requests.push(JSON.parse(options.body));
    return {ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})};
  };
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'调整画面',steps:[{id:'1',title:'查看画面',status:'completed',evidence:['visual']},
        {id:'2',title:'调整画面',status:'paused'}]},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(progress[0].steps[0].status,'completed');
    assert.equal(progress[0].steps[1].status,'planned');
    assert.equal(progress.at(-1).steps[1].status,'running');
    const responses=requests.at(-1).messages.filter(message=>message.role==='tool').map(message=>JSON.parse(message.content));
    assert.equal(responses[0].accepted,true);
    assert.match(responses[1].error,/已有计划/);
    assert.match(responses[3].error,/成功执行/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a successful read clears an earlier invalid call to the same tool',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>[]};
  const replies=[call('concat_clips_bounds',{clipId:'invalid'}),call('concat_clips_bounds',{}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'当前没有边界。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'查看边界'},[],undefined,api,contract);
    assert.equal(result.answer,'本次未修改作品。\n当前没有边界。');
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('special tools recover from invalid arguments only after the same tool succeeds',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},
    project:async()=>project,call:async()=>({})};
  const cases=[
    [call('set_edit_plan',{steps:[]}),call('set_edit_plan',{steps:['查看画面']})],
    [call('set_edit_plan',{steps:['查看画面']}),call('update_edit_step',{index:'1',action:'start'}),call('update_edit_step',{index:1,action:'start'})],
    [call('inspect_clip',{clipId:'clip',question:''}),call('inspect_clip',{clipId:'clip',question:'素材信息'})],
    [call('concat_tools',{names:'invalid'}),call('concat_tools',{query:'音量'})],
  ];
  for (const sequence of cases) {
    const replies=[...sequence,call('concat_project_get',{}),null];
    globalThis.nousCutProviderFetch=async()=>{
      const next=replies.shift();
      return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'查看完成。'}}]})};
    };
    try {
      const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'查看素材'},[],undefined,api,contract);
      assert.match(result.answer,/查看完成。/);
    } finally { delete globalThis.nousCutProviderFetch; }
  }
});

test('a successful tool does not clear another tool error or a semantic failure',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({})};
  const cases=[
    [call('concat_tools',{names:'invalid'}),call('concat_project_get',{})],
    [call('set_edit_plan',{steps:[]}),call('set_edit_plan',{steps:['查看画面']}),
      call('set_edit_plan',{steps:[]}),call('set_edit_plan',{steps:['修改画面']})],
    [call('update_edit_step',{index:'1',action:'start'}),call('update_edit_step',{index:1,action:'start'})],
  ];
  for (const sequence of cases) {
    const replies=[...sequence,null];
    globalThis.nousCutProviderFetch=async()=>{
      const next=replies.shift();
      return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
    };
    try {
      await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'查看素材'},[],undefined,api,contract),/部分操作执行失败/);
    } finally { delete globalThis.nousCutProviderFetch; }
  }
});

test('a successful matching freeze recovers a failed freeze command',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{before:true}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:2}]}]};
  const api={links:{shot:'clip'},view,project:async()=>({concat:{document:{clipCount:view.timelines[0].clips.length}}}),call:async request=>{
    if(request.method==='edit.apply') throw new Error('A freeze frame of a video needs its still.');
    view.timelines[0].clips.push({id:'still',kind:'image',start:1,duration:1});
    return {createdId:'still'};
  }};
  const replies=[call('concat_edit_freezeFrame',{clipId:'clip',time:1}),call('concat_clips_freeze',{clipId:'clip',time:1}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'已定格。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'在一秒处定格'},[],undefined,api,contract);
    assert.deepEqual(result.operations,['clips.freeze']);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a failed diagnostic stays visible when a later edit changes the project',async()=>{
  const project={shots:[],concat:{document:{before:true}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1,volume:1}]}]};
  const api={view,project:async()=>({concat:{document:{volume:view.timelines[0].clips[0].volume}}}),call:async request=>{
    if (request.method==='clips.bounds') throw new Error('无法测量字幕');
    view.timelines[0].clips[0].volume=0.5;
    return {};
  }};
  const replies=[call('concat_clips_bounds',{}),call('concat_edit_updateClip',{clipId:'clip',patch:{volume:0.5}}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'检查字幕有没有超出画面，再降低音量'},[],undefined,api,contract);
    assert.match(result.warning,/concat_clips_bounds.*无法测量字幕/);
    assert.equal(result.project.concat.document.volume,0.5);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('an unchanged frameClip succeeds only when the actual geometry already fits',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const clip={id:'clip',kind:'video',mediaId:'media',start:0,duration:1,scale:1,stretchX:1,stretchY:1,
    offsetX:0,offsetY:0,rotation:0,keys:[]};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[clip],video:{width:96,height:96}}],
    media:[{id:'media',width:96,height:96}]},project:async()=>project,call:async()=>({})};
  async function execute() {
    const replies=[call('concat_edit_frameClip',{clipId:'clip',framing:'fit'}),null];
    globalThis.nousCutProviderFetch=async()=>{
      const next=replies.shift();
      return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
    };
    try { return await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'适配画面'},[],undefined,api,contract); }
    finally { delete globalThis.nousCutProviderFetch; }
  }
  const result=await execute();
  assert.match(result.answer,/已经符合/);
  assert.deepEqual(result.operations,[]);
  api.view.media[0].width=192;
  await assert.rejects(execute(),/处理未改变作品/);
});

test('unchanged edits succeed only for settings verified against the clip',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const clip={id:'clip',kind:'video',start:0,duration:1,volume:0.5,muted:false,opacity:1,keys:[],speed:1,timeMap:{kind:'linear'}};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[clip]}]},project:async()=>project,call:async()=>({})};
  async function execute(name,args) {
    const replies=[call(name,args),null];
    globalThis.nousCutProviderFetch=async()=>{
      const next=replies.shift();
      return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
    };
    try { return await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'调整素材'},[],undefined,api,contract); }
    finally { delete globalThis.nousCutProviderFetch; }
  }
  for (const [name,args] of [
    ['concat_edit_updateClip',{clipId:'clip',patch:{volume:0.5}}],
    ['concat_edit_setClipSpeed',{clipId:'clip',speed:1}],
    ['concat_edit_clearClipKeys',{clipId:'clip',property:'opacity'}],
  ]) assert.match((await execute(name,args)).answer,/已符合/);
  await assert.rejects(execute('concat_edit_updateClip',{clipId:'clip',patch:{volume:0.8}}),/处理未改变作品/);
  clip.keys=[{property:'opacity',at:0,value:0.5}];
  await assert.rejects(execute('concat_edit_clearClipKeys',{clipId:'clip',property:'opacity'}),/处理未改变作品/);
});

test('a successful save returns the original project for application persistence',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({})};
  const replies=[call('concat_project_save',{}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'保存作品'},[],undefined,api,contract);
    assert.equal(result.project,project);
    assert.deepEqual(result.operations,[]);
    assert.match(result.answer,/保存/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('saving remains available with a selected clip',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip'}]}]};
  const api={links:{shot:'clip'},view,project:async()=>project,call:async(request,target)=>{
    assert.equal(request.method,'project.save');
    assert.equal(target,'clip');
    return {};
  }};
  const replies=[call('concat_project_save',{}),null];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:replies[0]?{tool_calls:[replies.shift()]}:(replies.shift(),{content:'完成。'})}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'保存作品',targetId:'shot'},[],undefined,api,contract);
    assert.equal(result.project,project);
    assert.match(result.answer,/保存/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('saving an unchanged project can be followed by closing it',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({})};
  const replies=[call('concat_project_save',{}),call('concat_project_close',{})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'保存并关闭'},[],undefined,api,contract);
    assert.deepEqual(result.lifecycle,{action:'close',draftId:undefined});
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('saving a renamed project cannot silently discard it when closing',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({})};
  const replies=[call('concat_project_save',{name:'新名称'}),call('concat_project_close',{})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'重命名并关闭'},[],undefined,api,contract),/请先完成或取消当前试剪/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a text response cannot claim an unshared generated file was delivered',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},
    project:async()=>project,call:async()=>({job:'job'}),wait:async()=>({file:'/temporary/reversed.mp4'}),
    adoptOutput:async()=>{throw new Error('文件无法解码');}};
  const prepare=(deliver=false)=>{
    const replies=[call('concat_clips_reverse',{clipId:'clip'}),null,...(deliver?[call('deliver_generated_files',{files:['/temporary/reversed.mp4']})]:[])];
    globalThis.nousCutProviderFetch=async()=>{
      const next=replies.shift();
      return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'文件已经生成。'}}]})};
    };
  };
  try {
    prepare();
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'仅生成文件，不添加到作品'},[],undefined,api,contract),/尚未添加到作品/);
    api.adoptOutput=async file=>{assert.equal(file,'/temporary/reversed.mp4');return {url:'nouscut-file://draft/output.mp4',filename:'output.mp4'};};
    prepare(true);
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'仅生成文件，不添加到作品'},[],undefined,api,contract);
    assert.equal(result.attachments[0].url,'nouscut-file://draft/output.mp4');
    assert.deepEqual(result.operations,[]);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a model can inspect and cancel its running export without creating a trial',async()=>{
  const project={shots:[],concat:{document:{}}};
  const seen=[];
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    seen.push(request.method);
    if (request.method==='export.run') return {job:'job-1'};
    if (request.method==='export.status') return {job:'job-1',state:'running'};
    return {};
  },wait:async(started,method,options)=>{
    assert.equal(started.job,'job-1');assert.equal(method,'export.run');assert.equal(options.acceptCancelled,true);
    return {job:'job-1',state:'cancelled'};
  }};
  const replies=[call('concat_export_run',{}),call('concat_export_status',{job:'job-1'}),
    call('concat_export_cancel',{job:'job-1'}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'导出已取消。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'开始导出，查看进度后取消'},[],undefined,api,contract);
    assert.deepEqual(seen,['export.run','export.status','export.cancel']);
    assert.equal(result.answer,'任务已经取消。\n本次未修改作品。');
    assert.deepEqual(result.operations,[]);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('cancelling a job that just finished reports its real state without applying it',async()=>{
  const project={shots:[],concat:{document:{}}};
  const seen=[];
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    seen.push(request.method);
    if (request.method==='export.run') return {job:'job-1'};
    if (request.method==='export.cancel') throw new Error('no job is running');
    if (request.method==='export.status') return {job:'job-1',state:'done',output:'/tmp/completed.mp4'};
    throw new Error('unexpected request');
  },wait:async()=>{throw new Error('finished output must not be applied');}};
  const replies=[call('concat_export_run',{}),call('concat_export_cancel',{job:'job-1'}),null];
  const messages=[];
  globalThis.nousCutProviderFetch=async(_url,request)=>{
    messages.push(JSON.parse(request.body));
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'任务已完成。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'开始导出后取消'},[],undefined,api,contract);
    assert.deepEqual(seen,['export.run','export.cancel','export.status']);
    assert.deepEqual(result.operations,[]);
    assert.ok(messages.some(message=>JSON.stringify(message).includes('任务已完成，无法再取消')));
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('a failed background export cannot be adopted as a completed file',async()=>{
  const project={shots:[],concat:{document:{}}};
  let adopted=false;
  const api={view:{timelines:[]},project:async()=>project,
    call:async()=>({job:'job-1',output:'/temporary/incomplete.mp4'}),
    wait:async()=>{throw new Error('导出失败');},
    adoptOutput:async()=>{adopted=true;}};
  const replies=[call('concat_export_run',{}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'导出作品'},[],undefined,api,contract),/导出失败/);
    assert.equal(adopted,false);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('two completed separated audio files are both adopted for sharing',async()=>{
  const project={shots:[],concat:{document:{}}};
  const adopted=[];
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({job:'job-1'}),
    wait:async()=>({state:'done',voice:'/tmp/voice.wav',rest:'/tmp/rest.wav'}),
    adoptOutput:async file=>{adopted.push(file);return {url:'nouscut-file://draft/'+adopted.length,filename:file.split('/').at(-1)};}};
  const replies=[call('concat_audio_separate',{file:'/tmp/source.wav'}),null,
    call('deliver_generated_files',{files:['/tmp/voice.wav','/tmp/rest.wav']})];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'等待处理。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'分别导出人声和伴奏文件'},[],undefined,api,contract);
    assert.deepEqual(adopted,['/tmp/voice.wav','/tmp/rest.wav']);
    assert.equal(result.attachments.length,2);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('generated file progress reflects processing and delivery',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({job:'job-1'}),
    wait:async()=>({state:'done',voice:'/tmp/voice.wav',rest:'/tmp/rest.wav'}),
    adoptOutput:async file=>({url:'nouscut-file://draft/'+file.split('/').at(-1),filename:file.split('/').at(-1)})};
  const replies=[call('set_edit_plan',{steps:['分离音频','交付文件']}),call('update_edit_step',{index:1,action:'start'}),
    call('concat_audio_separate',{file:'/tmp/source.wav'}),null,call('update_edit_step',{index:1,action:'complete'}),
    call('update_edit_step',{index:2,action:'start'}),call('deliver_generated_files',{files:['/tmp/voice.wav','/tmp/rest.wav']})];
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'等待处理。'}}]})};};
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'分离并交付音频'},[],undefined,api,contract,event=>progress.push(event));
    assert.equal(result.attachments.length,2);
    assert.deepEqual(progress.at(-1).steps.map(step=>step.status),['completed','completed']);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('an export request cannot silently deliver an unapplied generated result',async()=>{
  const project={shots:[],concat:{document:{}}};
  let adopted=false;
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({job:'job-1'}),
    wait:async()=>({state:'done',file:'/tmp/voice.wav'}),adoptOutput:async()=>{adopted=true;}};
  const replies=[call('concat_audio_isolate',{file:'/tmp/source.wav'}),null,null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'提取人声放回时间线，再导出作品'},[],undefined,api,contract),/尚未添加到作品/);
    assert.equal(adopted,false);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('generated file delivery cannot silently skip other calls in the same response',async()=>{
  const project={shots:[],concat:{document:{}}};
  let adopted=false;
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({job:'job-1'}),
    wait:async()=>({state:'done',file:'/tmp/voice.wav'}),adoptOutput:async()=>{adopted=true;}};
  const replies=[{tool_calls:[call('concat_audio_isolate',{file:'/tmp/source.wav'})]},{content:'等待处理'},
    {tool_calls:[call('deliver_generated_files',{files:['/tmp/voice.wav']}),call('concat_project_get',{})]}];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:replies.shift()}]})});
  try {
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'提取音频文件并检查作品'},[],undefined,api,contract),/单独交付/);
    assert.equal(adopted,false);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('AI beat analysis follows the matching media into the trial project',async()=>{
  const project={shots:[],concat:{document:{marks:null}}};
  const view={media:[{id:'media',path:'/app/source.wav'}],timelines:[]};
  let marks=null;
  const api={view,project:async()=>({shots:[],concat:{document:{marks}}}),
    call:async request=>{if(request.method==='audio.beats') return {job:'job-1'}; marks='every'; return {};},
    wait:async()=>({state:'done',beats:[{time:0.5,downbeat:true}],tempo:120})};
  const replies=[call('concat_audio_beats',{file:'$asset:source'}),null,
    call('concat_edit_setMediaBeats',{mediaId:'media',marks:'every'}),null];
  globalThis.nousCutProviderFetch=async()=>{
    const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,
      new Map([['source',{id:'source',file:'source.wav'}]]),{text:'分析音乐节拍并显示标记'},[],undefined,api,contract);
    assert.deepEqual(result.project.concat.beatAnalyses.media,{mediaId:'media',beats:[{time:0.5,downbeat:true}],tempo:120});
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('Chinese text cannot be sent to the English voice-cloning model',async()=>{
  const project={shots:[],concat:{document:{}}};
  let invoked=false,round=0;
  const api={view:{activeTimelineId:'t',timelines:[{id:'t',clips:[]}]},project:async()=>project,call:async()=>{invoked=true;return {};}};
  const replies=[call('concat_speech_clone',{file:'/tmp/reference.wav',model:'chatterbox-turbo-q8',text:'今天出发'}),
    call('ask_user',{question:'当前仅支持英文克隆，请选择英文克隆或普通中文配音。',options:[{label:'英文克隆'},{label:'普通中文配音'}]})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies[round++]]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'用参考声音克隆朗读今天出发'},[],undefined,api,contract);
    assert.equal(invoked,false);
    assert.match(result.question.title,/英文克隆/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('subtitle export uses the selected clip and returns its file attachment',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const attachment={url:'captions.vtt',filename:'captions.vtt',warnings:['样式不会导出'],count:1};
  const api={links:{shot:'clip'},project:async()=>project,view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',start:0,duration:1}]}]},
    exportSubtitles:async(args,targetId)=>{
      assert.deepEqual(args,{trackId:'captions',format:'vtt'});
      assert.equal(targetId,'clip');
      return attachment;
    }};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[call('concat_subtitles_export',{trackId:'captions',format:'vtt'})]}}]})});
  try {
    const job={targetId:'shot',text:'导出这段字幕'};
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),job,[],undefined,api,contract);
    assert.deepEqual(result.attachment,attachment);
    assert.deepEqual(result.operations,[]);
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {...job,revisionBase:{version:1}},[],undefined,api,contract),/先应用或取消/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

test('cover creation uses the persistent native attachment and rejects unfinished trials',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,cover:async()=>({file:'cover.png',url:'nouscut-file://draft/cover.png'})};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[call('concat_project_cover',{})]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'生成封面'},[],undefined,api,contract);
    assert.equal(result.attachment.url,'nouscut-file://draft/cover.png');
    assert.equal(result.attachment.label,'分享封面图片');
    await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),
      {text:'生成封面',revisionBase:{}},[],undefined,api,contract),/先应用或取消/);
  } finally { delete globalThis.nousCutProviderFetch; }
});

async function run({vision='vision',reply,answer,purpose='cutout',clipId='clip'}={}) {
  const requests=[];
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const view={activeTimelineId:'timeline',timelines:[{id:'timeline',clips:[{id:'clip',start:2,duration:1},{id:'other',start:4,duration:1}]}]};
  const api={view,links:{shot:'clip'},project:async()=>({concat:{document:{}}}),call:async request=>{
    assert.equal(request.method,'preview.frame');
    assert.equal(request.time,2.1);
    return {png:'aGVsbG8=',width:768,height:432};
  }};
  globalThis.nousCutProviderFetch=async (_url,options)=>{
    const body=JSON.parse(options.body);
    requests.push(body);
    const message=body.model==='vision' ? {content:JSON.stringify(reply)} : requests.filter(item=>item.model==='edit').length===1 ?
      {tool_calls:[call('analyze_visual_target',{clipId,purpose,question:'请选择人物'})]} : answer ?? {content:'分析完成'};
    return {ok:true,json:async()=>({choices:[{message}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test/chat/completions',edit:'edit',vision},project,new Map(),
      {targetId:'shot',text:'抠出人物'},[],undefined,api,contract);
    return {result,requests};
  } finally { delete globalThis.nousCutProviderFetch; }
}

test('vision receives the frame and the editing model receives only validated observations',async()=>{
  const {result,requests}=await run({reply:{description:'一名人物',ambiguous:false,candidates:[{label:'人物',box:[0.1,0.1,0.8,0.9]}]}});
  assert.equal(requests.length,3);
  assert.match(requests[1].messages[0].content[1].image_url.url,/^data:image\/png;base64,/);
  assert.ok(!JSON.stringify(requests[2]).includes('aGVsbG8='));
  assert.equal(JSON.parse(requests[2].messages.at(-1).content).candidates.length,1);
  assert.ok(result.question);
});

test('missing, ambiguous or malformed vision results require selection',async()=>{
  for (const input of [{vision:''},{reply:{description:'多人',ambiguous:true,candidates:[]}},
    {reply:{description:'人物',ambiguous:false,candidates:[{label:'人物',box:[-1,0,1,1]}]}},
    {purpose:'erase',reply:{description:'路人',ambiguous:false,candidates:[{label:'路人',box:[0,0,1,1]}]}}]) {
    const {result}=await run(input);
    assert.deepEqual(result.question.visualTarget,{clipId:'shot',purpose:input.purpose??'cutout',sourceAssetId:'source',
      ...(input.purpose==='erase'?{}:{quality:'refined'})});
  }
});

test('framing observations can guide translation but cannot supply a source mask',async()=>{
  const {requests}=await run({purpose:'framing',reply:{description:'一名人物',ambiguous:false,
    candidates:[{label:'人物',box:[0.1,0.2,0.3,0.8]}]}});
  const observation=JSON.parse(requests[2].messages.at(-1).content);
  assert.deepEqual(observation.candidates[0].box,[0.1,0.2,0.3,0.8]);
  assert.match(observation.message,/相对平移/);
  assert.match(observation.message,/不能用作源图画笔或蒙版/);
  const {result}=await run({purpose:'framing',reply:{description:'不清楚',ambiguous:true,candidates:[]}});
  assert.equal(result.question.visualLocation,true);
  assert.equal(result.question.visualTarget,undefined);
});

test('selection cannot exceed the selected clip',async()=>{
  await assert.rejects(run({clipId:'other'}),/超出当前素材范围/);
});

test('visual selection is bound to the question, source and current draft assets',async()=>{
  const {answerJob}=await import('./edit-session.mjs');
  const project={shots:[{id:'shot',asset:'source'}]};
  const assets=[{id:'source',kind:'image',file:'a'.repeat(32)+'.png'},
    {id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}];
  const selection={clipId:'shot',purpose:'cutout',sourceAssetId:'source',maskAssetId:'mask'};
  const job=()=>({id:'job',targetId:'shot',text:'抠出人物',status:'question',revision:3,question:{title:'选择人物',options:[],visualTarget:{clipId:'shot',purpose:'cutout'}}});
  const selected=job();
  answerJob(selected,{revision:3,visualSelection:selection},project,assets);
  assert.deepEqual(selected.visualSelection,selection);
  assert.equal(selected.status,'queued');
  assert.throws(()=>answerJob(job(),{revision:2,visualSelection:selection},project,assets),/更新/);
  assert.throws(()=>answerJob(job(),{revision:3,visualSelection:{...selection,purpose:'erase'}},project,assets),/不匹配/);
  assert.throws(()=>answerJob(job(),{revision:3,visualSelection:selection},{shots:[{id:'shot',asset:'changed'}]},assets),/改变/);
  assert.throws(()=>answerJob(job(),{revision:3,visualSelection:selection},project,assets.slice(0,1)),/选区图片/);
  assert.throws(()=>answerJob(job(),{revision:3,visualSelection:selection},project,[assets[0],{...assets[1],visualMask:false}]),/选区图片/);
  assert.throws(()=>answerJob(job(),{revision:3,visualSelection:selection},project,[{...assets[0],kind:'video'},assets[1]]),/仅支持图片|支持图片/);
});

test('a simple selected-photo cutout asks locally with verified source mapping',()=>{
  const source={id:'source',kind:'image',file:'a'.repeat(32)+'.png'};
  const assets=new Map([[source.id,source]]);
  const path='/draft/'+source.file;
  const view={activeTimelineId:'t',media:[{id:'media',path}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]};
  const project={shots:[{id:'shot',asset:source.id,kind:'image'}],
    concat:{links:{shot:'clip'},mediaPaths:[{id:source.id,path}],view}};
  const config={edit:'edit'};
  const job={targetId:'shot',text:'帮我把这张照片里的人物抠出来！'};
  const expected={clipId:'shot',purpose:'cutout',sourceAssetId:source.id,quality:'refined'};
  const nativeSignal={aborted:false,addEventListener(){},removeEventListener(){}};
  const result=preflightPhotoCutout(config,project,assets,job,nativeSignal);
  assert.deepEqual(result.question.visualTarget,expected);
  assert.deepEqual(result.question.options,[]);
  assert.deepEqual(preflightPhotoCutout(config,{shots:project.shots},assets,job).question.visualTarget,expected);
  assert.equal(preflightPhotoCutout({},project,assets,job),undefined);
  assert.equal(preflightPhotoCutout(config,project,assets,{...job,targetId:null}),undefined);
  assert.equal(preflightPhotoCutout(config,project,assets,{...job,text:'把人物抠出来，再换个背景'}),undefined);
  assert.equal(preflightPhotoCutout(config,project,assets,{...job,text:'用标准质量抠图'}),undefined);
  assert.equal(preflightPhotoCutout(config,project,new Map([[source.id,{...source,kind:'video'}]]),job),undefined);
  assert.equal(preflightPhotoCutout(config,project,new Map([[source.id,{...source,visualMask:true}]]),job),undefined);
  const changed=structuredClone(project);
  changed.concat.mediaPaths[0].path='/another-draft/'+source.file;
  assert.equal(preflightPhotoCutout(config,changed,assets,job),undefined);
  assert.throws(()=>preflightPhotoCutout(config,project,assets,job,{...nativeSignal,aborted:true}),/剪辑已打断/);
});

test('a confirmed simple photo cutout applies once and produces a trial without a provider call',async()=>{
  const {answerJob}=await import('./edit-session.mjs');
  const source={id:'source',kind:'image',file:'a'.repeat(32)+'.png'};
  const mask={id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:source.id,
    visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3};
  const assets=new Map([[source.id,source],[mask.id,mask]]);
  const path='/draft/'+source.file;
  const view={activeTimelineId:'t',media:[{id:'media',path}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]};
  const project={shots:[{id:'shot',asset:source.id,kind:'image'}],
    concat:{links:{shot:'clip'},mediaPaths:[{id:source.id,path}],view,document:{cutout:false}}};
  const config={url:'https://example.test',edit:'edit'};
  const job={id:'job',targetId:'shot',status:'question',revision:3,text:'把人物抠出来'};
  job.question=preflightPhotoCutout(config,project,assets,job).question;
  const selection={clipId:'shot',purpose:'cutout',sourceAssetId:source.id,maskAssetId:mask.id};
  answerJob(job,{revision:3,visualSelection:selection},project,assets);
  const calls=[];
  const api={view,project:async()=>({...project,concat:{...project.concat,document:{cutout:calls.length===1}}}),
    call:async (request,clipId)=>{calls.push({request,clipId});return {applied:true};}};
  globalThis.nousCutProviderFetch=async()=>{assert.fail('A confirmed simple cutout should not call the provider');};
  try {
    const nativeSignal={aborted:false,addEventListener(){},removeEventListener(){}};
    const result=await converseConcat(config,project,assets,job,[],nativeSignal,api,contract);
    assert.deepEqual(calls,[{request:{method:'media.cutout',clipId:'clip',file:'$asset:source',mask:'$asset:mask',still:true,quality:'refined'},clipId:'clip'}]);
    assert.deepEqual(result.operations,['media.cutout']);
    assert.equal(result.project.concat.document.cutout,true);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('select visual target accepts cutout quality without a fabricated mask',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}]]);
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',media:[{id:'media',path:'/draft/'+ 'a'.repeat(32)+'.png'}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]},project:async()=>project};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[call('select_visual_target',
    {clipId:'clip',purpose:'cutout',question:'选择人物',quality:'refined'})]}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,{targetId:'shot',text:'精细抠图'},[],undefined,api,contract);
    assert.deepEqual(result.question.visualTarget,{clipId:'shot',purpose:'cutout',sourceAssetId:'source',quality:'refined'});
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('cutout selection defaults to refined and preserves explicit standard',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}]]);
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',media:[{id:'media',path:'/draft/'+ 'a'.repeat(32)+'.png'}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]},project:async()=>project};
  for (const name of ['select_visual_target','concat_media_cutout']) {
    for (const quality of [undefined,'standard']) {
      const args={clipId:'clip',...(name==='select_visual_target'?{purpose:'cutout',question:'选择人物'}:{}),
        ...(quality?{quality}:{})};
      globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[call(name,args)]}}]})});
      try {
        const text=quality==='standard' ? '以标准质量把人物抠出来' : '精细抠图';
        const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,{targetId:'shot',text},[],undefined,api,contract);
        assert.deepEqual(result.question.visualTarget,{clipId:'shot',purpose:'cutout',sourceAssetId:'source',quality:quality??'refined'});
      } finally {delete globalThis.nousCutProviderFetch;}
    }
  }
});

test('select visual target opens the refinement brush',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}]]);
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',media:[{id:'media',path:'/draft/'+ 'a'.repeat(32)+'.png'}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]},project:async()=>project};
  globalThis.nousCutProviderFetch=async(_url,options)=>{
    const request=JSON.parse(options.body);
    const select=request.tools.find(tool=>tool.function.name==='select_visual_target');
    assert.ok(select.function.parameters.properties.purpose.enum.includes('refine'));
    return {ok:true,json:async()=>({choices:[{message:{tool_calls:[call('select_visual_target',
      {clipId:'clip',purpose:'refine',question:'请补画或擦除'})]}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,{targetId:'shot',text:'帮我补画抠像边缘'},[],undefined,api,contract);
    assert.deepEqual(result.question.visualTarget,{clipId:'shot',purpose:'refine',sourceAssetId:'source'});
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('model media tools request a trusted selection without invented files',async()=>{
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}]]);
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',media:[{id:'media',path:'/draft/'+ 'a'.repeat(32)+'.png'}],
    timelines:[{id:'t',clips:[{id:'clip',kind:'image',mediaId:'media'}]}]},project:async()=>project};
  for (const [name,purpose,quality] of [['concat_media_cutout','cutout','refined'],['concat_media_erase','erase',undefined]]) {
    globalThis.nousCutProviderFetch=async(_url,options)=>{
      const tool=toolCatalogue(contract,{targetId:'clip'}).find(item=>item.function.name===name);
      assert.deepEqual(tool.function.parameters.required,['clipId']);
      assert.equal(tool.function.parameters.properties.mask,undefined);
      assert.equal(tool.function.parameters.properties.file,undefined);
      return {ok:true,json:async()=>({choices:[{message:{tool_calls:[call(name,{clipId:'clip',...(quality?{quality}:{})})]}}]})};
    };
    try {
      const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,{targetId:'shot',text:'处理图片目标'},[],undefined,api,contract);
      assert.deepEqual(result.question.visualTarget,{clipId:'shot',purpose,sourceAssetId:'source',...(quality?{quality}:{})});
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});

test('cutout quality follows the bound selection and rejects replacement',async()=>{
  const {answerJob}=await import('./edit-session.mjs');
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}],
    ['mask',{id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}]]);
  const selection={clipId:'shot',purpose:'cutout',sourceAssetId:'source',maskAssetId:'mask'};
  const job={id:'job',targetId:'shot',status:'question',revision:3,text:'抠出人物',question:{visualTarget:{clipId:'shot',purpose:'cutout',sourceAssetId:'source',quality:'refined'}}};
  assert.throws(()=>answerJob(structuredClone(job),{revision:3,visualSelection:{...selection,quality:'standard'}},project,assets),/不匹配/);
  answerJob(job,{revision:3,visualSelection:selection},project,assets);
  assert.equal(job.visualSelection.quality,'refined');
  let dispatched;
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},
    project:async()=>({concat:{document:{changed:!!dispatched}}}),call:async request=>{dispatched=request;return {applied:true};}};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{content:'完成'}}]})});
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,assets,job,[],undefined,api,contract);
    assert.equal(dispatched.quality,'refined');
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('cutout preserves validated selection strokes and forwards only the bound strokes',async()=>{
  const {answerJob,validateVisualSelection}=await import('./edit-session.mjs');
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}],
    ['mask',{id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}]]);
  const strokes=[{tool:'brush',size:0.1,points:[[0.2,0.3],[0.4,0.5]]},{tool:'eraser',size:0.05,points:[[0.8,0.7]]}];
  const selection={clipId:'shot',purpose:'cutout',sourceAssetId:'source',maskAssetId:'mask',strokes};
  const job={id:'job',targetId:'shot',status:'question',revision:3,text:'抠出人物',question:{visualTarget:{clipId:'shot',purpose:'cutout',sourceAssetId:'source',quality:'refined'}}};
  for (const invalid of [[{...strokes[0],points:[[2,0]]}],Array(65).fill(strokes[0]),
    [{...strokes[0],points:Array(8193).fill([0.5,0.5])}],[{...strokes[0],tool:'other'}]]) {
    assert.throws(()=>answerJob(structuredClone(job),{revision:3,visualSelection:{...selection,strokes:invalid}},project,assets),/笔画无效/);
  }
  assert.throws(()=>answerJob(structuredClone(job),{revision:3,visualSelection:{...selection,sourceAssetId:'other'}},project,assets),/不匹配/);
  const eraseJob=structuredClone(job);
  eraseJob.question.visualTarget.purpose='erase';
  delete eraseJob.question.visualTarget.quality;
  assert.throws(()=>answerJob(eraseJob,{revision:3,visualSelection:{...selection,purpose:'erase'}},project,assets),/不匹配/);
  answerJob(job,{revision:3,visualSelection:selection},project,assets);
  strokes[0].points[0][0]=0.9;
  assert.equal(job.visualSelection.strokes[0].points[0][0],0.2);
  assert.throws(()=>validateVisualSelection(job,{...job.visualSelection,strokes:[]},project,assets),/不匹配/);
  let dispatched;
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},
    project:async()=>({concat:{document:{changed:!!dispatched}}}),call:async request=>{dispatched=request;return {applied:true};}};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{content:'完成'}}]})});
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,assets,job,[],undefined,api,contract);
    assert.deepEqual(dispatched.strokes,job.visualSelection.strokes);
    assert.equal(dispatched.quality,'refined');
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('refinement uses only the confirmed source-bound brush strokes',async()=>{
  const {answerJob}=await import('./edit-session.mjs');
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'},document:{revision:0}}};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}],
    ['mask',{id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}]]);
  const strokes=[{tool:'eraser',size:0.1,points:[[0.5,0.6]]}];
  const selection={clipId:'shot',purpose:'refine',sourceAssetId:'source',maskAssetId:'mask',strokes};
  const job={id:'job',targetId:'shot',status:'question',revision:3,text:'精修人物',steps:[{id:'1',title:'精修人物边缘',kind:'edit',status:'paused'}],question:{visualTarget:{clipId:'shot',purpose:'refine',sourceAssetId:'source'}}};
  assert.throws(()=>answerJob(structuredClone(job),{revision:3,visualSelection:{...selection,strokes:[{...strokes[0],points:[[2,0]]}]}},project,assets),/笔画无效/);
  answerJob(job,{revision:3,visualSelection:selection},project,assets);
  let changed=false;
  const received=[];
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},
    project:async()=>({...project,concat:{...project.concat,document:{revision:changed?1:0}}}),
    call:async request=>{received.push(request);changed=true;return {};}};
  let modelCalls=0;
  const progress=[];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:++modelCalls===1
    ? {tool_calls:[call('update_edit_step',{index:1,action:'start'})]}
    : modelCalls===2 ? {tool_calls:[call('select_visual_target',{clipId:'clip',purpose:'refine',question:'再次精修'})]}
    : modelCalls===3 ? {tool_calls:[call('concat_edit_addCutoutStroke',{clipId:'clip',stroke:strokes[0]})]}
    : modelCalls===4 ? {tool_calls:[call('select_visual_target',{clipId:'clip',purpose:'cutout',question:'再次抠像'})]}
    : modelCalls===5 ? {tool_calls:[call('concat_edit_batch',{commands:[{op:'setClipCutout',clipId:'clip',cutout:null},{op:'updateClip',clipId:'clip',patch:{opacity:0.8}}]})]}
    : modelCalls===6 ? {tool_calls:[call('update_edit_step',{index:1,action:'complete'})]} : {content:'完成'}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,job,[],undefined,api,contract,event=>{if(event.type==='plan') progress.push(event);});
    assert.equal(result.question,undefined);
    assert.equal(modelCalls,7);
    assert.equal(progress.at(-1).steps[0].status,'completed');
    assert.ok(progress.at(-1).steps[0].evidence.includes('edit'));
    assert.deepEqual(received.map(item=>item.command),[
      {op:'batch',commands:[{op:'addCutoutStroke',clipId:'clip',stroke:strokes[0]}]},
      {op:'batch',commands:[{op:'updateClip',clipId:'clip',patch:{opacity:0.8}}]}
    ]);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('verified selection is dispatched directly without exposing masks to the model',async()=>{
  const selection={clipId:'shot',purpose:'cutout',sourceAssetId:'source',maskAssetId:'mask'};
  const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}],
    ['mask',{id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}]]);
  const project={shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]};
  let dispatched;
  const api={view,links:{shot:'clip'},project:async()=>({concat:{document:{changed:!!dispatched}}}),
    call:async request=>{dispatched=request;return {job:'job'};},wait:async()=>({applied:true})};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{content:'完成'}}]})});
  const result=await converseConcat({url:'https://example.test/chat/completions',edit:'edit'},project,assets,
    {id:'job',revision:4,targetId:'shot',text:'抠出人物',visualSelection:selection},[],undefined,api,contract);
  assert.deepEqual(dispatched,{method:'media.cutout',clipId:'clip',file:'$asset:source',mask:'$asset:mask',still:true});
  assert.deepEqual(result.operations,['media.cutout']);
  delete globalThis.nousCutProviderFetch;
  await assert.rejects(converseConcat({url:'https://example.test/chat/completions',edit:'edit'},
    {...project,shots:[{id:'shot',asset:'changed'}]},assets,{id:'job',revision:4,targetId:'shot',text:'抠出人物',visualSelection:selection},[],undefined,api,contract),/改变/);
});

test('canvas scope requires an explicit option and preserves the chosen scope',async()=>{
  const {answerJob}=await import('./edit-session.mjs');
  const project={canvas:{width:96,height:96},shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
  const api={links:{shot:'clip'},view:{},project:async()=>({concat:{document:{}}})};
  const original={targetId:'shot',text:'变成竖屏',status:'question',revision:1};
  const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),original,[],undefined,api,contract);
  assert.deepEqual(result.question.options.map(option=>option.editScope),['project','clip']);
  for (const [id,expected] of [['entire',undefined],['clip','shot']]) {
    const job={...original,question:structuredClone(result.question)};
    answerJob(job,{revision:1,optionId:id},project);
    assert.equal(job.targetId,expected);
    assert.equal(job.editScope,id==='entire'?'project':'clip');
  }
  assert.throws(()=>answerJob({...original,question:result.question},{revision:1,text:'全部'},project),/选择/);
});

test('enhancement result requires a matching application even inside a batch',async()=>{
  const project={canvas:{width:100,height:100},shots:[{id:'shot',asset:'source'}]};
  const assets=new Map([['source',{id:'source',kind:'video',file:'source.mp4'}]]);
  for (const appliedClip of ['clip','other']) {
    let changed=false,round=0;
    const api={view:{media:[{id:'m',path:'/draft/source.mp4'}],activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',mediaId:'m',kind:'video'},{id:'other',mediaId:'different',kind:'video'}]}]},
      project:async()=>({...project,concat:{document:{changed}}}),
      call:async request=>{if(request.method==='video.enhance') return {file:'/draft/enhanced.mp4'}; if(request.method==='edit.apply') {changed=true; return {};} throw new Error('unexpected');}};
    const replies=[{tool_calls:[call('concat_tools',{names:['concat_video_enhance','concat_edit_batch']})]},
      {tool_calls:[call('concat_video_enhance',{file:'$asset:source'})]},
      {tool_calls:[call('concat_edit_batch',{commands:[{op:'replaceClipMedia',clipId:appliedClip,item:{path:'/draft/enhanced.mp4',name:'enhanced',kind:'video',hasAudio:true}}]})]}, {content:'完成'}];
    globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:replies[round++]}]})});
    try {
      const promise=converseConcat({url:'https://example.test',edit:'edit'},project,assets,{text:'提升画质'},[],undefined,api,contract);
      if(appliedClip==='clip') assert.deepEqual((await promise).operations,['video.enhance','batch']);
      else await assert.rejects(promise,/处理结果尚未添加/);
    } finally { delete globalThis.nousCutProviderFetch; }
  }
});

test('revising a selected cutout continues from the trial without repeating selection',async()=>{
  const {trialDecision}=await import('./edit-session.mjs');
  const base={canvas:{width:100,height:100},shots:[{id:'shot',asset:'source'}],concat:{document:{revision:0},links:{shot:'clip'}}};
  const trialProject={...base,concat:{...base.concat,document:{revision:1}}};
  const job={id:'job',targetId:'shot',status:'ready',revision:4,text:'抠出人物',visualSelection:{clipId:'shot',purpose:'cutout'}};
  const draft={project:base,jobs:[job],trial:{id:'trial',jobId:'job',base,project:trialProject,baseVersion:1}};
  trialDecision(draft,{id:'trial',decision:'revise',text:'放大一点'},()=>{});
  assert.equal(job.visualSelection,null);
  assert.equal(job.continuationText,'放大一点');
  assert.equal(job.revisionBase.project,trialProject);
  let changed=false,received=[];
  const api={view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},links:{shot:'clip'},
    project:async()=>({...trialProject,concat:{...trialProject.concat,document:{revision:changed?2:1}}}),
    call:async request=>{received.push(request);changed=true;return {};}};
  let round=0;
  globalThis.nousCutProviderFetch=async (_url,options)=>{
    const body=JSON.parse(options.body);
    if(round===0) assert.equal(body.messages.at(-1).content,'放大一点');
    return {ok:true,json:async()=>({choices:[{message:round++===0 ? {tool_calls:[call('concat_edit_setClipTransform',{clipId:'clip',scale:1.2})]} : {content:'完成'}}]})};
  };
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},trialProject,new Map(),job,[],undefined,api,contract);
    assert.deepEqual(result.operations,['setClipTransform']);
    assert.equal(received[0].command.op,'setClipTransform');
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('a known tool executes using its contract even before discovery',async()=>{
  const project={canvas:{width:100,height:100},shots:[{id:'shot',asset:'source'}]};
  let changed=false,round=0;
  const api={view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},
    project:async()=>({...project,concat:{document:{changed}}}),call:async()=>{changed=true;return {};}};
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:round++===0 ?
    {tool_calls:[call('concat_edit_frameClip',{clipId:'clip',framing:'fit'})]} : {content:'完成'}}]})});
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'适应画面'},[],undefined,api,contract);
    assert.deepEqual(result.operations,['frameClip']);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('service results are applied only to matching voice stems or caption cues',async()=>{
 const project={canvas:{width:100,height:100},shots:[{id:'shot',asset:'source'}]};
 const assets=new Map([['source',{id:'source',kind:'video',file:'source.mp4'}]]);
 const segments=[{start:0.2,end:0.7,text:'你好'}];
 const cases=[
  {name:'concat_audio_isolate',args:{file:'$asset:source'},output:{file:'/voice.wav',voice:'/voice.wav',rest:'/rest.wav',kind:'speech'},text:'提取人声',command:{op:'setClipVoice',clipId:'clip',voice:{kind:'speech',voice:1,background:0}},ok:true},
  {name:'concat_audio_separate',args:{file:'$asset:source'},output:{file:'/voice.wav',voice:'/voice.wav',rest:'/rest.wav',kind:'vocals'},text:'人声和伴奏都保留',command:{op:'setClipVoice',clipId:'clip',voice:{kind:'vocals',voice:1,background:0}},ok:false},
  {name:'concat_audio_separate',args:{file:'$asset:source'},output:{file:'/voice.wav',voice:'/voice.wav',rest:'/rest.wav',kind:'vocals'},text:'人声和伴奏都保留',command:{op:'setClipVoice',clipId:'clip',voice:{kind:'vocals',voice:1,background:1}},ok:true},
  {name:'concat_captions_transcribe',args:{clipId:'clip',model:'m'},output:{segments:[{start:0.2,end:0.3,text:' 你好 '},{start:0.4,end:0.6,text:' '}]},text:'加字幕',command:{op:'placeCaptions',look:{},cues:[{start:2.1,duration:0.2,text:'你好'}]},ok:true},
  {name:'concat_captions_transcribe',args:{clipId:'clip',model:'m'},output:{segments:[{start:-1,end:0.2,text:'开头'},{start:3,end:9,text:'结尾'},{start:5,end:6,text:'越界'}]},text:'加字幕',
    clip:{sourceStart:1,sourceEnd:5,duration:4,timeMap:{kind:'keyed',points:[{at:0,source:1},{at:0.5,source:2},{at:1,source:5}],curves:[{kind:'linear'},{kind:'linear'}]}},
    command:{op:'placeCaptions',look:{},cues:[{start:2,duration:0.4,text:'开头'},{start:5.333333,duration:0.666667,text:'结尾'}]},ok:true},
  {name:'concat_audio_separate',args:{file:'$asset:source'},output:{file:'/voice.wav',voice:'/voice.wav',rest:'/rest.wav',kind:'vocals'},text:'人声和伴奏分成两条音轨',commands:[{op:'addClip',mediaId:'voice',trackId:'t1',start:0},{op:'addClip',mediaId:'rest',trackId:'t1',start:0}],ok:false},
  {name:'concat_audio_separate',args:{file:'$asset:source'},output:{file:'/voice.wav',voice:'/voice.wav',rest:'/rest.wav',kind:'vocals'},text:'人声和伴奏分成两条音轨',commands:[{op:'addClip',mediaId:'voice',trackId:'t1',start:0},{op:'addClip',mediaId:'rest',trackId:'t2',start:0}],ok:true},
  {name:'concat_captions_transcribe',args:{clipId:'clip',model:'m'},output:{segments},text:'加字幕',command:{op:'placeCaptions',look:{},cues:[{start:2.2,duration:0.5,text:'其他'}]},ok:false},
  {name:'concat_speech_clone',args:{file:'$asset:source',model:'m',text:'Hello'},output:{file:'/voice.wav'},text:'生成配音并加入',command:{op:'addClip',mediaId:'voice',trackId:'t',start:0},ok:true}
 ];
 for(const item of cases){
  let changed=false,round=0;const api={view:{media:[{id:'m',path:'/draft/source.mp4'},{id:'voice',path:'/voice.wav'},{id:'rest',path:'/rest.wav'}],activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',mediaId:'m',kind:'video',start:2,sourceStart:0,speed:2,...item.clip}]}]},
   project:async()=>({...project,concat:{document:{changed}}}),call:async request=>{if(request.method==='edit.apply'){changed=true;return {};}return item.output;}};
  const replies=[{tool_calls:[call(item.name,item.args)]},{tool_calls:[call('concat_edit_batch',{commands:item.commands??[item.command]})]},{content:'完成'}];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:replies[round++]}]})});
  try {const promise=converseConcat({url:'https://example.test',edit:'edit'},project,assets,{text:item.text},[],undefined,api,contract);
   if(item.ok) assert.ok((await promise).project);else await assert.rejects(promise,/处理结果尚未添加/);
  } finally {delete globalThis.nousCutProviderFetch;}
 }
});

test('playhead context is available only when valid',async()=>{
 const project={canvas:{width:100,height:100},shots:[]};const api={view:{},project:async()=>({concat:{document:{}}})};
 const no=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'在这里分开'},[],undefined,api,contract);
 assert.match(no.question.title,/播放头/);
 globalThis.nousCutProviderFetch=async(_url,options)=>{const data=JSON.parse(options.body);const context=JSON.parse(data.messages[1].content);assert.equal(context.captured_playhead,2.5);assert.equal(context.context_valid,true);return {ok:true,json:async()=>({choices:[{message:{content:'请确认'}}]})};};
 try {await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'在这里分开',playhead:2.5,contextValid:true},[],undefined,api,contract);} finally {delete globalThis.nousCutProviderFetch;}
});

test('playhead answer refreshes the captured position and rejects stale state',async()=>{
 const {updateJob}=await import('./edit-session.mjs');
 const make=()=>({version:3,project:{shots:[{duration:3000}]},jobs:[]});
 const job=()=>({status:'question',revision:1,text:'在这里分开',question:{title:'定位',playheadTarget:true,options:[{id:'current',label:'用现在的位置'}]}});
 const draft=make();const current=job();updateJob(draft,current,{action:'answer',revision:1,optionId:'current',playhead:1.5,contextVersion:3});
 assert.equal(current.playhead,1.5);assert.equal(current.contextVersion,3);assert.equal(current.status,'queued');
 assert.throws(()=>updateJob(make(),job(),{action:'answer',revision:1,optionId:'current',playhead:1.5,contextVersion:2}),/播放位置/);
 assert.throws(()=>updateJob(make(),job(),{action:'answer',revision:1,optionId:'current',playhead:4,contextVersion:3}),/播放位置/);
});

test('visual continuation preserves completed brightness while allowing other fields',async()=>{
 const selection={clipId:'shot',purpose:'cutout',sourceAssetId:'source',maskAssetId:'mask'};
 const assets=new Map([['source',{id:'source',kind:'image',file:'a'.repeat(32)+'.png'}],['mask',{id:'mask',kind:'image',file:'b'.repeat(32)+'.png',visualMask:true,visualMaskSourceAssetId:'source',visualMaskClipId:'shot',visualMaskJobId:'job',visualMaskRevision:3}]]);
 const project={canvas:{width:100,height:100},shots:[{id:'shot',asset:'source'}],concat:{links:{shot:'clip'}}};
 let changed=false,round=0;const calls=[];
 const api={view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'image'}]}]},links:{shot:'clip'},
  project:async()=>({...project,concat:{...project.concat,document:{changed}}}),
  call:async request=>{calls.push(request);changed=true;return request.method==='media.cutout'?{applied:true}:{};}};
 globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:round++===0?
  {tool_calls:[call('concat_edit_updateClip',{clipId:'clip',patch:{videoEffects:[{id:'concat.adjust',params:{brightness:26,contrast:1.2}},{id:'another.filter',params:{}}],opacity:0.8}})]}:{content:'完成'}}]})});
 try {
  const result=await converseConcat({url:'https://example.test',edit:'edit'},project,assets,
   {id:'job',revision:4,targetId:'shot',text:'亮一点并抠出人物',visualSelection:selection,completedCommands:[{op:'updateClip',clipId:'clip',patch:{videoEffects:[{id:'concat.adjust',params:{brightness:15}}]}}]},[],undefined,api,contract);
  assert.deepEqual(result.operations,['media.cutout','updateClip']);
  assert.deepEqual(calls[1].command.patch,{videoEffects:[{id:'concat.adjust',params:{brightness:15,contrast:1.2}},{id:'another.filter',params:{}}],opacity:0.8});
 } finally {delete globalThis.nousCutProviderFetch;}
});

test('finished session jobs retain their type and cannot be cancelled across types or sessions',async()=>{
  const project={shots:[],concat:{document:{}}};
  const called=[];
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    called.push(request.method);
    if (request.method==='export.run') return {job:'own'};
    if (request.method==='export.status') return {job:'own',state:'done'};
    throw new Error('unexpected engine call');
  },wait:async()=>({state:'done',output:'/done.mp4'}),adoptOutput:async()=>({url:'file-url',filename:'done.mp4'})};
  const replies=[call('concat_export_run',{}),call('concat_export_status',{job:'own'}),call('concat_export_cancel',{job:'own'}),call('deliver_generated_files',{files:['/done.mp4']})];
  const messages=[];
  globalThis.nousCutProviderFetch=async(_url,request)=>{
    messages.push(JSON.parse(request.body));const next=replies.shift();
    return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'导出已完成。'}}]})};
  };
  try {
    await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'导出后取消'},[],undefined,api,contract);
    assert.deepEqual(called,['export.run','export.status']);
    assert.ok(messages.some(message=>JSON.stringify(message).includes('任务已完成，无法再取消')));
  } finally {delete globalThis.nousCutProviderFetch;}
  for (const cancel of [call('concat_export_cancel',{job:'other'}),call('concat_speech_cancel',{job:'own'})]) {
    called.length=0;
    const sequence=[call('concat_export_run',{}),cancel,null];
    globalThis.nousCutProviderFetch=async()=>{const next=sequence.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
    try {
      await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'取消'},[],undefined,api,contract));
      assert.ok(!called.some(method=>method.endsWith('.cancel')));
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});

test('matching pending caption requests reuse the same task',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  let starts=0;const results=[];
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},project:async()=>project,
    call:async request=>{if(request.method==='captions.transcribe'){starts++;return {job:'caption-job'};}throw new Error('unexpected');},
    wait:async()=>({state:'done',segments:[{start:0,end:1,text:'你好'}]})};
  const replies=[call('concat_captions_transcribe',{clipId:'clip',model:'m'}),call('concat_captions_transcribe',{clipId:'clip',model:'m'}),null,
    call('deliver_generated_files',{transcript:true})];
  globalThis.nousCutProviderFetch=async(_url,request)=>{results.push(JSON.parse(request.body));const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'等待'} }]})};};
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'只识别字幕文字'},[],undefined,api,contract);
    assert.equal(starts,1);assert.equal(result.answer,'你好');
    assert.ok(results.some(message=>JSON.stringify(message).includes('相同字幕识别任务正在运行')));
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('selected derived import can be discarded for delivery only when the document is otherwise unchanged',async()=>{
  for(const mutation of ['none','clip','other-media','mint']) {
    const baseline={media:{m1:{path:'/source.mp4'}},mint:{'0':8},items:{c1:{name:'original'}},view:{showing:'t'}};
    let document=structuredClone(baseline),adopted=false;
    const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:baseline}};
    const api={links:{shot:'clip'},view:{media:[{id:'m1',path:'/source.mp4'}],activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',mediaId:'m1',start:0,duration:1}]}]},
      project:async()=>({...project,concat:{...project.concat,document:structuredClone(document)}}),
      call:async request=>{
        if(request.method==='audio.isolate') return {file:'/voice.wav'};
        if(request.method==='media.import') {
          document.media.m9={path:request.file};document.mint['0']=9;
          if(mutation==='clip') document.items.c1.name='changed';
          if(mutation==='other-media') document.media.m1.path='/other.mp4';
          if(mutation==='mint') document.mint['0']=10;
          return {createdId:'m9'};
        }
        throw new Error('unexpected');
      },adoptOutput:async file=>{adopted=true;return {url:'file-url',filename:file.split('/').at(-1)};}};
    const replies=[call('concat_audio_isolate',{file:'/source.mp4'}),call('concat_media_import',{file:'/voice.wav'}),call('deliver_generated_files',{files:['/voice.wav']})];
    globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
    try {
      const promise=converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{targetId:'shot',text:'分离人声并单独交付'},[],undefined,api,contract);
      if(mutation==='none') {const result=await promise;assert.deepEqual(result.project.concat.document,baseline);assert.equal(adopted,true);}
      else {await assert.rejects(promise,/未应用的编辑/);assert.equal(adopted,false);}
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});

test('preview file returned by engine is eligible for delivery',async()=>{
  const project={shots:[],concat:{document:{}}};const adopted=[];
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({path:'/session/actual.png'}),
    adoptOutput:async file=>{adopted.push(file);return {url:'file-url',filename:'actual.png'};}};
  const replies=[call('concat_preview_frame',{time:0,output:'/requested.png'}),call('deliver_generated_files',{files:['/session/actual.png']})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'导出当前帧'},[],undefined,api,contract);
    assert.deepEqual(adopted,['/session/actual.png']);assert.equal(result.attachments.length,1);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('invalid engine tool arguments can be followed by a valid alternative',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async()=>({path:'/session/frame.png'}),
    adoptOutput:async()=>({url:'file-url',filename:'frame.png'})};
  const replies=[call('concat_edit_batch',{calls:[]}),call('concat_preview_frame',{time:0,output:'/requested.png'}),
    call('deliver_generated_files',{files:['/session/frame.png']})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'导出一帧'},[],undefined,api,contract);
    assert.equal(result.attachments.length,1);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('caption requests after the view changes start a separate task',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
  const view={activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1,volume:1}]}]};
  let starts=0;
  const api={links:{shot:'clip'},view,project:async()=>project,call:async request=>{
    if(request.method==='captions.transcribe') return {job:'caption-'+(++starts)};
    if(request.method==='edit.apply') {view.timelines[0].clips[0].volume=0.5;return {};}
    throw new Error('unexpected');
  },wait:async()=>({state:'done',segments:[{start:0,end:1,text:'你好'}]})};
  const replies=[call('concat_captions_transcribe',{clipId:'clip',model:'m'}),
    call('concat_edit_updateClip',{clipId:'clip',patch:{volume:0.5}}),call('concat_captions_transcribe',{clipId:'clip',model:'m'}),
    call('ask_user',{question:'接下来如何处理？',options:[]}),call('ask_user',{question:'接下来如何处理？',options:[]})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{targetId:'shot',text:'识别字幕并调整音量'},[],undefined,api,contract);assert.equal(starts,2);}
  finally {delete globalThis.nousCutProviderFetch;}
});

test('selected imports reject unregistered files before invoking the engine',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};let imports=0;
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},project:async()=>project,
    call:async request=>{if(request.method==='media.import') imports++;return {};}};
  const replies=[call('concat_media_import',{file:'/untrusted.wav'}),null];
  globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
  try {await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{targetId:'shot',text:'导入音频'},[],undefined,api,contract),/部分操作执行失败/);assert.equal(imports,0);}
  finally {delete globalThis.nousCutProviderFetch;}
});

test('an actual engine failure survives an unrelated successful read',async()=>{
  const project={shots:[],concat:{document:{}}};let adopted=false;
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    if(request.method==='audio.isolate') return {file:'/voice.wav'};
    if(request.method==='media.import') throw new Error('实际导入失败');
    if(request.method==='project.get') return {};
    throw new Error('unexpected');
  },adoptOutput:async()=>{adopted=true;}};
  const replies=[call('concat_audio_isolate',{file:'/source.wav'}),call('concat_media_import',{file:'/voice.wav'}),
    call('concat_project_get',{}),call('deliver_generated_files',{files:['/voice.wav']})];
  globalThis.nousCutProviderFetch=async()=>({ok:true,json:async()=>({choices:[{message:{tool_calls:[replies.shift()]}}]})});
  try {await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'分离音频并导入'},[],undefined,api,contract),/尚未完成/);assert.equal(adopted,false);}
  finally {delete globalThis.nousCutProviderFetch;}
});

test('explicit cancellation resolves only its own unapplied job and reports its terminal state',async()=>{
  for (const mode of ['status-done','cancel-race','cancelled']) {
    const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};
    const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},project:async()=>project,
      call:async request=>{
        if(request.method==='captions.transcribe') return {job:'j1'};
        if(request.method==='export.status') return {job:'j1',state:'done'};
        if(request.method==='captions.cancel') return {};
        throw new Error('unexpected');
      },wait:async()=>mode==='cancelled'?{state:'cancelled'}:{state:'done',segments:[]}};
    const replies=[call('concat_captions_transcribe',{clipId:'clip',model:'m'}),
      ...(mode==='status-done'?[call('concat_export_status',{job:'j1'})]:[]),call('concat_captions_cancel',{job:'j1'}),null];
    globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
    try {
      const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'识别后取消'},[],undefined,api,contract);
      assert.deepEqual(result.operations,[]);assert.match(result.answer,/本次未修改作品/);
      assert.match(result.answer,mode==='cancelled'?/已经取消/:/已完成，无法再取消/);
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});

test('cancelling one finished job leaves another job unapplied and blocking',async()=>{
  const project={shots:[{id:'shot'}],concat:{links:{shot:'clip'},document:{}}};let jobs=0;
  const api={links:{shot:'clip'},view:{activeTimelineId:'t',timelines:[{id:'t',clips:[{id:'clip',kind:'video',start:0,duration:1}]}]},project:async()=>project,
    call:async request=>{if(request.method==='captions.transcribe') return {job:'j'+(++jobs)};if(request.method==='export.status')return {state:'done'};throw new Error('unexpected');},
    wait:async()=>({state:'done',segments:[]})};
  const replies=[call('concat_captions_transcribe',{clipId:'clip',model:'m'}),call('concat_captions_transcribe',{clipId:'clip',model:'other'}),
    call('concat_export_status',{job:'j1'}),call('concat_export_status',{job:'j2'}),call('concat_captions_cancel',{job:'j1'}),null];
  globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
  try {await assert.rejects(converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'识别两次并取消一个'},[],undefined,api,contract),/尚未添加到作品/);}
  finally {delete globalThis.nousCutProviderFetch;}
});

test('a completed export cancellation can end without creating a trial',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    if(request.method==='export.run')return {job:'j1'};
    if(request.method==='export.status')return {state:'done'};
    throw new Error('unexpected');
  },wait:async()=>({state:'done',output:'/done.mp4'})};
  const replies=[call('concat_export_run',{}),call('concat_export_status',{job:'j1'}),call('concat_export_cancel',{job:'j1'}),null];
  globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
  try {const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'导出完成后取消'},[],undefined,api,contract);
    assert.deepEqual(result.operations,[]);assert.match(result.answer,/已完成，无法再取消/);assert.match(result.answer,/本次未修改作品/);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('a completed cancellation clears an earlier invalid job error',async()=>{
  const project={shots:[],concat:{document:{}}};
  const api={view:{timelines:[]},project:async()=>project,call:async request=>{
    if(request.method==='export.run')return {job:'j1'};
    if(request.method==='export.status')return {state:'done'};
    throw new Error('unexpected');
  },wait:async()=>({state:'done',output:'/done.mp4'})};
  const replies=[call('concat_export_run',{}),call('concat_export_status',{job:'j1'}),
    call('concat_export_cancel',{job:'wrong'}),call('concat_export_cancel',{job:'j1'}),null];
  globalThis.nousCutProviderFetch=async()=>{const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
  try {
    const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'导出完成后取消'},[],undefined,api,contract);
    assert.deepEqual(result.operations,[]);
    assert.match(result.answer,/已完成，无法再取消/);
  } finally {delete globalThis.nousCutProviderFetch;}
});

test('a terminal cancellation provides plan evidence without changing the job state',async()=>{
  for (const state of ['done','cancelled']) {
    const project={shots:[],concat:{document:{}}};
    const api={view:{timelines:[]},project:async()=>project,call:async request=>{
      if(request.method==='export.run')return {job:'j1'};
      if(request.method==='export.status')return {state};
      if(request.method==='export.cancel')return {};
      throw new Error('unexpected');
    },wait:async()=>({state,output:'/done.mp4'})};
    const replies=[call('concat_export_run',{}),...(state==='done'?[call('concat_export_status',{job:'j1'})]:[]),
      call('set_edit_plan',{steps:['取消任务'],kinds:['edit']}),call('update_edit_step',{index:1,action:'start'}),
      call('concat_export_cancel',{job:'wrong'}),call('update_edit_step',{index:1,action:'complete'}),
      call('concat_export_cancel',{job:'j1'}),call('update_edit_step',{index:1,action:'complete'}),null];
    const messages=[];
    globalThis.nousCutProviderFetch=async(_url,options)=>{messages.push(...JSON.parse(options.body).messages);const next=replies.shift();return {ok:true,json:async()=>({choices:[{message:next?{tool_calls:[next]}:{content:'完成。'}}]})};};
    try {
      const result=await converseConcat({url:'https://example.test',edit:'edit'},project,new Map(),{text:'取消导出'},[],undefined,api,contract);
      assert.match(result.answer,state==='done'?/已完成，无法再取消/:/已经取消/);
      assert.ok(messages.some(message=>message.content?.includes('步骤状态或执行证据不满足要求')));
      assert.ok(messages.some(message=>message.content?.includes('不要为取消重新启动同一任务')));
      assert.ok(messages.some(message=>message.content?.includes(`"state":"${state}"`)));
    } finally {delete globalThis.nousCutProviderFetch;}
  }
});
