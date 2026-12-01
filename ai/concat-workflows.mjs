// SPDX-License-Identifier: AGPL-3.0-or-later
import { activeTimeline } from './concat-api.mjs';
import { freezeTimelineTime } from './concat-project.mjs';
import { ask } from './model.mjs';

const id = {type:'string',minLength:1};
const ids = {type:'array',minItems:1,uniqueItems:true,items:id};
const number = (minimum,maximum) => ({type:'number',minimum,maximum});
const tool = (name,description,properties,required=[]) => ({
  type:'function', function:{name,description,parameters:{type:'object',properties,required,additionalProperties:false}}
});

export const workflowTools = [
  tool('concat_remove_speech_pauses',
    '用真实转写和源音频波形找口播长停顿，保留气口，生成可继续编辑的切点。单素材模式只处理选中片段。没有指定片段且存在多个口播候选时，先请用户选择。',
    {clipId:id,minimumPause:number(.35,3),keepBreath:number(.05,.3)}),
  tool('concat_align_shots_to_beats',
    '分析实际配乐节拍，将同轨连续镜头的切点靠到附近节拍。使用配乐和镜头的真实 ID；省略时自动从一个配乐片段和主画面轨推断。需要整片编辑。',
    {musicClipId:id,clipIds:{...ids,minItems:2},maximumShift:number(.08,.5)}),
  tool('concat_duck_background_music',
    '识别实际说话区间，在独立配乐上写入可编辑的音量关键帧。需要整片编辑。可指定配乐和口播来源；只有一个配乐候选时可省略其 ID。',
    {musicClipId:id,speechClipIds:ids,volumeFactor:number(.08,.7)}),
  tool('concat_follow_subject_vertical',
    '从真实画面采样主体位置，转成 9:16 竖屏并写入可调整的构图关键帧。需要整片编辑和视觉模型。把用户确认的人物或物体传给 subject；仅在用户选择或明确要求时传 framing。',
    {subject:{type:'string',minLength:1,maxLength:120},framing:{type:'string',enum:['contain','fill'],
      description:'contain 表示保留完整画面且允许竖屏留边，fill 表示填满竖屏且允许裁掉主体边缘。'}}),
];

const eps = .002;
const close = (a,b) => Math.abs(a-b)<eps;
const end = clip => clip.start+clip.duration;
const overlap = (a,b) => a.start < end(b)-eps && b.start < end(a)-eps;
const visual = clip => clip.kind==='video' || clip.kind==='image';
const timed = clip => Number.isFinite(clip?.start) && Number.isFinite(clip.duration) && clip.duration>0;
const clamp = (value,min,max) => Math.max(min,Math.min(max,value));
const seconds = value => Number(value.toFixed(3));
const framesPerSecond = timeline => (timeline.video?.rateNum??30)/(timeline.video?.rateDen??1);

function source(view,clip) {
  return view.media?.find(item=>item.id===clip.mediaId);
}

function speed(clip) {
  const value=clip.timeMap?.speed??clip.speed??1;
  if (clip.reversed || (clip.timeMap && clip.timeMap.kind!=='linear') || !Number.isFinite(value) || value<=0) {
    throw new Error('此操作需要正向匀速素材，请选择适合的片段。');
  }
  return value;
}

function checkEditable(timeline,clip) {
  if (!timed(clip) || timeline.tracks?.find(track=>track.id===clip.trackId)?.locked) {
    throw new Error('片段时间范围无效或轨道被锁定。');
  }
}

function resolveClip(clips,chosen,predicate,message) {
  const candidates=clips.filter(clip=>timed(clip)&&predicate(clip));
  const match=chosen ? candidates.find(clip=>clip.id===chosen) : candidates.length===1 ? candidates[0] : null;
  if (!match) throw new Error(message);
  return match;
}

function speechSource(view,clip) {
  return (clip.kind==='video'||clip.kind==='audio') && source(view,clip)?.hasAudio===true;
}

async function analyze(api,request,targetId) {
  const started=await api.call(request,targetId);
  return started?.job ? api.wait(started,request.method) : started;
}

function speechSpans(segments,sourceDuration) {
  if (!Array.isArray(segments)) throw new Error('语音识别没有返回有效结果。');
  return mergeSpans(segments.filter(segment=>typeof segment?.text==='string' && segment.text.trim() &&
    Number.isFinite(segment.start)&&Number.isFinite(segment.end))
    .map(segment=>[clamp(segment.start,0,sourceDuration),clamp(segment.end,0,sourceDuration)]),0);
}

function mergeSpans(spans,gap) {
  const merged=[];
  for (const [from,to] of spans.filter(([from,to])=>to>from).sort((a,b)=>a[0]-b[0])) {
    const previous=merged.at(-1);
    if (previous && from<=previous[1]+gap) previous[1]=Math.max(previous[1],to);
    else merged.push([from,to]);
  }
  return merged;
}

async function transcribe(api,clip,targetId) {
  const rate=speed(clip);
  const result=await analyze(api,{method:'captions.transcribe',clipId:clip.id,model:'base'},targetId);
  return speechSpans(result?.segments,clip.duration*rate).map(span=>span.map(time=>clip.start+time/rate));
}

async function planPauses(args,{api,targetId},timeline) {
  const clips=timeline.clips??[];
  if (targetId && args.clipId && args.clipId!==targetId) throw new Error('剪辑范围超出当前素材。');
  const clip=resolveClip(clips,targetId??args.clipId,item=>speechSource(api.view,item),
    '请选择一段包含口播原声的素材。');
  checkEditable(timeline,clip);
  const rate=speed(clip);
  const media=source(api.view,clip);
  const sourceStart=clip.sourceIn??clip.sourceStart;
  if (!Number.isFinite(sourceStart) || !media?.path) throw new Error('无法读取当前素材的音频。');
  const affectedEnd=targetId ? end(clip) : Math.max(...clips.filter(other=>other.trackId===clip.trackId).map(end));
  const affected={start:clip.start,duration:affectedEnd-clip.start};
  if (clips.some(other=>other.id!==clip.id && overlap(affected,other) &&
      (other.soundOf || other.kind==='text' || other.kind==='transition' || visual(other) && other.trackId!==clip.trackId))) {
    throw new Error('这一段包含联动声音、字幕、叠层或转场，请选择独立口播片段后再去停顿。');
  }
  if (clip.soundOf) throw new Error('请在分离原声之前对口播片段去停顿。');
  const speech=await transcribe(api,clip,targetId);
  if (!speech.length) throw new Error('没有识别到足够的口播，无法可靠判断停顿。');
  const peaks=await api.call({method:'media.peaks',file:media.path,perSecond:50,
    ...(Number.isInteger(clip.audioStream)?{stream:clip.audioStream}:{})},targetId);
  if (!Array.isArray(peaks?.min)||!Array.isArray(peaks.max)||peaks.min.length!==peaks.max.length||
      !Number.isFinite(peaks.perSecond)||peaks.perSecond<=0) {
    throw new Error('无法读取原声音量，未确认有可安全剪除的停顿。');
  }
  const frame=1/framesPerSecond(timeline);
  const minimum=args.minimumPause??.6;
  const breath=args.keepBreath??.12;
  const gaps=[];
  for (let index=1;index<speech.length;index++) {
    const from=speech[index-1][1]+breath;
    const to=speech[index][0]-breath;
    if (to-from<Math.max(frame*2,minimum-2*breath)) continue;
    const measuredStart=sourceStart+(from-clip.start)*rate;
    const measuredEnd=sourceStart+(to-clip.start)*rate;
    const first=Math.floor(measuredStart*peaks.perSecond);
    const last=Math.ceil(measuredEnd*peaks.perSecond);
    if (first<0||last>peaks.max.length||last<=first) continue;
    const quiet=peaks.max.slice(first,last).every((high,offset)=>Number.isFinite(high)&&Number.isFinite(peaks.min[first+offset])&&
      Math.max(high,-peaks.min[first+offset])<=.025);
    if (!quiet) continue;
    const start=clip.start+Math.ceil((from-clip.start)/frame)*frame;
    const finish=clip.start+Math.floor((to-clip.start)/frame)*frame;
    if (start-clip.start>frame && end(clip)-finish>frame && finish-start>frame*2) gaps.push([start,finish]);
  }
  if (!gaps.length) return {commands:[],summary:'这段口播没有确认可剪除的长停顿。',evidence:{speechSpans:speech.length}};
  const deleted=gaps.reduce((total,[from,to])=>total+to-from,0);
  const later=targetId ? [] : clips.filter(other=>other.id!==clip.id && other.trackId===clip.trackId &&
    other.start>=end(clip)-eps).map(other=>({clipId:other.id,start:other.start-deleted,trackId:other.trackId}));
  return {commands:[],pauses:{clip,gaps,later},summary:`剪去 ${gaps.length} 段口播停顿，共 ${seconds(deleted)} 秒。`,
    evidence:{speechSpans:speech.length,removedSeconds:seconds(deleted),pauseRanges:gaps.map(span=>span.map(seconds))}};
}

function beatBoundaries(shots,beats,maximumShift,view) {
  // Choose the largest number of beat-aligned cuts, then minimize total
  // movement. Each candidate path respects the available source duration.
  let paths=[{at:end(shots.at(-1)),count:0,distance:0,next:null}];
  for (let index=shots.length-1;index>=0;index--) {
    const clip=shots[index];
    const sourceEnd=clip.sourceEnd;
    const sourceLimit=source(view,clip)?.duration;
    const available=clip.kind==='image' ? Infinity :
      Number.isFinite(sourceEnd)&&Number.isFinite(sourceLimit) ? Math.max(0,sourceLimit-sourceEnd)/speed(clip) : 0;
    const minimum=Math.min(.15,clip.duration);
    const candidates=index===0 ? [clip.start] : [...new Set([clip.start,
      ...beats.filter(time=>Math.abs(time-clip.start)<=maximumShift)])];
    paths=candidates.flatMap(at=>{
      const onBeat=index>0 && beats.includes(at);
      const best=paths.filter(path=>path.at-at>=minimum-eps && path.at-at<=clip.duration+available+eps)
        .sort((a,b)=>b.count-a.count||a.distance-b.distance)[0];
      return best ? [{at,count:best.count+Number(onBeat),distance:best.distance+Math.abs(at-clip.start),next:best}] : [];
    });
  }
  if (!paths.length) throw new Error('无法在保留镜头的前提下对齐附近节拍。');
  const boundaries=[];
  for (let path=paths[0];path;path=path.next) boundaries.push(path.at);
  return boundaries;
}

async function planBeats(args,{api,targetId},timeline) {
  if (targetId) throw new Error('自动卡点需要配乐和多个镜头，请切换为整片编辑。');
  const clips=timeline.clips??[];
  const music=resolveClip(clips,args.musicClipId,clip=>clip.kind==='audio'&&!clip.soundOf&&speechSource(api.view,clip),
    '请选择用于卡点的独立配乐片段。');
  const musicMedia=source(api.view,music);
  speed(music);
  if (!musicMedia?.path) throw new Error('无法打开配乐文件。');
  const requested=args.clipIds;
  const main=clips.find(visual)?.trackId;
  const shots=(requested ? requested.map(clipId=>clips.find(clip=>clip.id===clipId)) :
    clips.filter(clip=>visual(clip)&&clip.trackId===main&&overlap(clip,music)));
  if (shots.length<2 || shots.some(clip=>!timed(clip)||!visual(clip)) || new Set(shots.map(clip=>clip.id)).size!==shots.length) {
    throw new Error('请选择两个或更多有效的镜头。');
  }
  shots.sort((a,b)=>a.start-b.start);
  for (const [index,clip] of shots.entries()) {
    checkEditable(timeline,clip);
    if (clip.kind==='video') speed(clip);
    if (clip.trackId!==shots[0].trackId || index>0 && !close(end(shots[index-1]),clip.start)) {
      throw new Error('自动卡点需要同一轨道上连续排列的镜头。');
    }
  }
  const shotIds=new Set(shots.map(clip=>clip.id));
  const span={start:shots[0].start,duration:end(shots.at(-1))-shots[0].start};
  if (clips.some(clip=>(clip.kind==='transition'||clip.kind==='text'||shotIds.has(clip.soundOf))&&overlap(span,clip))) {
    throw new Error('选中镜头带有转场、字幕或分离原声，请选择还未添加这些效果的镜头。');
  }
  const result=await analyze(api,{method:'audio.beats',file:musicMedia.path,
    ...(Number.isInteger(music.audioStream)?{stream:music.audioStream}:{})});
  if (!Array.isArray(result?.beats)) throw new Error('配乐分析没有返回真实节拍。');
  const fps=framesPerSecond(timeline);
  const beats=[...new Set(result.beats.filter(beat=>Number.isFinite(beat?.time))
    .map(beat=>freezeTimelineTime(music,beat.time))
    .filter(time=>time>=music.start && time<=end(music)).map(time=>Math.round(time*fps)/fps))];
  if (!beats.length) throw new Error('配乐在当前时间范围没有识别出可用节拍。');
  const boundaries=beatBoundaries(shots,beats,args.maximumShift??.28,api.view);
  const positions=[];
  const shorten=[];
  const extend=[];
  const expected=[];
  for (const [index,clip] of shots.entries()) {
    const start=boundaries[index];
    const duration=boundaries[index+1]-start;
    const delta=duration-clip.duration;
    const media=source(api.view,clip);
    if (clip.kind==='video' && delta>eps && (!Number.isFinite(media?.duration)||!Number.isFinite(clip.sourceEnd)||
      clip.sourceEnd+delta*speed(clip)>media.duration+eps)) {
      throw new Error('邻近节拍超出镜头剩余源时长，请选择其他配乐或放宽素材范围。');
    }
    if (duration<=Math.min(clip.duration/2,Math.max(.035,1/fps))) throw new Error('可用节拍过于密集，无法保留完整镜头。');
    if (Math.abs(delta)>=eps) {
      const command={op:'trimClip',clipId:clip.id,edge:'end',delta,ripple:false};
      (delta<0?shorten:extend).push(command);
    }
    if (!close(start,clip.start)) positions.push({clipId:clip.id,start,trackId:clip.trackId});
    expected.push({id:clip.id,trackId:clip.trackId,start,duration});
  }
  const commands=[...shorten,...(positions.length?[{op:'moveClips',moves:positions}]:[]),...extend];
  return {commands,expected,summary:positions.length ? `已将 ${positions.length} 个镜头切点靠到实际配乐节拍。` :
    '当前镜头切点附近没有需要调整的可用节拍。',evidence:{detectedBeats:beats.length,alignedCuts:positions.map(item=>seconds(item.start))}};
}

async function planDucking(args,{api,targetId},timeline) {
  if (targetId) throw new Error('压低配乐需要同时分析口播和配乐，请切换为整片编辑。');
  const clips=timeline.clips??[];
  const music=resolveClip(clips,args.musicClipId,clip=>clip.kind==='audio'&&!clip.soundOf&&
    speechSource(api.view,clip),'请选择要压低音量的独立配乐。');
  checkEditable(timeline,music);
  if (music.muted || music.volume===0) return {commands:[],summary:'所选配乐当前已静音。',evidence:{}};
  if (music.keys?.some(key=>key.property==='volume')) throw new Error('配乐已有音量动画，请选择其他配乐或先清除该动画。');
  const voices=args.speechClipIds ? [...new Set(args.speechClipIds)].map(clipId=>clips.find(clip=>clip.id===clipId)) :
    clips.filter(clip=>clip.id!==music.id&&(clip.kind==='video'||clip.soundOf)&&timed(clip)&&
      !clip.muted&&speechSource(api.view,clip)&&overlap(clip,music));
  if (!voices.length || voices.some(clip=>!timed(clip)||clip.id===music.id||clip.muted||!speechSource(api.view,clip))) {
    throw new Error('请选择与配乐同时播放的口播音轨或视频。');
  }
  const detected=[];
  for (const voice of voices.filter(clip=>overlap(clip,music))) detected.push(...await transcribe(api,voice));
  const fade=.16;
  const spans=mergeSpans(detected.map(([from,to])=>[Math.max(from,music.start),Math.min(to,end(music))]),fade*2);
  if (!spans.length) return {commands:[],summary:'所选配乐范围内没有识别到口播。',evidence:{speechSpans:0}};
  const level=music.volume??1;
  const reduced=level*(args.volumeFactor??.3);
  const keys=new Map([[0,level],[1,level]]);
  for (const [from,to] of spans) {
    const start=(from-music.start)/music.duration, finish=(to-music.start)/music.duration;
    const attack=Math.max(0,start-fade/music.duration), release=Math.min(1,finish+fade/music.duration);
    keys.set(attack,level);
    keys.set(release,level);
    keys.set(start,reduced);
    keys.set(finish,reduced);
  }
  const commands=[...keys].sort(([a],[b])=>a-b).map(([at,value])=>({
    op:'setClipKey',clipId:music.id,property:'volume',at,value
  }));
  return {commands,summary:`已在 ${spans.length} 处说话时压低配乐，并保留可编辑音量关键帧。`,
    evidence:{speechSpans:spans.length,audioKeyframes:commands.length}};
}

async function subjectFrames(api,config,clip,media,canvas,subject,signal) {
  if (!config?.vision) throw new Error('请配置视觉模型后再按主体自动裁成竖屏。');
  const positions=clip.kind==='image'?[.5]:[.08,.5,.92];
  const content=[{type:'text',text:'每张图是同一个片段按时间顺序取样的画面。跟踪同一主体，按图片顺序给出在整张图中的可见包围框（左、上、右、下，0 到 1）。多个可能目标、换人、看不清或遮挡时 ambiguous=true，boxes 留空。在 candidates 中列出画面上真实可区分的主体名称，写出位置和外观，最多 4 个。严格返回 JSON {"ambiguous":false,"boxes":[[0.2,0.1,0.6,0.9]],"candidates":[]}。目标：'+(subject?.trim()||'画面中最主要的单个人物或物体')}];
  for (const at of positions) {
    signal?.throwIfAborted();
    const frame=await api.call({method:'preview.frame',time:clip.start+at*clip.duration,width:512},clip.id);
    if (typeof frame?.png!=='string'||frame.png.length>12000000||!/^[A-Za-z0-9+/]+={0,2}$/.test(frame.png)) {
      throw new Error('无法读取主体采样画面。');
    }
    content.push({type:'image_url',image_url:{url:'data:image/png;base64,'+frame.png}});
  }
  const reply=await ask(config,config.vision,[{role:'user',content}],{},signal);
  let observation;
  try { observation=JSON.parse((reply.content??'').trim().replace(/^```(?:json)?\s*|\s*```$/g,'')); } catch {}
  if (observation?.ambiguous===true) {
    const labels=Array.isArray(observation.candidates) ? [...new Set(observation.candidates
      .filter(label=>typeof label==='string').map(label=>label.trim()).filter(label=>label&&label.length<=80))].slice(0,4) : [];
    return {question:{title:'要让竖屏画面跟随哪位人物或哪个物体？也可以描述它的位置和外观。',
      visualLocation:true,options:labels.map((label,index)=>({id:String(index+1),label}))}};
  }
  if (observation?.ambiguous!==false || !Array.isArray(observation.boxes)||observation.boxes.length!==positions.length ||
      observation.boxes.some(box=>!Array.isArray(box)||box.length!==4||box.some(value=>!Number.isFinite(value)||value<0||value>1)||
        box[0]>=box[2]||box[1]>=box[3])) {
    throw new Error('无法在采样画面中确认同一主体，请让用户说明要跟随的人物或物体。');
  }
  const fit=Math.min(canvas.width/media.width,canvas.height/media.height);
  const spanX=media.width*fit/canvas.width, spanY=media.height*fit/canvas.height;
  const edgeX=(1-spanX)/2, edgeY=(1-spanY)/2;
  const boxes=observation.boxes.map(([left,top,right,bottom])=>{
    if (left<edgeX-.025||right>1-edgeX+.025||top<edgeY-.025||bottom>1-edgeY+.025) {
      throw new Error('识别到的主体框超出素材画面，请重新选择主体。');
    }
    return [clamp((left-edgeX)/spanX,0,1),clamp((top-edgeY)/spanY,0,1),
      clamp((right-edgeX)/spanX,0,1),clamp((bottom-edgeY)/spanY,0,1)];
  });
  return {positions,boxes};
}

function axisOffset(first,last,span,focus) {
  const edge=(span-1)/2;
  const minimum=Math.max(-edge,edge-first*span);
  const maximum=Math.min(edge,1+edge-last*span);
  const center=(first+last)/2*span-edge;
  return minimum<=maximum ? clamp(focus-center,minimum,maximum) : clamp(focus-center,-edge,edge);
}

async function planVertical(args,{api,targetId,config,signal},timeline) {
  if (targetId) throw new Error('竖屏裁剪涉及作品画布，请切换为整片编辑。');
  const clips=timeline.clips??[];
  const shots=clips.filter(visual);
  const canvas=timeline.video;
  if (!shots.length||!canvas?.width||!canvas.height) throw new Error('请先添加可裁剪的视频或图片。');
  const long=Math.max(canvas.width,canvas.height);
  const height=Math.round(long/2)*2;
  const width=Math.round(height*9/32)*2;
  const commands=[];
  let sampled=0;
  let retained=0;
  for (const clip of shots) {
    checkEditable(timeline,clip);
    const media=source(api.view,clip);
    const animated=clip.keys?.some(key=>['scale','offsetX','offsetY','rotation','stretchX','stretchY'].includes(key.property));
    if (!media?.width||!media?.height||clip.crop||animated||clip.cutout||clip.stabilize||clip.flipH||clip.flipV||
        clip.masks?.length||clip.motion?.enter||clip.motion?.exit||Math.abs((clip.scale??1)-1)>eps||
        Math.abs((clip.stretchX??1)-1)>eps||Math.abs((clip.stretchY??1)-1)>eps||Math.abs(clip.offsetX??0)>eps||
        Math.abs(clip.offsetY??0)>eps||Math.abs(clip.rotation??0)>eps||
        clips.some(other=>other.id!==clip.id && (visual(other)||['text','shape','layer','transition','nest'].includes(other.kind)) && overlap(clip,other))) {
      throw new Error('画面已有叠层或自定义构图，请选择单层、未裁剪的画面再跟随主体。');
    }
    const {positions,boxes,question}=await subjectFrames(api,config,clip,media,canvas,args.subject,signal);
    if (question) return {question};
    sampled+=positions.length;
    const fill=Math.max(width/media.width,height/media.height);
    const spanX=media.width*fill/width, spanY=media.height*fill/height;
    const clipsSubject=boxes.some(([left,top,right,bottom])=>
      (right-left)*spanX>1+eps || (bottom-top)*spanY>1+eps);
    if (clipsSubject && !args.framing) {
      return {question:{title:'主体在部分画面中比竖屏取景范围宽或高。你希望怎么处理？',
        options:[{id:'contain',label:'保留完整画面，允许边缘留空'},{id:'fill',label:'填满竖屏，允许裁掉主体边缘'}]}};
    }
    if (clipsSubject && args.framing==='contain') {
      commands.push({op:'frameClip',clipId:clip.id,framing:'fit'});
      retained++;
      continue;
    }
    const cropOffsets=boxes.map(([left,top,right,bottom])=>({
      offsetX:axisOffset(left,right,spanX,.5),offsetY:axisOffset(top,bottom,spanY,.49)
    }));
    commands.push({op:'frameClip',clipId:clip.id,framing:'fill'});
    if (positions.length===1) {
      commands.push({op:'setClipTransform',clipId:clip.id,...cropOffsets[0]});
    } else {
      for (const property of ['offsetX','offsetY']) {
        for (const [at,index] of [[0,0],...positions.map((at,index)=>[at,index]),[1,positions.length-1]]) {
          commands.push({op:'setClipKey',clipId:clip.id,property,at,value:cropOffsets[index][property]});
        }
      }
    }
  }
  if (canvas.width!==width||canvas.height!==height) {
    commands.unshift({op:'setTimelineVideo',timelineId:timeline.id,video:{...canvas,width,height}});
  }
  const followed=shots.length-retained;
  const summary=(followed ? `已按主体位置将 ${followed} 段画面构图为竖屏。` : '')+
    (retained ? `${retained} 段按你的选择保留了完整画面。` : '');
  return {commands,expectedCanvas:{width,height},summary,
    evidence:{sampledFrames:sampled,framedClips:followed,retainedClips:retained,canvas:{width,height}}};
}

const planners = {
  concat_remove_speech_pauses:planPauses,
  concat_align_shots_to_beats:planBeats,
  concat_duck_background_music:planDucking,
  concat_follow_subject_vertical:planVertical,
};

export async function planWorkflow(name,args,context) {
  const timeline=activeTimeline(context.api.view);
  if (!timeline?.clips?.length) throw new Error('请先添加素材。');
  const planner=planners[name];
  if (!planner) throw new Error('此自动剪辑流程不可用。');
  return planner(args,context,timeline);
}

export async function applyWorkflowPlan(plan,{api,targetId}) {
  const applied=[];
  const edit=async command=>{
    const result=await api.call({method:'edit.apply',command},targetId);
    applied.push(command);
    return result;
  };
  if (plan.pauses) {
    const {clip,gaps,later}=plan.pauses;
    if (targetId && targetId!==clip.id) throw new Error('口播剪辑范围已改变，请重新选择素材。');
    const pieces=[];
    for (const [from,to] of [...gaps].reverse()) {
      const tail=await edit({op:'splitClips',clipIds:[clip.id],time:to});
      const kept=activeTimeline(api.view)?.clips?.find(item=>item.id===tail?.createdId);
      if (!kept||kept.id===clip.id||kept.mediaId!==clip.mediaId||kept.trackId!==clip.trackId||!close(kept.start,to)) {
        throw new Error('无法证实口播切点已生成。');
      }
      const middle=await edit({op:'splitClips',clipIds:[clip.id],time:from});
      const gap=activeTimeline(api.view)?.clips?.find(item=>item.id===middle?.createdId);
      if (!gap||gap.id===clip.id||gap.mediaId!==clip.mediaId||gap.trackId!==clip.trackId||
          !close(gap.start,from)||!close(gap.duration,to-from)) {
        throw new Error('无法证实需要删除的停顿片段。');
      }
      pieces.unshift({gap,kept});
    }
    let removed=0;
    const moves=pieces.map(({gap,kept})=>{
      removed+=gap.duration;
      return {clipId:kept.id,start:kept.start-removed,trackId:kept.trackId};
    });
    const commands=[{op:'removeClips',clipIds:pieces.map(({gap})=>gap.id),ripple:false},
      {op:'moveClips',moves:[...moves,...later]}];
    // Only verified descendants can be changed beyond the original selected ID.
    await api.edit({op:'batch',commands});
    applied.push(...commands);
    const after=activeTimeline(api.view)?.clips??[];
    if (pieces.some(({gap})=>after.some(item=>item.id===gap.id)) || [...moves,...later].some(move=>
      !after.some(item=>item.id===move.clipId&&item.trackId===move.trackId&&close(item.start,move.start)))) {
      throw new Error('未能确认所有停顿都已删除，请重新试剪。');
    }
  } else if (plan.commands.length) {
    await edit({op:'batch',commands:plan.commands});
    const timeline=activeTimeline(api.view);
    if (plan.expected?.some(item=>!timeline?.clips?.some(clip=>clip.id===item.id&&clip.trackId===item.trackId&&
      close(clip.start,item.start)&&close(clip.duration,item.duration)))) {
      throw new Error('镜头调整未达到指定切点，请重新试剪。');
    }
    if (plan.expectedCanvas && (timeline?.video?.width!==plan.expectedCanvas.width || timeline.video.height!==plan.expectedCanvas.height)) {
      throw new Error('竖屏画幅未写入作品，请重新试剪。');
    }
    return plan.commands;
  }
  return applied;
}
