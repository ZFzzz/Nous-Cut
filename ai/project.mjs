import { randomUUID } from 'node:crypto';

export const projectDurationLimit = 120;
export const templateTextLimit = 500;

export function blankProject() {
  return {canvas:{width:720,height:1280},shots:[],music:null};
}

function number(value,min,max,name) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) {
    throw new Error(name + '超出范围。');
  }
  return value;
}

function captionOf(value) {
  if (typeof value !== 'string' || [...value].length > 42) throw new Error('每条字幕最多 42 个字。');
  return value.trim();
}

export function fill(shot, asset, {keepOffset = false} = {}) {
  if (!asset || !['image','video'].includes(asset.kind)) throw new Error('镜头需要照片或视频。');
  if (shot.asset !== asset.id) {
    delete shot.crop;
    delete shot.freezeAt;
    delete shot.reverse;
    delete shot.beats;
    delete shot.cutout;
    delete shot.personCutout;
    if (asset.kind==='image') { delete shot.speed; delete shot.denoise; delete shot.stabilize; }
  }
  shot.asset = asset.id;
  if (!keepOffset) shot.offset = 0;
}

export function editShotMedia(project, assets, action, data, draftId, version) {
  if (action !== 'fill' || data.draftId !== undefined) {
    if (data.draftId !== draftId || data.version !== version) {
      throw new Error('草稿或镜头已更新，请重新选择。');
    }
  }
  if (action === 'fill/compose') {
    if (project.template || !Array.isArray(data.assetIds) || !data.assetIds.length || project.shots.length + data.assetIds.length > 60) {
      throw new Error('每个作品最多可添加 60 个素材。');
    }
    let duration = project.shots.reduce((total,shot) => total + shot.duration,0);
    const shots = data.assetIds.map((id,index) => {
      const asset = assets.get(id);
      const shot = {id:randomUUID(),label:'镜头 ' + (project.shots.length+index+1),volume:100,caption:''};
      fill(shot,asset);
      shot.duration = asset.kind === 'image' ? 3000 : Math.max(200,Math.round(asset.duration * 1000));
      duration += shot.duration;
      return shot;
    });
    if (!Number.isFinite(duration) || duration > projectDurationLimit * 1000) {
      throw new Error('合成最长 ' + projectDurationLimit + ' 秒，请减少素材。');
    }
    return {...project,shots:[...project.shots,...shots]};
  }
  const start = project.shots.findIndex(shot => shot.id === data.shotId);
  if (start < 0) throw new Error('这个镜头已不存在。');
  const shots = [...project.shots];
  const keepOffset = Boolean(project.template || project.reference);
  if (action === 'fill/crop') {
    const shot = shots[start];
    if (!shot.asset || !assets.get(shot.asset)?.cover) throw new Error('请先填入可裁剪的照片或视频。');
    const scale = number(data.crop?.scale,1,3,'裁剪比例');
    const x = number(data.crop?.x,0,100,'横向位置');
    const y = number(data.crop?.y,0,100,'纵向位置');
    shots[start] = {...shot,crop:scale === 1 ? null : {scale,x,y}};
  } else if (action === 'fill/swap') {
    const end = shots.findIndex(shot => shot.id === data.otherShotId);
    if (end < 0) throw new Error('这个镜头已不存在。');
    const first = shots[start];
    const second = shots[end];
    if (start === end || (!first.asset && !second.asset)) return project;
    if (!keepOffset) {
      shots[start] = second;
      shots[end] = first;
      return {...project,shots};
    }
    if (first.asset === second.asset && JSON.stringify(first.crop ?? null) === JSON.stringify(second.crop ?? null)) return project;
    shots[start] = {...first,asset:second.asset ?? null,crop:second.crop ?? null};
    shots[end] = {...second,asset:first.asset ?? null,crop:first.crop ?? null};
  } else {
    const ids = action === 'fill' ? [data.assetId] : data.assetIds;
    if (!Array.isArray(ids) || !ids.length || ids.length > shots.length - start) {
      throw new Error('所选素材数量超出剩余镜头。');
    }
    for (const [index,id] of ids.entries()) {
      const slot = start + index;
      shots[slot] = {...shots[slot]};
      fill(shots[slot],assets.get(id),{keepOffset});
    }
  }
  return {...project,shots};
}

function place(value, name) { return number(value,0,100,name); }

function keyframesOf(value, duration) {
  if (!Array.isArray(value) || value.length > 12) throw new Error('每个镜头最多设置 12 个关键帧。');
  let previous = -1;
  return value.map(frame => {
    const at = number(frame?.at,0,duration,'关键帧时间');
    if (at <= previous) throw new Error('关键帧时间需按先后排序，且不能重复。');
    previous = at;
    return {at,zoom:number(frame.zoom,1,3,'放大倍数'),x:place(frame.x ?? 50,'横向位置'),y:place(frame.y ?? 50,'纵向位置')};
  });
}

function insetOf(value, assets, duration) {
  if (!value || typeof value !== 'object' || !['image','video'].includes(assets.get(value.asset)?.kind)) {
    throw new Error('画中画需要已上传的照片或视频。');
  }
  const start = number(value.start ?? 0,0,duration,'画中画起点');
  const end = number(value.end ?? duration,0,duration,'画中画终点');
  if (end-start < .05) throw new Error('画中画至少需要 0.05 秒。');
  return {asset:value.asset,start,end,size:number(value.size ?? 30,10,70,'画中画大小'),
    x:place(value.x ?? 96,'横向位置'),y:place(value.y ?? 94,'纵向位置')};
}

function argumentsOf(call) {
  const raw = call?.function?.arguments;
  if (typeof raw !== 'string' || raw.length > 32000) throw new Error('模型返回了无效的剪辑参数。');
  let args;
  try { args = JSON.parse(raw); }
  catch { throw new Error('模型返回了无效的剪辑参数。'); }
  if (!args || typeof args !== 'object' || Array.isArray(args)) throw new Error('模型返回了无效的剪辑参数。');
  return args;
}

export function replaceTemplateText(project, id, text) {
  if (!project.template || !project.titles?.some(title => title.id === id)) {
    throw new Error('请选择模板中的可编辑文字。');
  }
  if (typeof text !== 'string' || [...text].length > templateTextLimit || /[\x00-\x08\x0b-\x1f\x7f]/.test(text)) {
    throw new Error('每段文字最多 ' + templateTextLimit + ' 个字符，可以保留换行。');
  }
  return {...project,titles:project.titles.map(title => title.id === id ? {...title,text} : title)};
}

export function applyReplacements(project, assets, calls) {
  const titles = project.template ? project.titles ?? [] : [];
  if (!Array.isArray(calls) || calls.length > project.shots.length + titles.length) {
    throw new Error('模型返回了无效的替换列表。');
  }
  const replacements = new Map();
  const replacedTitles = new Set();
  const slotIds = new Set(project.shots.map(shot => shot.id));
  let draft = project;
  for (const call of calls) {
    const name = call?.type === 'function' ? call.function?.name : null;
    if (name !== 'replace_asset' && name !== 'replace_text') throw new Error('模型的操作超出了模板允许的修改范围。');
    const args = argumentsOf(call);
    if (name === 'replace_text') {
      if (!titles.length || Object.keys(args).length !== 2 || replacedTitles.has(args.title_id)) {
        throw new Error('模型返回了无效或重复的文字替换。');
      }
      draft = replaceTemplateText(draft,args.title_id,args.text);
      replacedTitles.add(args.title_id);
      continue;
    }
    const {slot_id,asset_id} = args;
    if (Object.keys(args).length !== 2 || typeof slot_id !== 'string' || typeof asset_id !== 'string' ||
        !slotIds.has(slot_id) || replacements.has(slot_id) || !['image','video'].includes(assets.get(asset_id)?.kind)) {
      throw new Error('模型返回了无效、重复或越界的素材替换，所有操作均未应用。');
    }
    replacements.set(slot_id,asset_id);
  }
  return {...draft,shots:project.shots.map(shot => {
    if (!replacements.has(shot.id)) return shot;
    const next = {...shot};
    fill(next,assets.get(replacements.get(shot.id)),{keepOffset:true});
    return next;
  })};
}

export function checkShotScope(project, targetId, calls = []) {
  if (targetId === undefined) return;
  if (!project.shots.some(shot => shot.id === targetId)) throw new Error('所选镜头已移除，请重新选择素材。');
  for (const call of calls) {
    const name = call?.function?.name;
    const args = argumentsOf(call);
    const matches = name === 'replace_asset' ? args.slot_id === targetId :
      ['edit_shot','set_cutout','remove_shot','set_picture_in_picture','split_shot','duplicate_shot','detach_audio'].includes(name) && args.shot_id === targetId;
    if (!matches) throw new Error('指令超出当前素材的范围，本次修改未应用。');
  }
}

function cutoutSettings(settings) {
  const allowed = ['mode','base','point','key_color','tolerance','softness','spill','feather','strokes'];
  if (Object.keys(settings).some(key => !allowed.includes(key)) ||
      !['none','person','subject','custom','chroma'].includes(settings.mode)) throw new Error('请选择有效的抠像方式。');
  if (settings.mode === 'none') return {mode:'none'};
  for (const key of ['feather','tolerance','softness','spill']) {
    if (settings[key] !== undefined && (typeof settings[key] !== 'number' || !Number.isFinite(settings[key]))) throw new Error('抠像参数无效。');
  }
  const result = {mode:settings.mode,feather:number(settings.feather ?? .6,0,8,'抠像羽化')};
  if (settings.mode === 'custom') {
    if (!['full','empty','person','subject'].includes(settings.base ?? 'empty')) throw new Error('请选择有效的画笔底图。');
    result.base = settings.base ?? 'empty';
  }
  if (settings.point !== undefined) {
    if (!settings.point || Object.keys(settings.point).some(key => !['x','y'].includes(key))) throw new Error('主体位置无效。');
    result.point = {x:number(settings.point.x,0,100,'主体横向位置'),y:number(settings.point.y,0,100,'主体纵向位置')};
  }
  if (settings.mode === 'chroma') {
    if (typeof settings.key_color !== 'string' || !/^#[a-f0-9]{6}$/i.test(settings.key_color)) throw new Error('请先选取要去除的背景色。');
    Object.assign(result,{key_color:settings.key_color.toLowerCase(),tolerance:number(settings.tolerance ?? .16,0,1,'色度容差'),
      softness:number(settings.softness ?? .08,.001,1,'色度柔和度'),spill:number(settings.spill ?? .5,0,1,'去溢色强度')});
  }
  if (settings.strokes !== undefined) {
    if (!Array.isArray(settings.strokes) || settings.strokes.length > 64 ||
        settings.strokes.reduce((sum,stroke) => sum+(Array.isArray(stroke?.points)?stroke.points.length:8193),0) > 8192) {
      throw new Error('画笔选区过于复杂，请撤销部分笔画后重试。');
    }
    result.strokes = settings.strokes.map(stroke => {
      if (!stroke || !['keep','remove'].includes(stroke.mode) || !Array.isArray(stroke.points) ||
          !stroke.points.length || stroke.points.length > 512) throw new Error('画笔选区无效。');
      return {mode:stroke.mode,size:number(stroke.size,.1,30,'画笔大小'),hardness:number(stroke.hardness ?? .8,0,1,'画笔硬度'),
        points:stroke.points.map(point => ({x:number(point?.x,0,100,'画笔横向位置'),y:number(point?.y,0,100,'画笔纵向位置')}))};
    });
  }
  return result;
}

export function applyTools(project, assets, calls) {
  if (!Array.isArray(calls) || calls.length > 35) throw new Error('模型返回了过多剪辑操作。');
  const result = structuredClone(project);
  for (const call of calls) {
    const name = call?.function?.name;
    const args = argumentsOf(call);
    const item = args.asset ? assets.get(args.asset) : null;
    const shot = result.shots.find(clip => clip.id === args.shot_id);
    if (name === 'build_sequence') {
      const canvases = {'9:16':[720,1280],'16:9':[1280,720],'1:1':[720,720]};
      if (!Object.hasOwn(canvases,args.ratio) || !Array.isArray(args.shots) || !args.shots.length || args.shots.length > 30) {
        throw new Error('模型返回了无效的成片结构。');
      }
      const [width,height] = canvases[args.ratio];
      result.canvas = {width,height};
      result.shots = args.shots.map((item,index) => {
        const clip = {id:randomUUID(),label:'镜头 ' + (index+1),duration:Math.round(number(item.duration,.2,projectDurationLimit,'时长')*1000),
          volume:100,caption:captionOf(item.caption ?? '')};
        fill(clip,assets.get(item.asset));
        return clip;
      });
    } else if (name === 'set_cutout' && shot) {
      const {shot_id,...settings} = args;
      if (!['image','video'].includes(assets.get(shot.asset)?.kind)) throw new Error('抠像需要照片或视频。');
      shot.cutout = cutoutSettings(shot.cutout?.mode === settings.mode ? {...shot.cutout,...settings} : settings);
      delete shot.personCutout;
    } else if (name === 'edit_shot' && shot) {
      if (args.asset !== undefined) fill(shot,item);
      if (args.duration !== undefined) {
        shot.duration = Math.round(number(args.duration,.2,projectDurationLimit,'时长')*1000);
        if (shot.keyframes) shot.keyframes = shot.keyframes.filter(frame => frame.at <= shot.duration/1000);
        if (shot.pictureInPicture?.start >= shot.duration/1000) shot.pictureInPicture = null;
        else if (shot.pictureInPicture) shot.pictureInPicture.end = Math.min(shot.pictureInPicture.end,shot.duration/1000);
      }
      if (args.volume !== undefined) shot.volume = number(args.volume,0,100,'音量');
      if (args.offset !== undefined) {
        const source = assets.get(shot.asset);
        if (source?.kind !== 'video') throw new Error('请先给镜头填入视频。');
        shot.offset = Math.round(number(args.offset,0,Math.max(0,source.duration-.04),'素材起点')*1000);
      }
      if (args.speed !== undefined) {
        if (assets.get(shot.asset)?.kind !== 'video') throw new Error('变速需要视频素材。');
        const speed=number(args.speed,.25,4,'变速倍率');
        if (args.duration===undefined) shot.duration=Math.max(200,Math.round(shot.duration*(shot.speed??1)/speed));
        shot.speed=speed;
      }
      if (args.detect_beats !== undefined) {
        const source=assets.get(shot.asset);
        if (source?.kind!=='video' || source.audio===false || source.hasAudio===false) throw new Error('当前素材没有可分析的原声。');
        if (typeof args.detect_beats!=='boolean') throw new Error('节拍分析参数无效。');
        if (args.detect_beats) shot.beats=null;
        else delete shot.beats;
      } else if (Array.isArray(shot.beats) && ['duration','speed','offset','asset'].some(key=>args[key]!==undefined)) {
        if (assets.get(shot.asset)?.kind==='video') shot.beats=null;
        else delete shot.beats;
      }
      if (args.stabilize !== undefined) {
        if (assets.get(shot.asset)?.kind!=='video') throw new Error('防抖需要视频素材。');
        shot.stabilize=number(args.stabilize,0,1,'防抖强度');
      }
      if (args.denoise !== undefined) {
        const source=assets.get(shot.asset);
        if (source?.kind!=='video' || source.audio===false || source.hasAudio===false) throw new Error('当前素材没有可降噪的音频。');
        shot.denoise=number(args.denoise,0,1,'降噪强度');
      }
      if (args.person_cutout !== undefined) {
        if (typeof args.person_cutout!=='boolean') throw new Error('请设置有效的人像抠像开关。');
        shot.personCutout=args.person_cutout;
        shot.cutout={mode:args.person_cutout ? 'person' : 'none'};
      }
      if (args.smart_crop !== undefined) {
        if (typeof args.smart_crop!=='boolean') throw new Error('请设置有效的智能取景开关。');
        shot.smartCrop=args.smart_crop;
      }
      if (args.reverse !== undefined) {
        if (assets.get(shot.asset)?.kind!=='video' || typeof args.reverse!=='boolean') throw new Error('倒放需要视频素材。');
        shot.reverse=args.reverse;
        if (args.reverse) delete shot.freezeAt;
      }
      if (args.filter !== undefined) {
        if (!['none','warm','cool','mono','film'].includes(args.filter)) throw new Error('请选择有效滤镜。');
        shot.filter=args.filter;
      }
      if (args.sharpness !== undefined) shot.sharpness=number(args.sharpness,0,1,'锐化强度');
      if (args.mask !== undefined) {
        if (!['none','circle','rectangle'].includes(args.mask.shape)) throw new Error('请选择有效蒙版形状。');
        shot.mask={shape:args.mask.shape,size:number(args.mask.size,10,100,'蒙版大小')};
      }
      if (args.freeze_at !== undefined) {
        const source=assets.get(shot.asset);
        if (source?.kind!=='video') throw new Error('定格需要视频素材。');
        shot.freezeAt=number(args.freeze_at,0,Math.max(0,source.duration-.04),'定格位置');
        delete shot.reverse;
      }
      if (args.clear_freeze === true) delete shot.freezeAt;
      if (args.opacity !== undefined) shot.opacity=number(args.opacity,0,100,'不透明度');
      if (args.brightness !== undefined) shot.brightness=number(args.brightness,-1,1,'亮度');
      if (args.contrast !== undefined) shot.contrast=number(args.contrast,.25,2,'对比度');
      if (args.saturation !== undefined) shot.saturation=number(args.saturation,0,2,'饱和度');
      if (args.fade_in !== undefined) shot.fadeIn=number(args.fade_in,0,shot.duration/1000,'淡入时长');
      if (args.fade_out !== undefined) shot.fadeOut=number(args.fade_out,0,shot.duration/1000,'淡出时长');
      if (args.crop !== undefined) shot.crop={scale:number(args.crop.scale,1,3,'裁剪比例'),x:place(args.crop.x,'横向位置'),y:place(args.crop.y,'纵向位置')};
      if (args.caption !== undefined) shot.caption = captionOf(args.caption);
      if (args.zoom !== undefined) {
        shot.zoom = number(args.zoom,1,3,'放大倍数');
        shot.keyframes = [];
      }
      if (args.keyframes !== undefined) shot.keyframes = keyframesOf(args.keyframes,shot.duration/1000);
    } else if (name === 'set_picture_in_picture' && shot) {
      shot.pictureInPicture = args.asset === '' ? null : insetOf(args,assets,shot.duration/1000);
    } else if (name === 'detach_audio' && shot) {
      const source=assets.get(shot.asset);
      if (source?.kind !== 'video' || source.audio===false || source.hasAudio===false) throw new Error('当前素材没有可分离的原声。');
      if ((shot.volume??100)===0) throw new Error('当前镜头原声已静音或已分离。');
      const start=result.shots.slice(0,result.shots.indexOf(shot)).reduce((sum,item)=>sum+item.duration,0);
      const audio={id:randomUUID(),asset:shot.asset,label:shot.label+' 原声',start,duration:shot.duration,
        offset:shot.offset??0,speed:shot.speed??1,volume:shot.volume??100,denoise:shot.denoise??0};
      result.audioClips=[...(result.audioClips??[]),audio];
      shot.volume=0;
    } else if (name === 'edit_audio') {
      const audio=result.audioClips?.find(item=>item.id===args.audio_id);
      if (!audio) throw new Error('音频轨道已不存在。');
      if (args.remove===true) result.audioClips=result.audioClips.filter(item=>item.id!==audio.id);
      else {
        if (args.volume!==undefined) audio.volume=number(args.volume,0,100,'音频音量');
        if (args.denoise!==undefined) audio.denoise=number(args.denoise,0,1,'降噪强度');
        if (args.start!==undefined) audio.start=Math.round(number(args.start,0,120,'音频起点')*1000);
      }
    } else if (name === 'duplicate_shot' && shot) {
      const index=result.shots.indexOf(shot);
      result.shots.splice(index+1,0,{...structuredClone(shot),id:randomUUID()});
    } else if (name === 'split_shot' && shot) {
      const at=Math.round(number(args.at,.2,shot.duration/1000-.2,'分割位置')*1000);
      const index=result.shots.indexOf(shot);
      const second={...structuredClone(shot),id:randomUUID(),duration:shot.duration-at};
      const source=assets.get(shot.asset);
      if (source?.kind==='video') second.offset=Math.min(Math.round(source.duration*1000)-40,(shot.offset??0)+Math.round(at*(shot.speed??1)));
      if (shot.keyframes?.length || shot.pictureInPicture || shot.reverse) throw new Error('含关键帧、画中画或倒放的片段请先移除相关效果再分割。');
      if (Array.isArray(shot.beats)) {
        second.beats=shot.beats.filter(beat=>beat>=at/1000).map(beat=>beat-at/1000);
        shot.beats=shot.beats.filter(beat=>beat<at/1000);
      }
      shot.duration=at;
      result.shots.splice(index+1,0,second);
    } else if (name === 'remove_shot' && shot) {
      result.shots = result.shots.filter(item => item.id !== shot.id);
    } else if (name === 'reorder_shots') {
      const byId = new Map(result.shots.map(item => [item.id,item]));
      if (!Array.isArray(args.order) || args.order.length !== byId.size || new Set(args.order).size !== byId.size ||
          !args.order.every(id => byId.has(id))) throw new Error('模型返回了无效的镜头顺序。');
      result.shots = args.order.map(id => byId.get(id));
    } else if (name === 'set_music') {
      if (args.asset === '') {
        result.music = null;
      } else {
        const music = args.asset !== undefined ? item : assets.get(result.music?.asset);
        if (music?.kind !== 'audio') throw new Error('请先上传用作配乐的音频。');
        result.music = {asset:music.id,volume:number(args.volume ?? result.music?.volume ?? 25,0,100,'配乐音量')};
      }
    } else {
      throw new Error('模型返回了无法执行的剪辑操作。');
    }
  }
  if (result.shots.length > 60) throw new Error('每个作品最多 60 个镜头。');
  if (result.shots.reduce((sum,shot) => sum + shot.duration,0) > projectDurationLimit * 1000) {
    throw new Error(`成片最长 ${projectDurationLimit} 秒。`);
  }
  return result;
}

export function modelProject(project) {
  if (project.template || project.reference) {
    return {mode:'replace_only',slots:project.shots.map(({id,label,duration,asset},index) => ({
      id,label,position:index+1,duration:duration/1000,asset
    })),...(project.titles?.length ? {titles:project.titles} : {})};
  }
  return {
    canvas:project.canvas,music:project.music,audio_clips:project.audioClips?.map(clip=>({...clip,start:clip.start/1000,duration:clip.duration/1000,offset:clip.offset/1000})),shots:project.shots.map((shot,index) => ({
      id:shot.id,position:index+1,asset:shot.asset,label:shot.label,offset:shot.offset/1000,
      duration:shot.duration/1000,volume:shot.volume,caption:shot.caption,zoom:shot.zoom ?? 1,
      keyframes:shot.keyframes,picture_in_picture:shot.pictureInPicture,crop:shot.crop,speed:shot.speed??1,opacity:shot.opacity??100,brightness:shot.brightness??0,contrast:shot.contrast??1,saturation:shot.saturation??1,fade_in:shot.fadeIn??0,fade_out:shot.fadeOut??0,filter:shot.filter??'none',sharpness:shot.sharpness??0,mask:shot.mask,freeze_at:shot.freezeAt,reverse:shot.reverse??false,beats:shot.beats,stabilize:shot.stabilize??0,denoise:shot.denoise??0,cutout:shot.cutout ? {...shot.cutout,strokes:undefined,brush_strokes:shot.cutout.strokes?.length??0} : {mode:shot.personCutout?'person':'none'},smart_crop:shot.smartCrop??false
    }))
  };
}
