// OpenCut's MIT parsers feed Concat's typed text commands.
import { parseSrt } from '../third_party/opencut-subtitles/srt.mjs';
import { parseAss } from '../third_party/opencut-subtitles/ass.mjs';
import { readVtt, cuePlain } from '../third_party/openfilm/captions.mjs';

export const subtitleTool={type:'function',function:{name:'concat_subtitles_import',description:'导入 SRT、ASS 或 WebVTT 字幕文本，保留时间及可识别的字体、颜色、对齐和位置。返回不支持的样式警告。',parameters:{
  type:'object',properties:{fileName:{type:'string',minLength:1},input:{type:'string',minLength:1,maxLength:2000000},
    trackId:{type:'string'},offset:{type:'number',minimum:0}},required:['fileName','input'],additionalProperties:false}},
  method:'subtitles.import',label:'导入 SRT ASS VTT 字幕'};

function color(value) {
  if (!value?.startsWith('rgba(')) return value;
  const parts=value.slice(5,-1).split(',').map(Number);
  return '#'+parts.slice(0,3).concat(Math.round(parts[3]*255)).map(channel=>Math.max(0,Math.min(255,channel)).toString(16).padStart(2,'0')).join('');
}

export async function importSubtitles(api,args) {
  const extension=args.fileName.split('.').pop().toLowerCase();
  let result;
  if (extension==='vtt') {
    if (!/^\uFEFF?WEBVTT(?:[ \t]|\r?$)/m.test(args.input.split('\n')[0])) throw new Error('WebVTT 文件头无效。');
    const vtt=readVtt(args.input);
    result={captions:vtt.cues.map(cue=>({startTime:cue.start,duration:cue.end-cue.start,text:cuePlain(cue.text)})),
      skippedCueCount:0,warnings:vtt.styles.length || vtt.regions.length || vtt.cues.some(cue=>cue.settings || /<[^>]+>/.test(cue.text)) ? ['WebVTT 的样式、位置和标签暂未导入。'] : []};
  } else {
    const parse=extension==='srt'?parseSrt:extension==='ass'?parseAss:null;
    if (!parse) throw new Error('请选择 SRT、ASS 或 VTT 字幕文件。');
    result=parse({input:args.input});
  }
  if (!result.captions.length) throw new Error('没有读取到有效的字幕时间和正文。');
  if (result.captions.some(cue=>cue.startTime<0 || !Number.isFinite(cue.startTime) || !Number.isFinite(cue.duration) || cue.duration<=0)) throw new Error('字幕时间无效。');
  const trackId=args.trackId??(await api.edit({op:'addTrack'})).createdId;
  const ids=[];
  for (const cue of result.captions) {
    const original=cue.style??{};
    const style={content:cue.text,fontFamily:original.fontFamily??'PingFang SC',fontSize:original.fontSizeRatioOfPlayHeight??.04,
      align:original.textAlign??'center',fontWeight:original.fontWeight==='bold'?700:400,
      italic:original.fontStyle==='italic',underline:original.textDecoration==='underline',strikethrough:original.textDecoration==='line-through'};
    if (original.color) style.color=color(original.color);
    if (original.background?.enabled) style.background=color(original.background.color);
    const placement=original.placement??{};
    const margin=placement.marginVerticalRatio??.08;
    const offsetY=placement.verticalAlign==='top'?-.5+margin+style.fontSize/2:
      placement.verticalAlign==='middle'?0:.5-margin-style.fontSize/2;
    const reply=await api.edit({op:'addTextClip',trackId,start:cue.startTime+(args.offset??0),duration:cue.duration,style,offsetY});
    ids.push(reply.createdId);
  }
  return {clipIds:ids,imported:ids.length,skipped:result.skippedCueCount,warnings:result.warnings};
}

// Export only the explicitly chosen track so titles on other lanes are never included.
export function exportSubtitles(view,{trackId,format,targetId}) {
  if (!['srt','vtt'].includes(format)) throw new Error('请选择 SRT 或 VTT 格式。');
  const timeline=view.timelines?.find(item=>item.id===view.activeTimelineId) ?? view.timelines?.[0];
  if (!trackId || !timeline?.tracks?.some(track=>track.id===trackId)) throw new Error('请选择字幕所在的轨道。');
  const target=targetId ? timeline.clips?.find(clip=>clip.id===targetId) : null;
  if (targetId && !target) throw new Error('所选素材已移除。');
  const start=target?.start ?? 0, end=target ? target.start+target.duration : Infinity;
  let excluded=0;
  const cues=(timeline.clips??[]).filter(clip=>clip.trackId===trackId && clip.kind==='text').filter(clip=>{
    if (clip.start>=start && clip.start+clip.duration<=end+1e-7) return true;
    if (clip.start<end && clip.start+clip.duration>start) excluded++;
    return false;
  }).sort((a,b)=>a.start-b.start);
  if (!cues.length) throw new Error('所选范围内没有完整字幕。');
  const timestamp=seconds=>{
    if (!Number.isFinite(seconds) || seconds<0) throw new Error('字幕时间无效。');
    let ms=Math.round(seconds*1000);
    const hours=Math.floor(ms/3600000); ms%=3600000;
    const minutes=Math.floor(ms/60000); ms%=60000;
    const whole=Math.floor(ms/1000); ms%=1000;
    return String(hours).padStart(2,'0')+':'+String(minutes).padStart(2,'0')+':'+String(whole).padStart(2,'0')+(format==='srt'?',':'.')+String(ms).padStart(3,'0');
  };
  const blocks=cues.map((clip,index)=>{
    if (!Number.isFinite(clip.duration) || clip.duration<=0 || typeof clip.text?.content!=='string') throw new Error('字幕内容或时间无效。');
    const text=format==='vtt' ? clip.text.content.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;') : clip.text.content;
    return (format==='srt' ? (index+1)+'\n' : '')+timestamp(clip.start)+' --> '+timestamp(clip.start+clip.duration)+'\n'+text;
  });
  return {text:(format==='vtt'?'WEBVTT\n\n':'')+blocks.join('\n\n')+'\n',
    warnings:['字幕文件仅包含文字和时间，样式、位置与动画不会导出。',...(excluded ? ['跨越所选范围边界的 '+excluded+' 条字幕未导出。'] : [])],count:cues.length};
}
