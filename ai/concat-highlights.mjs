// SPDX-License-Identifier: AGPL-3.0-or-later
import { activeTimeline } from './concat-api.mjs';

const text={type:'string',minLength:1,maxLength:60};
const id={type:'string',minLength:1};
const index={type:'integer',minimum:1};
const range={type:'object',properties:{first:index,last:index,title:text},
  required:['first','last','title'],additionalProperties:false};
const tool=(name,description,properties,required)=>({type:'function',function:{
  name,description,parameters:{type:'object',properties,required,additionalProperties:false}
}});
export const highlightTools=[
  tool('concat_read_highlight_transcript',
    '从选定口播视频读取带时间的真实转写，供挑选完整观点。每页最多 60 句，下一页使用 nextOffset。阅读后用语句编号创建独立精华草稿。',
    {clipId:id,offset:{type:'integer',minimum:0}},['clipId']),
  tool('concat_create_highlight_drafts',
    '将已读取转写里的完整观点创建为 1 至 6 个带字幕的独立可编辑草稿。片段不能重叠。输入工具实际返回的首句和末句编号。',
    {clipId:id,ranges:{type:'array',minItems:1,maxItems:6,items:range}},['clipId','ranges'])
];

export async function readHighlightTranscript(api,{clipId,offset=0},targetId,cache) {
  let transcript=cache.get(clipId);
  if (!transcript) {
    const timeline=activeTimeline(api.view);
    const clip=timeline?.clips.find(item=>item.id===clipId);
    if (!clip || clip.kind!=='video' || clip.reversed || (clip.speed??1)!==1 || clip.speedCurve || (clip.timeMap && clip.timeMap.kind!=='linear') ||
        !Number.isFinite(clip.sourceStart) || !Number.isFinite(clip.duration) || clip.duration<=0) {
      throw new Error('请选择一段正向、原速且含口播的视频，再提取精华。');
    }
    const media=api.view.media.find(item=>item.id===clip.mediaId);
    if (!media?.path || media.hasAudio===false) throw new Error('当前视频缺少可转写的音轨。');
    const request={method:'captions.transcribe',clipId,model:'base'};
    const done=await api.wait(await api.call(request,targetId),request.method);
    if (!Array.isArray(done?.segments)) throw new Error('语音识别没有返回有效结果。');
    const segments=done.segments.filter(item=>item && Number.isFinite(item.start) && Number.isFinite(item.end) &&
      typeof item.text==='string' && item.text.trim() && item.start>=-.05 && item.end<=clip.duration+.05 && item.end>item.start)
      .map(({start,end,text})=>({start:Math.max(0,start),end:Math.min(clip.duration,end),text:text.trim()}))
      .filter(item=>item.end>item.start)
      .sort((a,b)=>a.start-b.start);
    if (!segments.length) throw new Error('没有识别到可用的口播。请换一段有清晰讲话的视频。');
    transcript={media,clip:structuredClone(clip),canvas:timeline.video,segments,seen:new Set()};
    cache.set(clipId,transcript);
  }
  if (offset>=transcript.segments.length) throw new Error('没有更多转写语句。');
  const entries=transcript.segments.slice(offset,offset+60).map((item,i)=>{
    const index=offset+i+1;
    transcript.seen.add(index);
    return {index,...item};
  });
  const nextOffset=offset+entries.length;
  return {entries,total:transcript.segments.length,nextOffset:nextOffset<transcript.segments.length?nextOffset:null};
}

export function selectHighlights(transcript,ranges) {
  if (!transcript) throw new Error('请先读取该片段的口播转写。');
  const items=ranges.map(({first,last,title})=>{
    if (first>last || transcript.segments.slice(first-1,last).some((_,index)=>!transcript.seen.has(first+index)) ||
        !transcript.seen.has(first) || !transcript.seen.has(last)) {
      throw new Error('精华片段的边界必须来自已读取的语句。');
    }
    const start=transcript.segments[first-1].start;
    const end=transcript.segments[last-1].end;
    if (end-start<3 || end-start>120) throw new Error('每段精华须为 3 至 120 秒，请选取完整句子。');
    const name=title.replace(/\s+/g,' ').trim();
    if (!name) throw new Error('请给精华片段填写一个标题。');
    return {name,start,end,sourceStart:(transcript.clip.sourceStart??0)+start,
      media:transcript.media,canvas:transcript.canvas,
      captions:transcript.segments.slice(first-1,last).map(item=>({start:item.start-start,
        end:Math.min(end,item.end)-start,text:item.text})).filter(item=>item.end>item.start)};
  });
  const ordered=[...items].sort((a,b)=>a.start-b.start);
  if (ordered.some((item,i)=>i>0 && item.start<ordered[i-1].end)) {
    throw new Error('精华片段的时间范围重叠，请选择不同的完整观点。');
  }
  return items;
}
