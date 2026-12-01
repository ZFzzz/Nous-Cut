// SPDX-License-Identifier: AGPL-3.0-or-later
import { activeTimeline, checkConcatScope, projectFromConcat } from './concat-api.mjs';
import { importSubtitles, exportSubtitles } from './concat-subtitles.mjs';

const cancelled = signal => { if (signal?.aborted) throw new Error('剪辑已打断。'); };
const effect = (id,params={}) => ({id,params,enabled:true});
const finite = (value,min,max,label) => {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) throw new Error(label+'超出范围。');
  return value;
};

export async function openConcatSession(native,draftId,project,assets,signal,onProgress) {
  cancelled(signal);
  const opened=await native({operation:'concat.open',draftId,project,assets:[...assets.values()]});
  const session=opened.session;
  let view=opened.view;
  const jobs=new Map();
  const isolatedJobs=new Map();
  let isolatedJobSequence=0;
  const isolatedFiles=new Map();
  const isolatedSessions=new Set();
  const rememberFiles=(value,owner)=>{
    if (typeof value==='string' && value.startsWith('/')) isolatedFiles.set(value,owner);
    else if (Array.isArray(value)) value.forEach(item=>rememberFiles(item,owner));
    else if (value && typeof value==='object') Object.values(value).forEach(item=>rememberFiles(item,owner));
  };
  const mediaPaths=[...(opened.mediaPaths??[])];
  const generatedAssets=[...(project.concat?.generatedAssets??[])];
  const send=async request => {
    cancelled(signal);
    const result=await native({operation:'concat.call',draftId,session,request});
    if (result?.document) view=result;
    if (result?.job && request.method !== 'export.status') jobs.set(result.job,request.method);
    if (request.method==='edit.apply' && request.command?.op==='detachAudio' && !result?.createdId) {
      const clip=activeTimeline(view.project)?.clips?.find(item=>item.id===request.command.clipId);
      if (!clip) throw new Error('所选素材已移除。');
      const media=view.project.media?.find(item=>item.id===clip.mediaId);
      const mapping=mediaPaths.find(item=>item.path===media?.path);
      const asset=mapping && assets.get(mapping.id);
      if (asset?.hasAudio===false || clip.kind!=='video') throw new Error('该素材没有可分离的视频原声。');
      if (clip.muted) throw new Error('视频原声已静音或已经分离，请检查时间线中的独立音轨。');
      throw new Error('无法分离原声，请检查素材是否包含音轨或已经分离。');
    }
    return result;
  };
  const api={
    storageRoot:opened.storageRoot,
    cover() { return native({operation:'concat.cover',draftId,session}); },
    adoptOutput(file) { const owner=isolatedFiles.get(file); return owner ? owner.adoptOutput(file) : native({operation:'concat.adoptOutput',draftId,session,file}); },
    async exportSubtitles(args,targetId) {
      const result=exportSubtitles(view.project,{...args,targetId});
      const filename='captions.'+args.format;
      const file=await native({operation:'interchange.write',draftId,format:args.format,files:[{path:filename,text:result.text}]});
      return {...file,warnings:result.warnings,count:result.count};
    },
    get view() { return view.project; },
    clip(id) { const item=activeTimeline(view.project)?.clips.find(clip=>clip.id===id); if (!item) throw new Error('所选素材已移除。'); return item; },
    async call(request,targetId) {
      if (request.method==='speech.clone' && /\p{Script=Han}/u.test(request.text)) {
        throw new Error('当前声音克隆模型仅支持英文，请选择英文克隆或普通中文配音。');
      }
      if ((request.method==='export.status' || request.method.endsWith('.cancel')) &&
          !jobs.has(request.job) && !isolatedJobs.has(request.job)) {
        throw new Error('不能操作其他剪辑会话的任务。');
      }
      request=checkConcatScope(request,targetId,view.project,mediaPaths) ?? request;
      if (request.method==='subtitles.import') return importSubtitles(api,request);
      const isolatedJob=isolatedJobs.get(request.job);
      if (isolatedJob && (request.method==='export.status' || request.method.endsWith('.cancel'))) {
        const result=await isolatedJob.owner.call({...request,job:isolatedJob.nativeJob},targetId);
        rememberFiles(result,isolatedJob.owner);
        return {...result,job:request.job};
      }
      if (request.method==='export.run' && project.originalAudioMuted===true) {
        const snapshot=await api.project(project);
        const isolated=await openConcatSession(native,draftId,{...snapshot,originalAudioMuted:false},assets,signal,onProgress);
        isolatedSessions.add(isolated);
        try {
          await native({operation:'concat.muteOriginal',draftId,session:isolated.session});
          const result=await isolated.call(request,targetId);
          rememberFiles(result,isolated);
          if (!result?.job) return result;
          const job='isolated-export-'+(++isolatedJobSequence);
          isolatedJobs.set(job,{owner:isolated,nativeJob:result.job});
          return {...result,job};
        } catch (error) {
          isolatedSessions.delete(isolated);
          await isolated.close().catch(()=>{});
          throw error;
        }
      }
      if (['preview.frame','export.run'].includes(request.method)) {
        const clips=activeTimeline(view.project)?.clips ?? [];
        const failed=[...assets.values()].find(asset=>asset.imageAdaptationError && clips.some(clip=>{
          const media=view.project.media.find(item=>item.id===clip.mediaId);
          return mediaPaths.some(mapping=>mapping.id===asset.id && mapping.path===media?.path);
        }));
        if (failed) throw new Error(failed.imageAdaptationError);
        await api.wait(await send({method:'project.prepare'}),'project.prepare');
      }
      return send(request);
    },
    edit(command) { return send({method:'edit.apply',command}); },
    async wait(started,method,{acceptCancelled=false}={}) {
      if (!started.job) return started;
      const isolatedJob=isolatedJobs.get(started.job);
      if (isolatedJob) {
        const result=await isolatedJob.owner.wait({...started,job:isolatedJob.nativeJob},method,{acceptCancelled});
        rememberFiles(result,isolatedJob.owner);
        return {...result,job:started.job};
      }
      while (true) {
        cancelled(signal);
        const state=await native({operation:'concat.job',draftId,session,job:started.job});
        onProgress?.({job:started.job,method,stage:state.stage,fraction:state.fraction});
        if (state.state !== 'running') {
          // Keep ownership until the session closes so completed jobs can be queried again.
          if (state.state !== 'done') {
            if (acceptCancelled && ['cancelled','canceled'].includes(state.state)) return state;
            throw new Error(state.error?.message ?? '剪辑任务已停止。');
          }
          const result={...state,...state.result,...state.terminalEvent,...state.event};
          if (['media.erase','media.cutout'].includes(method) && result.clipId) {
            const clip=api.clip(result.clipId);
            const source=api.view.media.find(item=>item.id===clip.mediaId);
            const normalizePath=path=>typeof path==='string' ? path.replace(/^\/private(?=\/(?:var|tmp)\/)/,'') : null;
            if (!source?.path || !result.source || normalizePath(source.path)!==normalizePath(result.source)) {
              throw new Error('处理时素材已改变，请重新选择。');
            }
            if (method==='media.erase' && result.duration!=null && (!Number.isFinite(result.sourceStart) || Math.abs(clip.sourceStart-result.sourceStart)>.001 || result.duration+.04<clip.duration*clip.speed)) {
              throw new Error('消除区间与当前素材不一致，请重新选择。');
            }
            await send({method:'clips.replace',clipId:clip.id,file:result.file});
            if (method==='media.cutout' && clip.cutout) {
              await send({method:'edit.apply',command:{op:'setClipCutout',clipId:clip.id,cutout:null}});
            }
            result.applied=true;
          }
          return result;
        }
        await new Promise(resolve=>setTimeout(resolve,250));
      }
    },
    async project(previous=project) {
      view=await send({method:'project.get'});
      const generated=view.project.media.filter(item=>['image','video','audio'].includes(item.kind)&&!mediaPaths.some(mapping=>mapping.path===item.path));
      if (generated.length) {
        const imported=await native({operation:'concat.assets',draftId,media:generated});
        for (const asset of imported) {
          await send({method:'edit.apply',command:{op:'updateMediaPath',mediaId:asset.mediaId,newPath:asset.path}});
          mediaPaths.push({id:asset.id,path:asset.path});
          const {path,mediaId,...metadata}=asset;
          if (!generatedAssets.some(item=>item.id===asset.id)) generatedAssets.push(metadata);
        }
        view=await send({method:'project.get'});
      }
      const next=projectFromConcat(previous,{...opened,mediaPaths,view});
      next.concat.generatedAssets=generatedAssets;
      return next;
    },
    async close() {
      // The native close joins workers. A cancelled output is never applied.
      await Promise.allSettled([...isolatedSessions].map(item=>item.close()));
      await native({operation:'concat.close',draftId,session});
    },
    session
  };
  try {
    if (!project.concat) await migrate(project,assets,api);
    return api;
  } catch (error) { await api.close().catch(()=>{}); throw error; }
}

async function addMediaClip(api,asset,start,trackId) {
  if (asset?.imageAdaptationError) throw new Error(asset.imageAdaptationError);
  const media=api.view.media.find(item=>item.path.endsWith('/'+asset.file));
  if (!media) throw new Error('素材尚未导入剪辑引擎。');
  const result=await api.edit({op:'addClip',mediaId:media.id,trackId,start});
  return result.createdId;
}

// Invert the engine's time map to locate a source frame on the timeline.
export function freezeTimelineTime(clip,sourceTime) {
  const map=clip.timeMap;
  if (!map) return clip.start+(sourceTime-clip.sourceStart)/clip.speed;
  if (map.kind==='linear' && Number.isFinite(map.speed) && map.speed!==0 && Number.isFinite(map.sourceIn) && Number.isFinite(map.offset)) {
    return clip.start+((sourceTime-map.sourceIn)/map.speed-map.offset);
  }
  if (map.kind!=='keyed' || !Array.isArray(map.points) || !Array.isArray(map.curves)) throw new Error('此片段的时间映射不可用，无法确定定格位置。');
  const matches=[];
  for (let i=0;i<map.points.length-1;i++) {
    const from=map.points[i],to=map.points[i+1],curve=map.curves[i];
    if (![from.at,from.source,to.at,to.source].every(Number.isFinite) || to.at<=from.at || !['linear','smooth'].includes(curve?.kind)) throw new Error('此片段的时间映射不可用，无法确定定格位置。');
    if (curve.kind==='smooth' && ![curve.leave,curve.arrive].every(Number.isFinite)) throw new Error('此片段的时间映射不可用，无法确定定格位置。');
    const value=u=>{
      if (curve.kind==='linear') return from.source+(to.source-from.source)*u;
      const u2=u*u,u3=u2*u,width=(to.at-from.at)*clip.duration;
      return (2*u3-3*u2+1)*from.source+(u3-2*u2+u)*curve.leave*width+(-2*u3+3*u2)*to.source+(u3-u2)*curve.arrive*width;
    };
    const lo=Math.max(0,(0-from.at)/(to.at-from.at)),hi=Math.min(1,(1-from.at)/(to.at-from.at));
    if (hi<lo) continue;
    const width=(to.at-from.at)*clip.duration;
    const m0=curve.kind==='smooth'?curve.leave*width:to.source-from.source;
    const m1=curve.kind==='smooth'?curve.arrive*width:to.source-from.source;
    const cubic=2*from.source-2*to.source+m0+m1;
    const quadratic=-3*from.source+3*to.source-2*m0-m1;
    const slope=u=>3*cubic*u*u+2*quadratic*u+m0;
    const slopes=[slope(lo),slope(hi)];
    const vertex=-quadratic/(3*cubic);
    if (Number.isFinite(vertex) && vertex>lo && vertex<hi) slopes.push(slope(vertex));
    if (Math.min(...slopes)<-1e-9 && Math.max(...slopes)>1e-9) throw new Error('该曲线在同一段内往返，无法唯一确定定格位置。');
    const a=value(lo),b=value(hi);
    const direction=Math.sign(b-a);
    if (sourceTime<Math.min(a,b)-1e-7 || sourceTime>Math.max(a,b)+1e-7) continue;
    if (!direction) throw new Error('该曲线存在停顿，无法唯一确定定格位置。');
    let left=lo,right=hi;
    for (let n=0;n<50;n++) { const mid=(left+right)/2; if ((value(mid)<sourceTime)===(direction>0)) left=mid; else right=mid; }
    const at=from.at+(to.at-from.at)*(left+right)/2;
    if (!matches.some(existing=>Math.abs(existing-at)<1e-6)) matches.push(at);
  }
  if (matches.length!==1) throw new Error(matches.length ? '该源画面出现多次，请选择时间线上的定格位置。' : '请选择当前片段内的定格位置。');
  return clip.start+matches[0]*clip.duration;
}

async function timing(api,id,{duration,offset,speed}) {
  let clip=api.clip(id);
  if (speed !== undefined && speed !== clip.speed) {
    await api.edit({op:'setClipSpeed',clipId:id,speed,ripple:false});
    clip=api.clip(id);
  }
  if (duration !== undefined && duration<clip.duration-.00001) {
    await api.edit({op:'trimClip',clipId:id,edge:'end',delta:duration-clip.duration,ripple:false});
    clip=api.clip(id);
  }
  if (offset !== undefined && Math.abs(offset-(clip.sourceStart??0))>.00001) {
    const source=api.view.media.find(item=>item.id===clip.mediaId);
    if (!source) throw new Error('当前片段没有可调整入点的源素材。');
    const item=await probedMedia(api,source);
    if (item.duration && offset+(duration??clip.duration)*clip.speed>item.duration+.001) throw new Error('所选起点和时长超出原素材，请缩短片段或提前起点。');
    await api.edit({op:'replaceClipMedia',clipId:id,item,sourceStart:offset});
    clip=api.clip(id);
  }
  if (duration !== undefined && Math.abs(duration-clip.duration)>.00001) {
    const ripple=activeTimeline(api.view).clips.some(other=>other.id!==id&&other.trackId===clip.trackId&&
      other.start>=clip.start+clip.duration-.00001&&other.start<clip.start+duration);
    await api.edit({op:'trimClip',clipId:id,edge:'end',delta:duration-clip.duration,ripple});
    if (Math.abs(api.clip(id).duration-duration)>.001) throw new Error('所选时长超出素材可用区间，请缩短片段或调整起点。');
  }
}

async function probedMedia(api,source) {
  const info=await api.call({method:'media.probe',path:source.path});
  return {path:source.path,name:source.name,kind:info.kind,duration:info.duration,hasAudio:!!info.audio,
    width:info.video?.width,height:info.video?.height,frameRate:info.video?.frameRate,
    frameRateFraction:info.video?.frameRateFraction,videoCodec:info.video?.codec,audioCodec:info.audio?.codec,
    audioTracks:info.audioTracks??[]};
}

async function properties(api,id,args,links) {
  const clip=api.clip(id);
  const patch={};
  for (const [source,destination,factor] of [['volume','volume',.01],['opacity','opacity',.01],['fade_in','fadeIn',1],['fade_out','fadeOut',1]]) {
    if (args[source] !== undefined) patch[destination]=args[source]*factor;
  }
  if (args.volume !== undefined) patch.muted=false;
  if (['brightness','contrast','saturation','sharpness','filter'].some(key=>args[key]!==undefined)) {
    const effects=structuredClone(clip.videoEffects ?? []);
    const adjust=effects.find(item=>item.id==='concat.adjust') ?? effect('concat.adjust');
    if (args.brightness!==undefined) adjust.params.brightness=args.brightness*100;
    if (args.contrast!==undefined) adjust.params.contrast=(args.contrast-1)*100;
    if (args.saturation!==undefined) adjust.params.saturation=(args.saturation-1)*100;
    if (args.sharpness!==undefined) adjust.params.sharpen=args.sharpness*100;
    if (!effects.includes(adjust)) effects.push(adjust);
    const presetIds=['concat.warm','concat.cool','concat.mono','concat.film'];
    const retained=args.filter===undefined ? effects : effects.filter(item=>!presetIds.includes(item.id));
    if (args.filter && args.filter!=='none') retained.push(effect('concat.'+args.filter));
    patch.videoEffects=retained;
  }
  if (args.mask!==undefined) patch.masks=args.mask.shape==='none' ? [] : [{source:{kind:'shape',shape:args.mask.shape==='rectangle'?'rectangle':'circle',width:args.mask.size/100,height:args.mask.size/100}}];
  if (args.caption!==undefined) {
    if (clip.kind==='text') patch.text={...clip.text,content:args.caption};
    else {
      const existing=links.captions[id];
      if (existing && activeTimeline(api.view).clips.some(item=>item.id===existing)) {
        if (!args.caption) { await api.edit({op:'removeClips',clipIds:[existing]}); delete links.captions[id]; }
        else await api.edit({op:'updateClip',clipId:existing,patch:{text:{...api.clip(existing).text,content:args.caption}}});
      } else if (args.caption) {
        const title=await api.edit({op:'addTextClip',start:clip.start,duration:clip.duration,above:true,offsetY:.36,
          style:{content:args.caption,fontFamily:'PingFang SC',fontSize:.04,fontWeight:500}});
        links.captions[id]=title.createdId;
      }
    }
  }
  if (Object.keys(patch).length) await api.edit({op:'updateClip',clipId:id,patch});
  if (args.zoom!==undefined || args.crop!==undefined) {
    const crop=args.crop ?? {scale:args.zoom,x:50,y:50};
    await api.edit({op:'setClipTransform',clipId:id,scale:crop.scale,offsetX:(50-crop.x)/100,offsetY:(50-crop.y)/100});
  }
  if (args.keyframes!==undefined) {
    const properties=[['scale','zoom'],['offsetX','x'],['offsetY','y']].filter(([,key])=>args.keyframes.some(frame=>frame[key]!==undefined));
    for (const [property] of properties) await api.edit({op:'clearClipKeys',clipId:id,property});
    for (const frame of args.keyframes) {
      for (const [property,value] of [['scale',frame.zoom],['offsetX',(50-(frame.x??50))/100],['offsetY',(50-(frame.y??50))/100]]) {
        if (!properties.some(([name,key])=>name===property&&frame[key]!==undefined)) continue;
        await api.edit({op:'setClipKey',clipId:id,property,at:frame.at/api.clip(id).duration,value});
      }
    }
  }
  if (args.stabilize!==undefined) await api.edit({op:'setClipStabilize',clipId:id,stabilize:args.stabilize ? {smoothness:args.stabilize,maxZoom:1.2} : null});
  if (args.denoise!==undefined) await api.edit({op:'setClipVoice',clipId:id,voice:args.denoise ? {kind:'speech',voice:1,background:1-args.denoise} : null});
  if (args.smart_crop!==undefined) await api.edit({op:'frameClip',clipId:id,framing:args.smart_crop?'fill':'fit'});
  links.reversed??={};
  if (args.reverse===true && links.reversed[id]?.mediaId!==api.clip(id).mediaId) {
    const current=api.clip(id);
    const source=api.view.media.find(item=>item.id===current.mediaId);
    const original={item:await probedMedia(api,source),originalMediaId:source.id,sourceStart:current.sourceStart};
    const started=await api.call({method:'clips.reverse',clipId:id});
    const result=await api.wait(started,'clips.reverse');
    await api.call({method:'clips.useReversed',clipId:id,file:result.file,sourceStart:result.sourceStart,covered:result.covered});
    links.reversed[id]={...original,covered:result.covered,mediaId:api.clip(id).mediaId};
  }
  if (args.reverse===false && links.reversed[id]) {
    const saved=links.reversed[id];
    if (saved.mediaId!==api.clip(id).mediaId) throw new Error('倒放后的素材已替换，请使用撤销恢复。');
    const current=api.clip(id);
    const sourceStart=saved.sourceStart+(saved.covered??current.duration*current.speed)-current.sourceStart-current.duration*current.speed;
    const source=api.view.media.find(item=>item.id===saved.originalMediaId);
    await api.edit({op:'replaceClipMedia',clipId:id,item:source?await probedMedia(api,source):saved.item,sourceStart:Math.max(0,sourceStart)});
    delete links.reversed[id];
  }
  if (args.freeze_at!==undefined) {
    const current=api.clip(id);
    const when=freezeTimelineTime(current,args.freeze_at);
    if (when<current.start-.001 || when>=current.start+current.duration) throw new Error('请选择当前片段内的定格位置。');
    await api.call({method:'clips.freeze',clipId:id,time:Math.max(current.start+.0001,when),duration:args.duration??1});
  }
}

async function cutout(api,id,args) {
  if (args.point) throw new Error('当前引擎自动识别前景，需要精确选择单个主体时请使用自定义画笔。');
  if (args.mode==='chroma') {
    const others=(api.clip(id).videoEffects??[]).filter(item=>item.id!=='concat.chroma-key');
    others.push(effect('concat.chroma-key',{color:parseInt(args.key_color.slice(1)+'ff',16),strength:70+(args.tolerance??.3)*100,
      spill:(args.spill??.5)*100,clip_white:Math.max(50,95-(args.softness??.08)*100),feather:args.feather??.6}));
    await api.edit({op:'updateClip',clipId:id,patch:{videoEffects:others}});
    await api.edit({op:'setClipCutout',clipId:id,cutout:null});
    return;
  }
  await api.edit({op:'updateClip',clipId:id,patch:{videoEffects:(api.clip(id).videoEffects??[]).filter(item=>item.id!=='concat.chroma-key')}});
  const source=api.view.media.find(item=>item.id===api.clip(id).mediaId);
  const width=source?.width??1,height=source?.height??width;
  const strokes=(args.strokes??[]).map(stroke=>({tool:stroke.tool??(stroke.mode==='remove'?'eraser':'brush'),size:stroke.size/100*Math.min(width,height)/width,
    points:stroke.points.map(point=>[point.x/100,point.y/100]),...(stroke.at!==undefined?{at:stroke.at}:{})}));
  if (args.mode==='custom' && ['empty','full'].includes(args.base??'empty')) {
    strokes.unshift({tool:args.base==='full'?'brush':'eraser',size:Math.hypot(1,height/width)+.01,points:[[.5,.5]]});
  }
  await api.edit({op:'setClipCutout',clipId:id,cutout:args.mode==='none' ? null : {
    mode:args.mode==='custom'?'custom':'auto',subject:args.mode==='person' || args.base==='person'?'person':args.mode==='subject'||args.base==='subject'?'object':'auto',
    feather:(args.feather??.6)/1080,strokes}});
}

async function migrate(project,assets,api) {
  if (project.template || project.reference) throw new Error('参考模板请通过保留原版式的编辑入口操作。');
  const links={captions:{},insets:{}};
  const track=activeTimeline(api.view).tracks[0].id;
  let start=0;
  for (const shot of project.shots) {
    const asset=assets.get(shot.asset);
    if (!asset) throw new Error('原草稿素材已移除，请重新选择。');
    const id=await addMediaClip(api,asset,(shot.start??start)/1000,track);
    await timing(api,id,{duration:shot.duration/1000,offset:(shot.offset??0)/1000,speed:shot.speed??1});
    const args={volume:shot.volume??100,opacity:shot.opacity??100,caption:shot.caption??'',zoom:shot.zoom??1,
      brightness:shot.brightness??0,contrast:shot.contrast??1,saturation:shot.saturation??1,sharpness:shot.sharpness??0,
      fade_in:shot.fadeIn??0,fade_out:shot.fadeOut??0,filter:shot.filter??'none',keyframes:shot.keyframes??[]};
    if (shot.crop) args.crop=shot.crop;
    if (shot.mask) args.mask=shot.mask;
    if (shot.stabilize) args.stabilize=shot.stabilize;
    if (shot.denoise) args.denoise=shot.denoise;
    if (shot.reverse) args.reverse=true;
    if (shot.freezeAt!==undefined) args.freeze_at=shot.freezeAt;
    await properties(api,id,args,links);
    if (shot.cutout || shot.personCutout) await cutout(api,id,shot.cutout??{mode:'person'});
    if (shot.pictureInPicture) await inset(api,id,shot.pictureInPicture,assets,links);
    // Preserve selections across the migration, without changing engine IDs.
    links[shot.id]=id;
    start+=shot.duration;
  }
  for (const audio of project.audioClips??[]) {
    const asset=assets.get(audio.asset);
    if (!asset) throw new Error('原草稿音频已移除。');
    const lane=(await api.edit({op:'addTrack',bottom:true})).createdId;
    const id=await addMediaClip(api,asset,audio.start/1000,lane);
    await timing(api,id,{duration:audio.duration/1000,offset:(audio.offset??0)/1000,speed:audio.speed??1});
    await properties(api,id,{volume:audio.volume??100,denoise:audio.denoise??0},links);
  }
  if (project.music?.asset) {
    const asset=assets.get(project.music.asset);
    if (!asset) throw new Error('原草稿配乐已移除。');
    const lane=(await api.edit({op:'addTrack',bottom:true})).createdId;
    const id=await addMediaClip(api,asset,0,lane);
    await properties(api,id,{volume:project.music.volume??30},links);
    links.music=id;
  }
  api.links=links;
}

async function inset(api,id,args,assets,links) {
  const existing=links.insets[id];
  if (existing && activeTimeline(api.view).clips.some(clip=>clip.id===existing)) await api.edit({op:'removeClips',clipIds:[existing]});
  if (!args.asset) { delete links.insets[id]; return; }
  const asset=assets.get(args.asset);
  if (!asset) throw new Error('画中画素材已移除。');
  const clip=api.clip(id);
  const lane=(await api.edit({op:'addTrack'})).createdId;
  const added=await addMediaClip(api,asset,clip.start+(args.start??0),lane);
  await timing(api,added,{duration:(args.end??clip.duration)-(args.start??0)});
  await api.edit({op:'setClipTransform',clipId:added,scale:args.size/100,offsetX:((args.x??95)-50)/100,offsetY:((args.y??95)-50)/100});
  await api.edit({op:'updateClip',clipId:added,patch:{muted:true}});
  links.insets[id]=added;
}

export async function manualConcat(api,project,assets,name,args) {
  const links=structuredClone(project.concat?.links??api.links??{captions:{},insets:{}});
  let beatAnalysis;
  const id=links[args.shot_id]??args.shot_id;
  if (name==='edit_shot') {
    const clip=api.clip(id);
    if (args.offset!==undefined && Math.abs(args.offset-(clip.sourceStart??0))>.00001 &&
        (clip.timeMap?.kind==='keyed' || clip.timeMap?.kind==='unknown' || clip.reversed || clip.timeMap?.speed<0)) {
      throw new Error('曲线变速或倒放片段暂不能直接修改素材起点，请在时间线上裁剪片段。');
    }
    if (args.asset!==undefined) {
      if (!assets.has(args.asset)) throw new Error('替换素材已移除。');
      await api.call({method:'clips.replace',clipId:id,file:'$asset:'+args.asset});
    }
    if (args.duration!==undefined) finite(args.duration,.001,86400,'时长');
    if (args.offset!==undefined) finite(args.offset,0,86400,'素材起点');
    if (args.speed!==undefined) finite(args.speed,.05,100,'变速');
    if (args.volume!==undefined) finite(args.volume,0,100,'音量');
    if (args.opacity!==undefined) finite(args.opacity,0,100,'透明度');
    await timing(api,id,{duration:args.freeze_at===undefined?args.duration:undefined,offset:args.offset,speed:args.speed});
    await properties(api,id,args,links);
    if (args.detect_beats) {
      const source=api.view.media.find(item=>item.id===api.clip(id).mediaId);
      if (!source?.path) throw new Error('当前素材没有可分析的音轨。');
      const result=await api.wait(await api.call({method:'audio.beats',file:source.path}),'audio.beats');
      if (!Array.isArray(result.beats) || !result.beats.length) throw new Error('没有检测到节拍，请尝试更清晰的音频。');
      await api.edit({op:'setMediaBeats',mediaId:source.id,marks:'every'});
      beatAnalysis={mediaId:source.id,beats:result.beats,tempo:result.tempo};
    } else if (args.detect_beats===false) {
      const mediaId=api.clip(id).mediaId;
      if (!mediaId) throw new Error('当前素材没有可关闭的节拍标记。');
      await api.edit({op:'setMediaBeats',mediaId,marks:null});
    }
    if (args.duration!==undefined && links.captions[id]) await timing(api,links.captions[id],{duration:api.clip(id).duration});
  } else if (name==='split_shot') {
    const clip=api.clip(id);
    await api.edit({op:'splitClips',clipIds:[id],time:clip.start+finite(args.at,.001,clip.duration-.001,'分割位置')});
  } else if (name==='duplicate_shot') await api.edit({op:'duplicateClips',clipIds:[id]});
  else if (name==='remove_shot') {
    const clipIds=[id,...[links.captions[id],links.insets[id]].filter(Boolean)];
    await api.edit({op:'removeClips',clipIds,ripple:true});
  } else if (name==='detach_audio') await api.edit({op:'detachAudio',clipId:id});
  else if (name==='set_cutout') await cutout(api,id,args);
  else if (name==='set_picture_in_picture') await inset(api,id,args,assets,links);
  else if (name==='edit_audio') {
    if (args.remove) await api.edit({op:'removeClips',clipIds:[args.audio_id]});
    else {
      await properties(api,args.audio_id,{volume:args.volume,denoise:args.denoise},links);
      if (args.start!==undefined) await api.edit({op:'moveClips',moves:[{clipId:args.audio_id,start:args.start}]});
    }
  } else if (name==='reorder_shots') {
    const moves=[];
    let start=0;
    for (const item of args.order) { const clip=api.clip(item); moves.push({clipId:item,start}); start+=clip.duration; }
    await api.edit({op:'moveClips',moves});
  } else if (name==='add_audio') {
    const asset=assets.get(args.asset);
    if (!asset || asset.kind!=='audio') throw new Error('请选择音频素材。');
    const start=finite(args.start,0,86400,'开始时间');
    const lane=(await api.edit({op:'addTrack',bottom:true})).createdId;
    await addMediaClip(api,asset,start,lane);
  } else if (name==='set_music') {
    if (links.music) await api.edit({op:'removeClips',clipIds:[links.music]});
    delete links.music;
    if (args.asset) {
      const lane=(await api.edit({op:'addTrack',bottom:true})).createdId;
      links.music=await addMediaClip(api,assets.get(args.asset),0,lane);
      await properties(api,links.music,{volume:args.volume??30},links);
    }
  } else throw new Error('未知的手动剪辑工具。');
  const next=await api.project({...project,concat:{...project.concat,links}});
  next.concat.links=links;
  if (beatAnalysis) next.concat.beatAnalyses={...next.concat.beatAnalyses,[beatAnalysis.mediaId]:beatAnalysis};
  return next;
}

export async function previewConcatCutout(native,draftId,project,assets,shotId,settings,signal) {
  const selected=project.shots.find(shot=>shot.id===shotId);
  const asset=assets.get(selected?.asset);
  if (!asset || !['image','video'].includes(asset.kind)) throw new Error('请先选择照片或视频素材。');
  const width=asset.width??project.canvas.width,height=asset.height??project.canvas.height;
  const offset=asset.kind==='video'?Math.min((selected.offset??0)/1000,Math.max(0,asset.duration-.04)):0;
  const duration=asset.kind==='image'?.1:Math.min(.1,asset.duration-offset);
  const isolated={canvas:{width,height},shots:[{id:shotId,asset:asset.id,duration:duration*1000,offset:offset*1000}],music:null};
  const api=await openConcatSession(native,draftId,isolated,new Map([[asset.id,asset]]),signal);
  try {
    const timeline=activeTimeline(api.view);
    await api.edit({op:'setTimelineVideo',timelineId:timeline.id,video:{width,height,rateNum:30,rateDen:1,canvas:'#00000000'}});
    await api.edit({op:'setTimelineBackground',timelineId:timeline.id,background:{kind:'none'}});
    await cutout(api,api.links[shotId],settings);
    const scale=Math.min(1,960/Math.max(width,height));
    return await api.call({method:'preview.frame',time:0,width:Math.max(2,Math.round(width*scale)),height:Math.max(2,Math.round(height*scale))});
  } finally { await api.close(); }
}

export async function mediaConcat(api,project,assets,route,data) {
  const links=structuredClone(project.concat?.links??api.links??{captions:{},insets:{}});
  if (route==='fill/compose') {
    if (!Array.isArray(data.assetIds)||!data.assetIds.length) throw new Error('请选择素材。');
    const timeline=activeTimeline(api.view);
    const track=timeline.tracks[0]?.id ?? (await api.edit({op:'addTrack'})).createdId;
    let start=timeline.clips.reduce((end,clip)=>Math.max(end,clip.start+clip.duration),0);
    for (const assetId of data.assetIds) {
      const asset=assets.get(assetId);
      if (!asset || !['image','video'].includes(asset.kind)) throw new Error('请选择照片或视频。');
      const id=await addMediaClip(api,asset,start,track);
      if (asset.kind==='image') await timing(api,id,{duration:3});
      start+=api.clip(id).duration;
    }
  } else if (route==='fill/crop') {
    return manualConcat(api,project,assets,'edit_shot',{shot_id:data.shotId,crop:data.crop});
  } else if (route==='fill/swap') {
    const first=api.clip(links[data.shotId]??data.shotId),second=api.clip(links[data.otherShotId]??data.otherShotId);
    await api.edit({op:'moveClips',moves:[{clipId:first.id,start:second.start,trackId:second.trackId},{clipId:second.id,start:first.start,trackId:first.trackId}]});
  } else {
    const ids=route==='fill'?[data.assetId]:data.assetIds;
    const shots=project.shots;
    const index=shots.findIndex(shot=>shot.id===data.shotId);
    if (index<0||!Array.isArray(ids)||!ids.length||ids.length>shots.length-index) throw new Error('替换范围无效。');
    for (const [offset,asset] of ids.entries()) {
      if (!assets.has(asset)) throw new Error('素材已移除。');
      await api.call({method:'clips.replace',clipId:links[shots[index+offset].id]??shots[index+offset].id,file:'$asset:'+asset});
    }
  }
  const next=await api.project(project);
  next.concat.links=links;
  return next;
}
