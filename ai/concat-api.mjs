// SPDX-License-Identifier: AGPL-3.0-or-later
// Tools are derived from the contract returned by this exact engine build.
import { subtitleTool } from './concat-subtitles.mjs';
const clone = value => structuredClone(value);
const variants = schema => schema?.oneOf ?? schema?.anyOf ?? [];
const tag = (schema, field) => schema.properties?.[field]?.const ?? schema.properties?.[field]?.enum?.[0];

export function resolveSchema(schema, contract) {
  if (!schema?.$ref) return schema;
  if (!schema.$ref.startsWith('#/$defs/')) throw new Error('不支持外部剪辑接口定义。');
  const name = schema.$ref.slice(8).replace(/~1/g,'/').replace(/~0/g,'~');
  const definition = contract.$defs?.[name];
  if (!definition) throw new Error('剪辑接口缺少类型定义 ' + name);
  const {$ref,...rest} = schema;
  return {...resolveSchema(definition,contract),...rest};
}

export function validateSchema(value, schema, contract = schema, at = '$', depth = 0) {
  if (depth > 96) throw new Error('剪辑指令嵌套过深。');
  if (schema === true) return;
  if (schema === false) throw new Error(at + ' 不允许此参数。');
  schema = resolveSchema(schema,contract);
  if (!schema || typeof schema !== 'object') throw new Error('剪辑接口定义无效。');
  const fail = message => { throw new Error(at + ' ' + message); };
  const check = (item,spec,path = at) => validateSchema(item,spec,contract,path,depth+1);
  if (schema.type) {
    const types = Array.isArray(schema.type) ? schema.type : [schema.type];
    const fits = type => type === 'null' ? value === null : type === 'array' ? Array.isArray(value) :
      type === 'object' ? value !== null && typeof value === 'object' && !Array.isArray(value) :
      type === 'integer' ? Number.isSafeInteger(value) : type === 'number' ? typeof value === 'number' && Number.isFinite(value) : typeof value === type;
    if (!types.some(fits)) {
      const received=value===null ? 'null' : Array.isArray(value) ? 'array' : typeof value;
      fail('参数类型无效，期望 '+types.join(' 或 ')+'，实际 '+received+'。');
    }
  }
  if (Object.hasOwn(schema,'const') && JSON.stringify(value) !== JSON.stringify(schema.const)) fail('参数值不匹配。');
  if (schema.enum && !schema.enum.some(item => JSON.stringify(item) === JSON.stringify(value))) fail('不在可选值中。');
  if (typeof value === 'number') {
    if (!Number.isFinite(value) || schema.minimum !== undefined && value < schema.minimum ||
      schema.maximum !== undefined && value > schema.maximum || schema.exclusiveMinimum !== undefined && value <= schema.exclusiveMinimum ||
      schema.exclusiveMaximum !== undefined && value >= schema.exclusiveMaximum) fail('数值超出范围。');
  }
  if (typeof value === 'string') {
    const size = [...value].length;
    if (size < (schema.minLength ?? 0) || size > (schema.maxLength ?? 200000)) fail('文字长度超出范围。');
    if (schema.pattern && !new RegExp(schema.pattern,'u').test(value)) fail('文字格式无效。');
  }
  if (Array.isArray(value)) {
    if (value.length < (schema.minItems ?? 0) || value.length > (schema.maxItems ?? 10000)) fail('列表长度超出范围。');
    if (schema.uniqueItems && new Set(value.map(item => JSON.stringify(item))).size !== value.length) fail('列表中存在重复值。');
    value.forEach((item,index) => {
      const spec = schema.prefixItems?.[index] ?? schema.items;
      if (spec !== undefined) check(item,spec,at+'['+index+']');
    });
  }
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    for (const key of schema.required ?? []) if (!Object.hasOwn(value,key)) fail('缺少参数 '+key);
    for (const [key,item] of Object.entries(value)) {
      if (Object.hasOwn(schema.properties ?? {},key)) check(item,schema.properties[key],at+'.'+key);
      else if (schema.additionalProperties !== undefined) check(item,schema.additionalProperties,at+'.'+key);
      // Reject misspelled fields in typed objects, including serde's defaulted structs.
      else if (schema.properties && !variants(schema).length && !schema.allOf) fail('包含未知参数 '+key);
    }
  }
  for (const part of schema.allOf ?? []) check(value,part);
  for (const key of ['oneOf','anyOf']) {
    if (!schema[key]) continue;
    const matches = schema[key].filter(part => { try { check(value,part); return true; } catch { return false; } }).length;
    if (key === 'oneOf' ? matches !== 1 : matches === 0) fail('与 '+key+' 的参数定义不匹配。');
  }
}

function inline(schema, contract, stack = []) {
  if (Array.isArray(schema)) return schema.map(item => inline(item,contract,stack));
  if (!schema || typeof schema !== 'object') return schema;
  if (schema.$ref) {
    if (stack.includes(schema.$ref)) return clone(schema);
    return inline(resolveSchema(schema,contract),contract,[...stack,schema.$ref]);
  }
  return Object.fromEntries(Object.entries(schema).filter(([key]) => !['$schema','$defs'].includes(key))
    .map(([key,value]) => [key,inline(value,contract,stack)]));
}

export function concatTools(contract) {
  const requests = variants(resolveSchema(contract.request,contract));
  const commands = variants(resolveSchema(contract.$defs.Command,contract));
  const make = (variant,field,prefix) => {
    const value = tag(variant,field);
    const spec = clone(variant);
    delete spec.properties[field];
    spec.required = (spec.required ?? []).filter(key => key !== field);
    // A project path is owned by the app's isolated editing session.
    if (field === 'method' && value !== 'media.probe') {
      delete spec.properties.path;
      spec.required = spec.required.filter(key => key !== 'path');
    }
    if (['project.create','template.instantiate'].includes(value)) {
      delete spec.properties.location;
      spec.required = spec.required.filter(key => key !== 'location');
    }
    const parameters = inline(spec,contract);
    // Recursive batch commands retain their local references.
    if (JSON.stringify(parameters).includes('"$ref"')) parameters.$defs = clone(contract.$defs);
    return {type:'function',function:{name:prefix+value.replaceAll('.','_'),
      description:(variant.description ?? (field === 'op' ? 'Apply Concat edit '+value : 'Concat '+value)).slice(0,1500),parameters},
      method:field === 'op' ? 'edit.apply' : value,op:field === 'op' ? value : undefined};
  };
  return [...requests.map(item => make(item,'method','concat_')),...commands.map(item => make(item,'op','concat_edit_')),subtitleTool];
}

export function requestForTool(tool, args) {
  return tool.op ? {method:'edit.apply',command:{op:tool.op,...args}} : {method:tool.method,...args};
}

export function activeTimeline(view) {
  return view?.timelines?.find(item => item.id === view.activeTimelineId) ?? view?.timelines?.[0];
}

function scopedSourceRequest(request, clip, view, mediaPaths) {
  const sourceIds = [clip.mediaId, ...(clip.enhanced?.on ? [clip.enhanced.mediaId] : [])];
  const source = view.media?.find(item => sourceIds.includes(item.id) &&
    (request.file === item.path || mediaPaths.some(mapping => mapping.path === item.path && request.file === '$asset:'+mapping.id)));
  if (!source) throw new Error('处理文件超出当前素材的范围，请选择当前素材的源文件。');
  // These methods analyse the source and return derived files or beat data.
  // Their contract has no source interval and does not modify the document.
  if (request.method.startsWith('audio.') || request.method==='media.quality') return request;
  if (!['image','video'].includes(source.kind)) throw new Error('画质提升需要照片或视频素材。');
  const still = source.kind === 'image';
  if (request.method === 'video.enhance' && request.still != null && request.still !== still) {
    throw new Error('画质提升的图片或视频模式与当前素材不符。');
  }
  const offset = source.id === clip.enhanced?.mediaId ? clip.enhanced.sourceStart ?? 0 : 0;
  let from = Number.isFinite(clip.sourceIn) ? clip.sourceIn : clip.sourceStart;
  let to = Number.isFinite(clip.sourceEnd) ? clip.sourceEnd : from+clip.duration*Math.abs(clip.speed ?? 1);
  if (!still && (!Number.isFinite(from) || !Number.isFinite(to) || clip.timeMap?.kind === 'unknown')) {
    throw new Error('当前素材的源时间范围不可用，请重新打开素材后重试。');
  }
  [from,to] = still ? [0,0] : [Math.max(0,Math.min(from,to)-offset),Math.max(from,to)-offset];
  if (!still && Number.isFinite(source.duration)) to = Math.min(to,source.duration);
  if (!still && to <= from) throw new Error('当前素材的源时间范围不可用，请重新选择片段。');
  if (request.method === 'video.enhancePreview') {
    const time = request.time ?? (still ? 0 : (from+to)/2);
    if (!Number.isFinite(time) || (still ? time !== 0 : time < from || time >= to)) {
      throw new Error('增强预览时间超出当前素材的范围。');
    }
    return {...request,time};
  }
  if (still) {
    if (request.start != null || request.duration != null) throw new Error('照片画质提升无需设置视频时间范围。');
    return {...request,still:true};
  }
  const hasStart = request.start != null, hasDuration = request.duration != null;
  if (hasStart !== hasDuration) throw new Error('画质提升的开始时间与时长需要同时设置。');
  const start = request.start ?? from, duration = request.duration ?? to-from;
  if (!Number.isFinite(start) || !Number.isFinite(duration) || duration <= 0 || start < from-1e-6 || start+duration > to+1e-6) {
    throw new Error('画质提升时间超出当前素材的范围。');
  }
  const boundedStart = Math.max(from,start), end = Math.min(to,start+duration);
  if (end <= boundedStart) throw new Error('画质提升时间超出当前素材的范围。');
  return {...request,still:false,start:boundedStart,duration:end-boundedStart};
}

// Scope checks apply recursively to batches and multi-clip operations. A
// targeted source service can return a request with its visible source interval.
// Structural edits retain Concat's timeline linkage semantics.
export function checkConcatScope(request, targetId, view, mediaPaths = []) {
  if (targetId === undefined) return;
  const selected = activeTimeline(view)?.clips?.find(clip => clip.id === targetId);
  if (!selected) throw new Error('所选素材已移除。');
  if (request.method==='project.save' && request.name == null) return;
  if (['video.enhance','video.enhancePreview','audio.isolate','audio.separate','audio.beats','media.quality'].includes(request.method)) {
    return scopedSourceRequest(request,selected,view,mediaPaths);
  }
  if (['media.erase','media.cutout'].includes(request.method)) {
    if (request.clipId!==targetId) throw new Error('指令超出当前素材的范围，请切换为整片编辑。');
    const source=view.media?.find(item=>item.id===selected.mediaId);
    const mapping=mediaPaths.find(item=>item.path===source?.path);
    if (!source || request.file!==source.path && request.file!=='$asset:'+mapping?.id) {
      throw new Error('处理文件超出当前素材的范围，请选择当前素材的源文件。');
    }
    if (request.mask && !mediaPaths.some(item=>request.mask===item.path || request.mask==='$asset:'+item.id)) {
      throw new Error('选区图片不属于当前草稿。');
    }
    if (request.method==='media.cutout' && (source.kind!=='image' || request.still!==true)) throw new Error('精确选区抠像目前仅支持图片。');
    return request;
  }
  if (['version','project.get','project.document','catalogue.list','models.list','shapes.list','clips.bounds',
    'preview.frame','media.probe','media.filmstrip','media.peaks','export.status','export.cancel','captions.cancel','speech.cancel','reverse.cancel',
    'models.vision','models.download','project.prepare'].includes(request.method)) return;
  const check = command => {
    if (command.op === 'batch') { command.commands.forEach(check); return; }
    if (command.op === 'setMediaBeats' && selected.mediaId && command.mediaId === selected.mediaId) return;
    if (command.ripple) throw new Error('单个素材编辑不能联动移动其他素材，请切换为整片编辑。');
    if (Object.hasOwn(command,'clipId') && command.clipId === targetId && !['consolidateClips'].includes(command.op)) return;
    if (command.clipIds?.length && command.clipIds.every(id => id === targetId)) return;
    if (command.moves?.length && command.moves.every(move => move.clipId === targetId)) return;
    throw new Error('指令超出当前素材的范围，请切换为整片编辑。');
  };
  if (request.method === 'edit.apply') { check(request.command); return; }
  if (['clips.freeze','clips.replace','clips.reverse','clips.useReversed','captions.transcribe','captions.place','media.erase'].includes(request.method) && request.clipId === targetId) return;
  throw new Error('指令超出当前素材的范围，请切换为整片编辑。');
}

function cutoutForShot(clip,source) {
  const chroma=clip.videoEffects?.find(item=>item.id==='concat.chroma-key'&&item.enabled!==false);
  if (chroma) {
    const p=chroma.params??{};
    return {mode:'chroma',key_color:'#'+((p.color??0)>>>8).toString(16).padStart(6,'0'),
      tolerance:Math.max(0,((p.strength??100)-70)/100),softness:Math.max(.001,(95-(p.clip_white??85))/100),
      spill:(p.spill??50)/100,feather:p.feather??0};
  }
  const cutout=clip.cutout;
  if (!cutout) return {mode:'none'};
  if (cutout.mode!=='custom') return {mode:cutout.subject==='person'?'person':'subject',feather:cutout.feather*1080};
  const width=source?.width??1,height=source?.height??width;
  const strokes=[...(cutout.strokes??[])];
  const first=strokes[0];
  let base=cutout.subject==='person'?'person':'subject';
  if (first && ['brush','eraser'].includes(first.tool) && first.size>=Math.hypot(1,height/width) &&
      first.points.length===1 && first.points[0][0]===.5 && first.points[0][1]===.5) {
    base=first.tool==='brush'?'full':'empty';
    strokes.shift();
  }
  return {mode:'custom',base,feather:cutout.feather*1080,strokes:strokes.map(stroke=>({
    mode:['eraser','smartEraser'].includes(stroke.tool)?'remove':'keep',tool:stroke.tool,at:stroke.at,
    size:stroke.size*100*width/Math.min(width,height),hardness:.8,points:stroke.points.map(([x,y])=>({x:x*100,y:y*100}))}))};
}

export function projectFromConcat(previous, reply) {
  const view = reply.view ?? reply;
  if (!view.document || !view.project) throw new Error('引擎未返回完整工程。');
  const timeline = activeTimeline(view.project);
  const mappings = reply.mediaPaths ?? previous.concat?.mediaPaths ?? [];
  const media = new Map((view.project.media ?? []).map(item => [item.id,item]));
  const old = new Map((previous.shots ?? []).map(shot => [shot.id,shot]));
  const clips = timeline?.clips ?? [];
  const visual = clips.filter(clip => ['video','image','text','shape','layer','transition','timeline'].includes(clip.kind));
  const shots = visual.map(clip => {
    const source = media.get(clip.mediaId);
    const asset = mappings.find(item => item.path === source?.path)?.id ?? old.get(clip.id)?.asset;
    const adjust=clip.videoEffects?.find(item=>item.id==='concat.adjust'&&item.enabled!==false)?.params??{};
    const filter=clip.videoEffects?.find(item=>['concat.warm','concat.cool','concat.mono','concat.film'].includes(item.id)&&item.enabled!==false)?.id;
    const mask=clip.masks?.[0];
    return {...old.get(clip.id),id:clip.id,asset:asset ?? null,label:clip.name || clip.kind,
      kind:clip.kind,trackId:clip.trackId,start:Math.round(clip.start*1000),duration:Math.round(clip.duration*1000),
      offset:Math.round((clip.sourceStart ?? 0)*1000),speed:clip.speed ?? 1,volume:clip.muted ? 0 : (clip.volume ?? 1)*100,
      zoom:clip.scale ?? 1,opacity:(clip.opacity ?? 1)*100,caption:clip.text?.content ?? '',
      fadeIn:clip.fadeIn ?? 0,fadeOut:clip.fadeOut ?? 0,
      cutout:cutoutForShot(clip,source),stabilize:clip.stabilize?.smoothness??0,denoise:clip.voice?1-clip.voice.background:0,
      brightness:(adjust.brightness??0)/100,contrast:1+(adjust.contrast??0)/100,saturation:1+(adjust.saturation??0)/100,
      sharpness:(adjust.sharpen??0)/100,filter:filter?.slice(7)??'none',
      mask:mask?.source?.kind==='shape'?{shape:mask.source.shape,size:(mask.source.width??1)*100}:{shape:'none'},
      reverse:!!clip.reversed || Boolean(previous.concat?.links?.reversed?.[clip.id] && previous.concat.links.reversed[clip.id].mediaId===clip.mediaId),
      keyframes:(clip.keys??[]).filter(key=>['scale','offsetX','offsetY'].includes(key.property)).map(key=>({at:key.at*clip.duration,
        ...(key.property==='scale'?{zoom:key.value}:key.property==='offsetX'?{x:50-key.value*100}:{y:50-key.value*100})})),
      crop:{scale:clip.scale ?? 1,x:50-(clip.offsetX ?? 0)*100,y:50-(clip.offsetY ?? 0)*100}};
  }).sort((a,b) => a.start-b.start);
  const duration = clips.reduce((end,clip) => Math.max(end,clip.start+clip.duration),0);
  return {...previous,canvas:{width:timeline?.video?.width ?? previous.canvas.width,height:timeline?.video?.height ?? previous.canvas.height},
    shots,sourceDuration:duration,audioClips:clips.filter(clip => ['audio','soundLayer'].includes(clip.kind)).map(clip => ({
      id:clip.id,trackId:clip.trackId,label:clip.name,start:Math.round(clip.start*1000),duration:Math.round(clip.duration*1000),
      offset:Math.round((clip.sourceStart ?? 0)*1000),volume:clip.muted ? 0 : (clip.volume ?? 1)*100,
      asset:mappings.find(item => item.path === media.get(clip.mediaId)?.path)?.id ?? null})),
    concat:{document:view.document,view:view.project,mediaPaths:mappings,storageRoot:reply.storageRoot ?? previous.concat?.storageRoot,
      links:previous.concat?.links,beatAnalyses:previous.concat?.beatAnalyses}};
}

export const concatDiscoveryTool = {type:'function',function:{name:'concat_tools',description:'查找可用剪辑工具及完整参数。按能力关键词或工具名查询，返回后即可调用对应工具。',parameters:{
  type:'object',properties:{query:{type:'string'},names:{type:'array',items:{type:'string'}}},additionalProperties:false}}};
