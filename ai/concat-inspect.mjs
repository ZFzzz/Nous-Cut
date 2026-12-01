import { ask } from './model.mjs';
import { activeTimeline } from './concat-api.mjs';

// Frames are rendered from the current trial timeline. They are composite
// observations and cannot be used as source-image coordinates.
export async function inspectClip(config,api,clipId,targetId,question,signal) {
  const timeline=activeTimeline(api.view);
  const clip=timeline?.clips?.find(item=>item.id===clipId);
  if (!clip || !['video','image'].includes(clip.kind)) throw new Error('请选择可查看画面的素材。');
  if (targetId && targetId!==clipId) throw new Error('查看范围超出当前素材，请切换编辑范围。');
  if (!Number.isFinite(clip.start) || !Number.isFinite(clip.duration) || clip.duration<=0) throw new Error('素材时间范围无效。');
  const media=api.view.media?.find(item=>item.id===clip.mediaId) ?? {};
  const facts={clipId,kind:clip.kind,start:clip.start,duration:clip.duration,
    width:media.width??null,height:media.height??null,hasAudio:typeof media.hasAudio==='boolean'?media.hasAudio:null};
  if (!config.vision) return {facts,visual:null,message:'未配置视觉模型，无法判断画面内容。请用户选择位置或片段。'};
  const times=[.15,.5,.85].map(part=>clip.start+clip.duration*part);
  const obscured=times.some(time=>(timeline.clips??[]).some(other=>other.id!==clipId && ['video','image'].includes(other.kind) &&
    Number.isFinite(other.start) && Number.isFinite(other.duration) && other.start<=time && time<other.start+other.duration));
  const frames=[];
  for (const time of times) {
    const frame=await api.call({method:'preview.frame',time,width:512},clipId);
    if (typeof frame?.png!=='string' || !/^[A-Za-z0-9+/]+={0,2}$/.test(frame.png) || frame.png.length>12000000) throw new Error('画面采样失败，请重新选择素材。');
    frames.push(frame.png);
  }
  const content=[{type:'text',text:'这些图依次为时间线合成画面采样，可能包含遮挡或其他片段。仅根据可见信息回答用户问题，不推断未采样的时间，不输出坐标。严格返回 JSON：{"description":"简短描述","uncertain":true或false}。用户问题：'+question}];
  frames.forEach((frame,index)=>content.push({type:'text',text:'时间线 '+times[index].toFixed(3)+' 秒'},
    {type:'image_url',image_url:{url:'data:image/png;base64,'+frame}}));
  const reply=await ask(config,config.vision,[{role:'user',content}],{},signal);
  const value=JSON.parse((reply.content??'').trim().replace(/^```(?:json)?\s*|\s*```$/g,''));
  if (!value || typeof value.description!=='string' || !value.description.trim() || value.description.length>600 ||
      typeof value.uncertain!=='boolean' || Object.keys(value).some(key=>!['description','uncertain'].includes(key))) throw new Error('视觉模型未返回有效的画面描述，请用户选择位置。');
  return {facts,visual:{description:value.description.trim(),uncertain:value.uncertain||obscured,coordinateSpace:'composite',sampleTimes:times,overlappingVisuals:obscured},
    message:'仅观察这些时间点的合成画面，可能被其他素材遮挡，不能将画面坐标用于源素材。'};
}
